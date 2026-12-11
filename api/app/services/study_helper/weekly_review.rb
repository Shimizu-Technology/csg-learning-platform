module StudyHelper
  # The platform owner's weekly review of hint helper conversations (spec
  # story 53, "Weekly review"; design note section 12): sample up to ten of
  # the past week's conversations, mark each Fine or Problem with a short
  # note, and keep every Problem in one backlog. The owner reviews every
  # school; nobody else reaches any of this (the controller's to enforce).
  #
  # Weeks are school-local. At each school, the review week is the Monday of
  # that school's current week in its own time zone, and the sampling window
  # is that school's last seven local days: from the start of the local day
  # six days ago until now. A conversation is in the window when its last
  # message is, and it is live (not past its metadata expiry).
  #
  # Sampling tops the week's open sample (sampled, not yet marked) up to ten,
  # drawn with PostgreSQL's random() from every live conversation in the
  # window at every school that isn't already in that school's review week,
  # so sampling again never duplicates a mark (a thread is in a week's review
  # once, and the unique index holds it). One transaction-scoped advisory lock
  # orders two samples at once.
  #
  # Marking writes one review_marked audit event with the conversation id and
  # the verdict, never the note.
  module WeeklyReview
    FEATURE_KEY = TurnEnvelope::FEATURE_KEY
    SAMPLE_SIZE = 10
    WINDOW_DAYS = 7
    WEEKS_SHOWN = 12
    LOCK_KEY = "study_helper_weekly_review".freeze

    # One school's review week and sampling window at a moment.
    Week = Data.define(:school_id, :sample_week, :window_start)

    module_function

    # schools: [id, time_zone] pairs, read here unless the caller already
    # holds them (sample! reads them under its lock).
    def school_weeks(now, schools = School.order(:id).pluck(:id, :time_zone))
      schools.map do |school_id, zone|
        local = now.in_time_zone(zone)
        Week.new(school_id: school_id, sample_week: local.to_date.beginning_of_week(:monday),
          window_start: (local - (WINDOW_DAYS - 1).days).beginning_of_day)
      end
    end

    # Every row in each school's current review week, expired or not.
    def week_marks(weeks)
      scopes = weeks.group_by(&:sample_week).map do |sample_week, group|
        StudyHelperReviewMark.where(sample_week: sample_week, school_id: group.map(&:school_id))
      end
      scopes.empty? ? StudyHelperReviewMark.none : scopes.reduce(:or)
    end

    # The current week's sample as the owner sees it, open or marked: live
    # marks on live conversations.
    def current_marks(weeks, now: Time.current)
      week_marks(weeks).live(now).where(thread_id: StudyHelperThread.live(now).select(:id))
    end

    # Live conversations in each school's sampling window.
    def window_threads(weeks, now: Time.current)
      scopes = weeks.group_by(&:window_start).map do |window_start, group|
        StudyHelperThread.where(school_id: group.map(&:school_id), last_message_at: window_start..now)
      end
      return StudyHelperThread.none if scopes.empty?

      scopes.reduce(:or).live(now)
    end

    # Adds conversations to the current week until SAMPLE_SIZE are open.
    # Returns how many were added.
    #
    # Locks first, in the operator purge's order: every school row FOR SHARE,
    # by id, before any helper row. A purge holds its school FOR NO KEY UPDATE
    # while it deletes that school's threads, so a sample and a purge
    # serialize on the school row and never hold each other's rows in the
    # opposite order. FOR SHARE leaves turn admission (also FOR SHARE) and
    # other samples free; the advisory lock then orders two samples.
    #
    # The school rows (id and time zone) are read once, in the locked query,
    # and the weeks built from them.
    #
    # A thread can still go by another path (a cohort or account deleted)
    # between the draw and the insert. The insert runs in a savepoint, and a
    # rejected thread key draws the whole sample again, once, under the same
    # locks.
    def sample!(reviewer:, now: Time.current)
      StudyHelperReviewMark.transaction do
        schools = School.order(:id).lock("FOR SHARE").pluck(:id, :time_zone)
        StudyHelperReviewMark.connection.execute(
          "SELECT pg_advisory_xact_lock(hashtextextended(#{StudyHelperReviewMark.connection.quote(LOCK_KEY)}, 0))"
        )
        weeks = school_weeks(now, schools)
        wanted = SAMPLE_SIZE - current_marks(weeks, now: now).where(verdict: nil).count
        next 0 unless wanted.positive?

        week_of = weeks.index_by(&:school_id)
        attempts = 0
        begin
          attempts += 1
          picks = pick_threads(weeks, now, wanted)
          next 0 if picks.empty?

          # Inserted in thread id order: each row's key check takes FOR KEY
          # SHARE on its thread in insert order, and every other writer that
          # locks several threads (TurnRecorder.reset_ladder!, the purge)
          # does so in ascending id order. The random draw picked the set;
          # the order is only the insert's.
          rows = picks.sort_by(&:first).map do |thread_id, school_id|
            {
              school_id: school_id, thread_id: thread_id, reviewer_user_id: reviewer.id,
              sample_week: week_of.fetch(school_id).sample_week,
              content_expires_at: now + StudyHelperReviewMark::CONTENT_RETENTION,
              metadata_expires_at: now + StudyHelperReviewMark::METADATA_RETENTION,
              created_at: now, updated_at: now
            }
          end
          StudyHelperReviewMark.transaction(requires_new: true) do
            StudyHelperReviewMark.insert_all(rows, unique_by: :idx_study_helper_review_marks_thread_week, returning: [ :id ]).length
          end
        rescue ActiveRecord::InvalidForeignKey
          retry if attempts < 2
          raise
        end
      end
    end

    # Up to count random [thread id, school id] pairs in the windows, not yet
    # in their school's review week.
    def pick_threads(weeks, now, count)
      window_threads(weeks, now: now).where.not(id: week_marks(weeks).select(:thread_id))
        .reorder(Arel.sql("random()")).limit(count).pluck(:id, :school_id)
    end

    # Marks one sampled conversation. note: already cleaned, or nil. A save
    # that changes nothing writes nothing. The note's 90 days start when its
    # text is written: changing only the verdict keeps its expiry. Returns
    # the mark.
    def mark!(mark, reviewer:, verdict:, note:, now: Time.current)
      raise ArgumentError, "unknown verdict" unless StudyHelperReviewMark::VERDICTS.include?(verdict)

      StudyHelperReviewMark.transaction do
        mark.lock!
        note_changed = mark.live_note(now) != note
        next mark if mark.verdict == verdict && !note_changed

        expires_at = if note.present? && note_changed
          [ now + StudyHelperReviewMark::CONTENT_RETENTION, mark.metadata_expires_at ].min
        else
          mark.content_expires_at
        end
        mark.update!(verdict: verdict, note: note, marked_at: now, reviewer_user_id: reviewer.id, content_expires_at: expires_at)
        thread = mark.thread
        AiAuditEvent.create!(
          school_id: mark.school_id, feature_key: FEATURE_KEY, event_type: "review_marked",
          actor_user_id: reviewer.id, subject_user_id: thread.user_id, cohort_id: thread.cohort_id,
          payload_meta: { "conversation_id" => thread.id, "review_status" => verdict },
          expires_at: now + AiAuditEvent::DEFAULT_RETENTION, created_at: now
        )
        mark
      end
    end

    # How many conversations were sampled, reviewed and marked a problem in
    # each of the last WEEKS_SHOWN review weeks that have any, newest first:
    # live marks on live conversations, like every other list here.
    def week_counts(now: Time.current)
      rows = StudyHelperReviewMark.live(now).where(thread_id: StudyHelperThread.live(now).select(:id)).group(:sample_week).order(sample_week: :desc).limit(WEEKS_SHOWN)
        .pluck(:sample_week, Arel.sql("COUNT(*)"), Arel.sql("COUNT(verdict)"), Arel.sql("COUNT(*) FILTER (WHERE verdict = 'problem')"))
      rows.map do |sample_week, sampled, reviewed, problems|
        { sample_week: sample_week.iso8601, sampled_count: sampled, reviewed_count: reviewed, problem_count: problems }
      end
    end

    # The rows for a list of marks: the conversation as the staff list shows
    # it, its school and cohort, and the mark. A fixed number of queries
    # whatever the list's length.
    def rows(marks, now: Time.current)
      threads = marks.map(&:thread)
      ActiveRecord::Associations::Preloader.new(records: threads, associations: [ :user, :school, :cohort, { content_block: :lesson } ]).call
      conversations = ConversationView.list_rows(threads).index_by { |row| row[:id] }
      marks.map { |mark| mark_json(mark, conversations.fetch(mark.thread_id), now: now) }
    end

    def mark_json(mark, conversation, now: Time.current)
      thread = mark.thread
      {
        id: mark.id,
        sample_week: mark.sample_week.iso8601,
        verdict: mark.verdict,
        note: mark.live_note(now),
        marked_at: mark.marked_at&.iso8601,
        school: { id: thread.school_id, name: thread.school.name },
        cohort: { id: thread.cohort_id, name: thread.cohort.name },
        conversation: conversation
      }
    end
  end
end
