module StudyHelper
  # The only code that writes study helper threads, messages, exercise
  # counters and flags. Every write takes its locks in one order: the school
  # (FOR SHARE), then the cohort-copy lock protocol: cohort (FOR SHARE), the
  # block (FOR KEY SHARE, as every learner write does; FOR SHARE for the serve
  # commit, which also holds off block edits), the turn, the thread (threads
  # in id order for a staff reset), then the counter. A cohort copy either
  # committed first, and the block is resolved through the cohort's content
  # redirect, or waits for this commit and then moves the new rows with the
  # cohort's other threads and counters.
  #
  # A worrying match is written here too (record_worrying!), with its flag,
  # alert window claim and Leon's notification in the same transaction.
  #
  # The school row comes first, as it does for turn admission and the
  # envelope reservation. The operator purge and a readiness change hold it
  # FOR NO KEY UPDATE for their whole transaction, so the recorder waits for
  # them before it takes any lock of its own: a purge that committed first
  # deleted the turn, and the recorder saves nothing; a readiness clear that
  # committed first is seen by the serve check.
  module TurnRecorder
    Committed = Data.define(:status, :reason)
    # A day's third new thread on one exercise raises many_new_threads.
    MANY_NEW_THREADS = 3
    # A thread's third request for the answer raises repeated_answer_requests.
    REPEATED_ANSWER_REQUESTS = 3
    # Another protected block's solution or Stuck? boxes changed after the
    # reply was checked against them.
    PROTECTION_CHANGED = "protection_changed".freeze
    # The turn's daily hold couldn't be committed (it was released, or the
    # turn never took one), so the reply isn't saved: a reply never lands
    # uncounted.
    QUOTA_NOT_HELD = "quota_not_held".freeze
    # The statuses a worrying match can end a turn from (record_worrying!).
    WORRYING_FROM = %w[received in_progress interrupted].freeze

    module_function

    # The success boundary: the student message and the reply the learner
    # sees, saved only while the turn is live, the helper is still available
    # for the learner on this block (the serve check) and the block still has
    # the turn's snapshot digest. The block is locked FOR SHARE for the whole
    # transaction, so no edit commits between the serve check and the digest
    # check, and the digest is read again after the serve check, from the row
    # the check authorized. The deadline is read after the lock waits and the
    # serve check, and once more just before the learner-visible writes, so a
    # wait or a slow check that crosses it can't save a late reply. A block
    # deleted meanwhile is an unavailable outcome.
    #
    # reply: the text the learner sees, of kind reply, corrective or
    # fallback. ladder: the step decided for this reply (Ladder::Decision),
    # written here with the counter. example_used: the reply showed its
    # step-3 example. answer_request: the student asked for the answer (the
    # reply's flag or AnswerRequestCheck), counted on the thread; the third
    # raises repeated_answer_requests. kept: the turn's model replies
    # no learner sees (TurnOutcome::Kept), written staff-only and flagged
    # between the student's message and the reply. shown_lines: the code the
    # reply shows (ReplyCheck::Result#shown_lines), added to the counter's
    # totals, which only grow: a staff reset and New question keep them.
    # other_protection: the digest of the course's other protected text the
    # reply was checked against (ProtectedText); when it no longer matches,
    # the reply is refused like one whose own block changed. Nil for the
    # fallback, which is server text.
    #
    # The turn's daily hold is committed last, in the same transaction (lock
    # order: counter, then the quota bucket and hold), so the reply and the
    # message it uses land together, once per turn whichever kind it is.
    def commit!(turn:, subject:, thread_id:, student_message:, redactions:, reply:, check_outcome:, ladder:, example_used: false,
                code_card: nil, answer_request: false, kind: "reply", kept: [], shown_lines: {}, other_protection: nil)
      result = nil
      StudyHelperThread.transaction do
        school = lock_school!(subject)
        begin
          cohort, block = lock_cohort_and_block!(subject, strength: "FOR SHARE")
        rescue ActiveRecord::RecordNotFound
          result = Committed.new(status: :unavailable, reason: Availability::BLOCK_NOT_IN_COURSE)
          raise ActiveRecord::Rollback
        end
        # Gone when an operator purge deleted the learner's records: save nothing.
        locked = StudyHelperTurn.lock.find_by(id: turn.id)
        unless locked
          result = Committed.new(status: :purged, reason: "turn_purged")
          raise ActiveRecord::Rollback
        end
        unless locked.live?(Time.current)
          result = Committed.new(status: :late, reason: nil)
          raise ActiveRecord::Rollback
        end

        serving = Availability::Subject.new(user: subject.user, context: subject.context, cohort: cohort, block: block)
        begin
          serving.require!(point: :serve)
        rescue Availability::Unavailable => e
          result = Committed.new(status: :unavailable, reason: e.reason)
          raise ActiveRecord::Rollback
        end
        unless BlockSnapshot.matches?(block.id, locked.block_fingerprint, learner: serving)
          result = Committed.new(status: :unavailable, reason: Availability::BLOCK_CHANGED)
          raise ActiveRecord::Rollback
        end
        if other_protection && ProtectedText.digest(cohort.curriculum, except_id: block.id) != other_protection
          result = Committed.new(status: :unavailable, reason: PROTECTION_CHANGED)
          raise ActiveRecord::Rollback
        end

        now = Time.current
        thread = lock_or_create_thread!(subject, cohort, block, thread_id, learner_visible: true, now: now)
        created = thread.previously_new_record?
        newly_visible = created || !thread.learner_visible
        counter = lock_or_create_counter!(thread, now)
        now = Time.current
        unless locked.live?(now)
          result = Committed.new(status: :late, reason: nil)
          raise ActiveRecord::Rollback
        end

        # A staff reset while this turn ran wins: the thread keeps the reset
        # step and the example isn't counted. A thread made here (the one the
        # request named is gone) starts at step 0.
        reset = counter.reset_since?(locked.created_at)
        step = if created then Ladder::ASK
        elsif reset then thread.ladder_step
        else ladder.step
        end
        _student, *kept_messages, reply_message = StudyHelperMessage.create_quietly!([
          message_row(thread, locked, role: "student", kind: "student", visibility: "student", body: student_message, redactions: redactions,
            code_card: code_card, now: now, ladder_step: step, error_turn: ladder.error_turn, error_digest: ladder.error_digest),
          *kept_rows(thread, locked, kept, now: now, ladder_step: step),
          message_row(thread, locked, role: "assistant", kind: kind, visibility: "student", body: reply, check_outcome: check_outcome,
            now: now, ladder_step: step)
        ])
        flag_kept!(thread, locked, kept_messages, now)
        answer_requests = thread.answer_request_count + (answer_request ? 1 : 0)
        thread.update!(
          learner_visible: true, message_count: thread.message_count + 2, last_message_at: now,
          answer_request_count: answer_requests,
          ladder_step: step, highest_step: [ thread.highest_step, step ].max,
          metadata_expires_at: now + StudyHelperThread::METADATA_RETENTION
        )
        counter.update!(
          examples_used: counter.examples_used + (!reset && example_used && step == Ladder::EXAMPLE && counter.examples_left.positive? ? 1 : 0),
          read_error_digests: Ladder.read_errors(counter.read_error_digests, ladder.error_digest),
          shown_raw_digests: counter.shown_raw_digests | Array(shown_lines[:raw]),
          shown_structural_digests: counter.shown_structural_digests | Array(shown_lines[:structural]),
          metadata_expires_at: now + StudyHelperExerciseCounter::METADATA_RETENTION
        )
        flag!(thread, "reached_step_4", turn: locked, message: reply_message, now: now) if step == Ladder::HAND_OFF
        if answer_request && answer_requests >= REPEATED_ANSWER_REQUESTS
          flag!(thread, "repeated_answer_requests", turn: locked, message: reply_message, now: now)
        end
        if newly_visible && new_threads_today(thread, school, now) >= MANY_NEW_THREADS
          flag!(thread, "many_new_threads", turn: locked, message: reply_message, now: now)
        end
        unless Ai::Throttles.commit_quota!(hold_token: locked.quota_hold_token, now: now).ok?
          result = Committed.new(status: :unavailable, reason: QUOTA_NOT_HELD)
          raise ActiveRecord::Rollback
        end
        locked.update!(status: "completed", thread_id: thread.id, error_code: nil, completed_at: now)
        result = Committed.new(status: :completed, reason: nil)
      end
      result
    end

    # The model replies no learner sees (blocked, malformed, suppressed or
    # discarded late; TurnOutcome::Kept), kept for staff with the student's
    # message once beside them, each with its blocked_reply flag. A thread
    # made here stays staff-only until a learner-visible message lands in
    # it. Ends the turn in the same transaction.
    #
    # A reply that arrives after a later send already expired the turn
    # (interrupted at admission) is still kept, and the turn, still terminal,
    # becomes discarded_late: past its deadline with a model reply (design
    # note 5.6). Once the turn has messages, a second call does nothing.
    def record_staff_only!(turn:, subject:, thread_id:, student_message:, redactions:, replies:,
                           status:, error_code:, code_card: nil, ladder_step: 0, now: Time.current)
      StudyHelperThread.transaction do
        lock_school!(subject)
        cohort, block = lock_cohort_and_block!(subject)
        locked = StudyHelperTurn.lock.find(turn.id)
        next if locked.status == "completed" || StudyHelperMessage.exists?(turn_id: locked.id)

        thread = lock_or_create_thread!(subject, cohort, block, thread_id, learner_visible: false, now: now)
        _student, *kept_messages = StudyHelperMessage.create_quietly!([
          message_row(thread, locked, role: "student", kind: "student", visibility: "staff_only", body: student_message, redactions: redactions,
            code_card: code_card, now: now, ladder_step: ladder_step),
          *kept_rows(thread, locked, replies, now: now, ladder_step: ladder_step)
        ])
        flag_kept!(thread, locked, kept_messages, now)
        thread.update!(last_message_at: now, metadata_expires_at: now + StudyHelperThread::METADATA_RETENTION)
        if !locked.terminal?
          locked.update!(status: status, error_code: error_code, thread_id: thread.id, completed_at: now)
        elsif locked.status == "interrupted"
          locked.update!(status: "discarded_late", error_code: error_code, thread_id: thread.id)
        else
          locked.update!(thread_id: thread.id)
        end
      end
    end

    # The turn a worrying message ended (design note G5, WorryingAlert): the
    # student's message, any reply the reply check already blocked (kept,
    # each flagged), the model's worrying reply staff-only as
    # discarded_worrying (model_reply, on a model flag), and the fixed text
    # the learner sees (WorryingText), with one worrying flag, the alert
    # window claim and Leon's in-app notification (WorryingAlert.alert!).
    # The turn becomes worrying and nothing is counted: no ladder step, no
    # counter, no daily message.
    #
    # The turn may be received (the phrase list), in_progress (a model flag,
    # even past its deadline) or interrupted (a model flag on a turn a later
    # send expired while the call ran), because an alert matters more than a
    # tidy turn. A turn already worrying returns its flag and writes nothing;
    # any other status, or a turn a purge deleted, returns nil. The helper's
    # availability isn't rechecked: the learner still gets the fixed text and
    # Leon the alert. student_message: the screened message, or nil when the
    # screen would block it, which keeps the student's row staff-only with no
    # text. Returns the flag.
    def record_worrying!(turn:, subject:, thread_id:, student_message:, redactions:, code_card:, kept:, model_reply:, ladder_step:)
      flag = nil
      StudyHelperThread.transaction do
        school = lock_school!(subject)
        cohort, block = lock_cohort_and_block!(subject)
        locked = StudyHelperTurn.lock.find_by(id: turn.id)
        next unless locked

        if locked.status == "worrying"
          flag = StudyHelperFlag.find_by(turn_id: locked.id, kind: "worrying")
          next
        end
        next unless WORRYING_FROM.include?(locked.status)

        now = Time.current
        thread = lock_or_create_thread!(subject, cohort, block, thread_id, learner_visible: true, now: now)
        shown = !student_message.nil?
        rows = [
          message_row(thread, locked, role: "student", kind: "student", visibility: shown ? "student" : "staff_only", body: student_message,
            redactions: redactions, code_card: code_card, now: now, ladder_step: ladder_step),
          *kept_rows(thread, locked, kept, now: now, ladder_step: ladder_step)
        ]
        if model_reply
          rows << message_row(thread, locked, role: "assistant", kind: "discarded_worrying", visibility: "staff_only", body: model_reply,
            check_outcome: { "flags" => { "worrying" => true } }, now: now, ladder_step: ladder_step)
        end
        rows << message_row(thread, locked, role: "assistant", kind: "worrying_fixed", visibility: "student", body: WorryingText.text,
          now: now, ladder_step: ladder_step)
        _student, *kept_messages = StudyHelperMessage.create_quietly!(rows)
        fixed = kept_messages.pop
        discarded = kept_messages.pop if model_reply
        flag_kept!(thread, locked, kept_messages, now)
        flag = StudyHelperFlag.create!(
          school_id: thread.school_id, thread_id: thread.id, kind: "worrying", turn_id: locked.id, message_id: (discarded || fixed).id,
          alert_state: "in_app_only", created_at: now, metadata_expires_at: now + StudyHelperFlag::METADATA_RETENTION
        )
        WorryingAlert.alert!(flag, school: school, user_id: subject.user.id, now: now)
        thread.update!(
          learner_visible: true, message_count: thread.message_count + (shown ? 2 : 1), last_message_at: now,
          metadata_expires_at: now + StudyHelperThread::METADATA_RETENTION
        )
        locked.update!(status: "worrying", thread_id: thread.id, error_code: nil, completed_at: now)
      end
      flag
    end

    # Staff reset a learner's ladder and example budget on one exercise: every
    # thread of theirs on the block goes back to step 0, the counter's
    # examples to 0, and ladder_reset_at to now, so a turn already in flight
    # still shows its reply but leaves the reset alone (commit!). Errors read
    # and the code shown are kept. A cohort copy that committed after the
    # caller chose the block moved its threads and counter, so the block is
    # resolved through the cohort's content redirect under the cohort lock,
    # as the staff member sees it in that cohort.
    # Audited as ladder_reset in the same transaction. Returns the counter.
    def reset_ladder!(context:, cohort:, user:, block:, actor:, now: Time.current)
      StudyHelperThread.transaction do
        School.lock("FOR SHARE").find(context.school_id)
        cohort = Cohort.lock("FOR SHARE").find(cohort.id)
        block_id = current_block_id(actor, context, cohort, block.id)
        ContentBlock.lock_for_learner_write!(block_id)
        block = ContentBlock.uncached { ContentBlock.find(block_id) }
        threads = StudyHelperThread.live(now).where(school_id: cohort.school_id, cohort_id: cohort.id, user_id: user.id, content_block_id: block.id)
        thread_ids = threads.order(:id).lock.pluck(:id)
        StudyHelperThread.where(id: thread_ids).update_all(ladder_step: Ladder::ASK, updated_at: now) if thread_ids.any?
        counter = lock_or_create_counter_for!(school_id: cohort.school_id, cohort_id: cohort.id, user_id: user.id,
          curriculum_id: block.curriculum_id, content_block_id: block.id, now: now)
        counter.update!(examples_used: 0, ladder_reset_at: now, metadata_expires_at: now + StudyHelperExerciseCounter::METADATA_RETENTION)
        AiAuditEvent.create!(
          school_id: cohort.school_id, feature_key: TurnEnvelope::FEATURE_KEY, event_type: "ladder_reset",
          actor_user_id: actor.id, subject_user_id: user.id, cohort_id: cohort.id,
          payload_meta: { "lesson_id" => block.lesson_id, "content_block_id" => block.id, "reason" => "staff_reset" },
          expires_at: now + AiAuditEvent::DEFAULT_RETENTION, created_at: now
        )
        counter
      end
    end

    def lock_school!(subject)
      School.lock("FOR SHARE").find(subject.context.school_id)
    end

    # The learner's counter on the thread's exercise, locked; made when it
    # doesn't exist yet. Keyed by the locked thread's block, never the
    # request's.
    def lock_or_create_counter!(thread, now)
      lock_or_create_counter_for!(**thread.slice(:school_id, :cohort_id, :user_id, :curriculum_id, :content_block_id).symbolize_keys, now: now)
    end

    # Locks the learner's counter on the exercise, creating one when absent.
    # Retries once if a concurrent retention purge deleted an expired counter
    # between insert_all and lock.find_by, and wipes an expired counter still
    # waiting for the hourly purge to fresh defaults under its row lock so the
    # recorder, TurnService and LaddersController agree on expiry.
    def lock_or_create_counter_for!(school_id:, cohort_id:, user_id:, curriculum_id:, content_block_id:, now:)
      key = { school_id: school_id, cohort_id: cohort_id, user_id: user_id, content_block_id: content_block_id }
      counter = nil
      2.times do
        StudyHelperExerciseCounter.insert_all(
          [ key.merge(curriculum_id: curriculum_id, metadata_expires_at: now + StudyHelperExerciseCounter::METADATA_RETENTION,
            created_at: now, updated_at: now) ],
          unique_by: :idx_study_helper_exercise_counters_learner_block
        )
        counter = StudyHelperExerciseCounter.lock.find_by(key)
        break if counter
      end
      raise ActiveRecord::RecordNotFound, "StudyHelperExerciseCounter missing after retry" unless counter

      if counter.metadata_expires_at <= now
        counter.update!(
          curriculum_id: curriculum_id, examples_used: 0, read_error_digests: [], shown_raw_digests: [],
          shown_structural_digests: [], ladder_reset_at: nil,
          metadata_expires_at: now + StudyHelperExerciseCounter::METADATA_RETENTION
        )
      end
      counter
    end

    # The learner's learner-visible threads on the thread's exercise (this
    # cohort) started on the school-local day of `now`, this one included.
    def new_threads_today(thread, school, now)
      local = now.in_time_zone(school.time_zone)
      StudyHelperThread.learner_visible
        .where(school_id: thread.school_id, cohort_id: thread.cohort_id, user_id: thread.user_id, content_block_id: thread.content_block_id)
        .where(created_at: local.beginning_of_day...local.end_of_day).count
    end

    def kept_rows(thread, turn, replies, now:, ladder_step:)
      replies.map do |kept|
        message_row(thread, turn, role: "assistant", kind: kept.kind, visibility: "staff_only", body: kept.body,
          check_outcome: kept.check_outcome, now: now, ladder_step: ladder_step)
      end
    end

    # One blocked_reply flag per kept reply, on its message.
    def flag_kept!(thread, turn, messages, now)
      return if messages.empty?

      StudyHelperFlag.insert_all!(messages.map do |message|
        { school_id: thread.school_id, thread_id: thread.id, kind: "blocked_reply", turn_id: turn.id, message_id: message.id, created_at: now,
          metadata_expires_at: now + StudyHelperFlag::METADATA_RETENTION }
      end)
    end

    # A flag kept once per thread and kind.
    def flag!(thread, kind, turn:, message:, now:)
      StudyHelperFlag.insert_all(
        [ { school_id: thread.school_id, thread_id: thread.id, kind: kind, turn_id: turn.id, message_id: message.id, created_at: now,
            metadata_expires_at: now + StudyHelperFlag::METADATA_RETENTION } ],
        unique_by: :idx_study_helper_flags_once_per_thread
      )
    end

    def lock_cohort_and_block!(subject, strength: "FOR KEY SHARE")
      cohort = Cohort.lock("FOR SHARE").find(subject.cohort.id)
      block_id = current_block_id(subject.user, subject.context, cohort, subject.block.id)
      ContentBlock.lock_for_learner_write!(block_id, strength: strength)
      [ cohort, ContentBlock.uncached { ContentBlock.find(block_id) } ]
    end

    # The block's id in the locked cohort's curriculum: unchanged unless a
    # cohort copy moved it. viewer: the user the context is for.
    def current_block_id(viewer, context, cohort, block_id)
      return block_id if ContentBlock.where(id: block_id, curriculum_id: cohort.curriculum_id).exists?

      MovedContent.id_for(viewer, "ContentBlock", block_id, cohort_id: cohort.id, context: context)
    end

    # The thread the request named, when it is still the learner's on this
    # cohort and (resolved) block; otherwise a new one.
    def lock_or_create_thread!(subject, cohort, block, thread_id, learner_visible:, now:)
      if thread_id.present?
        thread = StudyHelperThread.lock.find_by(
          id: thread_id, school_id: cohort.school_id, user_id: subject.user.id, cohort_id: cohort.id, content_block_id: block.id
        )
        return thread if thread
      end

      StudyHelperThread.create!(
        school_id: cohort.school_id, cohort_id: cohort.id, user_id: subject.user.id, curriculum_id: block.curriculum_id,
        content_block_id: block.id, learner_visible: learner_visible, last_message_at: now,
        metadata_expires_at: now + StudyHelperThread::METADATA_RETENTION
      )
    end

    # code_card: the student's screened code, on the student's message only.
    def message_row(thread, turn, role:, kind:, visibility:, body:, now:, redactions: [], check_outcome: {}, code_card: nil, ladder_step: 0,
                    error_turn: false, error_digest: nil)
      {
        school_id: thread.school_id, thread_id: thread.id, turn_id: turn.id, role: role, kind: kind, visibility: visibility,
        body: body, code_card: code_card, redactions: redactions, check_outcome: check_outcome, ladder_step: ladder_step,
        error_turn: error_turn, error_digest: error_digest,
        content_expires_at: now + StudyHelperMessage::CONTENT_RETENTION, created_at: now,
        **VersionSet.current.transform_keys(&:to_sym)
      }
    end
  end
end
