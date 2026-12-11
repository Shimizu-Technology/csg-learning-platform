module StudyHelper
  # The helper's user-content purger for Ai::OperatorPurger: one learner's
  # study helper records at one school (design note section 12). It deletes
  # the turns, then the threads, whose deletion cascades to their messages (the
  # student's text and every reply, staff-only ones too) and flags, after
  # deleting the threads' weekly review marks and the notifications whose
  # notifiable is one of those flags (Leon's worrying-message alerts, which
  # have no foreign key to cascade), then the learner's exercise counters,
  # alert windows, readiness and disclosure acknowledgements, and clears the
  # user's staff attribution (reviewer_user_id, set_by_user_id,
  # recorded_by_user_id) across helper tables at the school. Deleting a thread
  # also nulls the thread of any help request link Ask Leon made to it (the
  # foreign key's ON DELETE SET NULL: staff see "Conversation expired") and
  # leaves any DM whose source was that thread rendering "Shared item
  # unavailable". Nothing writes content back, so no message text or note
  # reaches a log. The order matches TurnRecorder's (turn, thread, then
  # counter), so a send in flight or a staff ladder reset can't deadlock with
  # it. Ai::OperatorPurger already holds the school row FOR NO KEY UPDATE,
  # which turn admission and readiness writes wait on, so no new turn or
  # readiness row appears after the purge selects them. Other schools' rows,
  # other learners' at this school, and unsettled spend holds are untouched.
  #
  # Its retention purgers for Ai::RetentionPurger (hourly):
  # - Content purge (with retained_probe for /privacy): nulls expired message
  #   bodies and code cards and expired weekly review notes at each row's
  #   content_expires_at (90 days by default).
  # - Metadata purge: deletes expired turns, review marks, threads (taking
  #   school FOR SHARE and locking referencing turns before locking threads so
  #   ON DELETE SET NULL on study_helper_turns.thread_id never waits on a
  #   concurrent operator purge or turn write, then deleting worrying flags'
  #   notifications and threads), remaining expired flags (with their
  #   notifications), expired exercise counters (flags before counters,
  #   turn -> thread -> counter order), and alert windows older than 24 hours.
  # Each step runs in short batched transactions with FOR UPDATE SKIP LOCKED
  # (skipping rows held by concurrent transactions rather than blocking), and
  # a step that fails is reported without stopping the steps after it; the
  # first failure is raised once every step has run, so the task reports it.
  module Purger
    FEATURE_KEY = TurnEnvelope::FEATURE_KEY
    DEFAULT_BATCH_SIZE = 200

    module_function

    def register!
      Ai::OperatorPurger.register_user_content_purger(FEATURE_KEY, method(:purge_user_content))
      Ai::RetentionPurger.register_content_purger(
        FEATURE_KEY,
        method(:purge_expired_content),
        retained_probe: method(:retained_content?)
      )
      Ai::RetentionPurger.register_metadata_purger(FEATURE_KEY, method(:purge_expired_metadata))
    end

    # Registered as RetentionPurger retained_probe so /privacy keeps a retired
    # entry visible while any unpurged message text, code card, or review note
    # remains at that school.
    def retained_content?(school_id:, feature_key: FEATURE_KEY, now: Time.current)
      _ = now
      return false unless school_id && feature_key.to_s == FEATURE_KEY

      StudyHelperMessage.where(school_id: school_id).where("body IS NOT NULL OR code_card IS NOT NULL").exists? ||
        StudyHelperReviewMark.where(school_id: school_id).where.not(note: nil).exists?
    end

    # Registered on Ai::RetentionPurger: content past its expiry. Returns the
    # number of rows changed.
    def purge_expired_content(now: Time.current, batch_size: DEFAULT_BATCH_SIZE)
      run_steps(
        "content",
        messages: -> { null_expired_message_content!(now: now, batch_size: batch_size) },
        review_notes: -> { null_expired_review_notes!(now: now, batch_size: batch_size) }
      )
    end

    # Registered on Ai::RetentionPurger: metadata past its expiry. Returns the
    # number of rows deleted. Step order follows TurnRecorder and
    # purge_user_content (turn -> thread -> flag -> counter), with flags
    # deleted before counters.
    def purge_expired_metadata(now: Time.current, batch_size: DEFAULT_BATCH_SIZE)
      run_steps(
        "metadata",
        turns: -> { delete_expired_turns!(now: now, batch_size: batch_size) },
        review_marks: -> { delete_expired_review_marks!(now: now, batch_size: batch_size) },
        threads: -> { delete_expired_threads!(now: now, batch_size: batch_size) },
        flags: -> { delete_expired_flags!(now: now, batch_size: batch_size) },
        counters: -> { delete_expired_counters!(now: now, batch_size: batch_size) },
        alert_windows: -> { delete_expired_alert_windows!(now: now, batch_size: batch_size) }
      )
    end

    def run_steps(kind, steps)
      total = 0
      first_error = nil
      steps.each do |name, step|
        total += step.call
      rescue StandardError => error
        first_error ||= error
        Rails.error.report(error, context: { task: "ai_retention_purge", step: "study_helper_#{kind}:#{name}" })
      end
      raise first_error if first_error

      total
    end

    def null_expired_message_content!(now:, batch_size:)
      total = 0
      loop do
        changed = StudyHelperMessage.transaction do
          ids = StudyHelperMessage.where("body IS NOT NULL OR code_card IS NOT NULL")
            .where(content_expires_at: ..now)
            .order(:id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").pluck(:id)
          ids.empty? ? 0 : StudyHelperMessage.where(id: ids).update_all(body: nil, code_card: nil)
        end
        total += changed
        break if changed < batch_size
      end
      total
    end

    def null_expired_review_notes!(now:, batch_size:)
      total = 0
      loop do
        changed = StudyHelperReviewMark.transaction do
          ids = StudyHelperReviewMark.where.not(note: nil).where(content_expires_at: ..now)
            .order(:id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").pluck(:id)
          ids.empty? ? 0 : StudyHelperReviewMark.where(id: ids).update_all(note: nil, updated_at: now)
        end
        total += changed
        break if changed < batch_size
      end
      total
    end

    def delete_expired_turns!(now:, batch_size:)
      total = 0
      loop do
        deleted = StudyHelperTurn.transaction do
          ids = StudyHelperTurn.where(metadata_expires_at: ..now)
            .order(:id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").pluck(:id)
          ids.empty? ? 0 : StudyHelperTurn.where(id: ids).delete_all
        end
        total += deleted
        break if deleted < batch_size
      end
      total
    end

    def delete_expired_review_marks!(now:, batch_size:)
      total = 0
      loop do
        deleted = StudyHelperReviewMark.transaction do
          ids = StudyHelperReviewMark.where(metadata_expires_at: ..now)
            .order(:id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").pluck(:id)
          ids.empty? ? 0 : StudyHelperReviewMark.where(id: ids).delete_all
        end
        total += deleted
        break if deleted < batch_size
      end
      total
    end

    def delete_expired_threads!(now:, batch_size:)
      total = 0
      after_id = 0
      loop do
        candidates = StudyHelperThread.where(metadata_expires_at: ..now)
          .where("id > ?", after_id).order(:id).limit(batch_size).pluck(:id, :school_id, :cohort_id)
        break if candidates.empty?

        after_id = candidates.last.first
        candidate_school_ids = candidates.map { |_, school_id, _| school_id }.uniq.sort
        total += StudyHelperThread.transaction do
          # Take School FOR SHARE (SKIP LOCKED) and Cohort FOR SHARE (SKIP LOCKED)
          # in id order first so this batch does not collide with Ai::OperatorPurger
          # (which holds School FOR NO KEY UPDATE) or Cohort#destroy (which holds
          # Cohort FOR NO KEY UPDATE, deletes DMs/help requests that lock Ask Leon
          # flags via ON DELETE SET NULL, and then locks threads). Then lock
          # referencing turns (FOR UPDATE SKIP LOCKED) BEFORE locking threads,
          # matching TurnRecorder and purge_user_content (school -> cohort -> turn
          # -> thread -> flag): any thread with a locked cohort, turn, or flag is
          # dropped from this batch so ON DELETE SET NULL/CASCADE never blocks or
          # deadlocks on that row.
          locked_school_ids = School.where(id: candidate_school_ids).order(:id).lock("FOR SHARE SKIP LOCKED").pluck(:id).to_set
          next 0 if locked_school_ids.empty?

          school_candidates = candidates.select { |_, school_id, _| locked_school_ids.include?(school_id) }
          candidate_cohort_ids = school_candidates.map { |_, _, cohort_id| cohort_id }.uniq.sort
          locked_cohort_ids = Cohort.where(id: candidate_cohort_ids).order(:id).lock("FOR SHARE SKIP LOCKED").pluck(:id).to_set
          next 0 if locked_cohort_ids.empty?

          eligible_candidates = school_candidates.select { |_, _, cohort_id| locked_cohort_ids.include?(cohort_id) }
          next 0 if eligible_candidates.empty?

          eligible_ids = eligible_candidates.map(&:first)
          eligible_school_ids = eligible_candidates.map { |_, school_id, _| school_id }.uniq.sort
          all_turns = StudyHelperTurn.where(school_id: eligible_school_ids, thread_id: eligible_ids).pluck(:id, :thread_id)
          locked_turn_ids = if all_turns.any?
            StudyHelperTurn.where(id: all_turns.map(&:first)).order(:id).lock("FOR UPDATE SKIP LOCKED").pluck(:id).to_set
          else
            Set.new
          end
          busy_thread_ids = all_turns.each_with_object(Set.new) do |(turn_id, thread_id), busy|
            busy << thread_id unless locked_turn_ids.include?(turn_id)
          end

          lockable_ids = eligible_ids.reject { |id| busy_thread_ids.include?(id) }
          next 0 if lockable_ids.empty?

          locked_rows = StudyHelperThread.where(id: lockable_ids, metadata_expires_at: ..now)
            .order(:id).lock("FOR UPDATE SKIP LOCKED").pluck(:id, :school_id)
          next 0 if locked_rows.empty?

          locked_ids = locked_rows.map(&:first)
          locked_thread_schools = locked_rows.map(&:last).uniq
          # Recheck after locking threads in case a turn attached between the turn check and the thread lock.
          new_turn_threads = StudyHelperTurn.where(school_id: locked_thread_schools, thread_id: locked_ids)
            .where.not(id: locked_turn_ids.to_a).distinct.pluck(:thread_id)
          locked_ids -= new_turn_threads
          next 0 if locked_ids.empty?

          all_flags = StudyHelperFlag.where(school_id: locked_thread_schools, thread_id: locked_ids).pluck(:id, :thread_id)
          locked_flag_ids = if all_flags.any?
            StudyHelperFlag.where(id: all_flags.map(&:first)).order(:id).lock("FOR UPDATE SKIP LOCKED").pluck(:id).to_set
          else
            Set.new
          end
          busy_flag_threads = all_flags.each_with_object(Set.new) do |(flag_id, thread_id), busy|
            busy << thread_id unless locked_flag_ids.include?(flag_id)
          end
          deletable_ids = locked_ids.reject { |id| busy_flag_threads.include?(id) }
          next 0 if deletable_ids.empty?

          deletable_set = deletable_ids.to_set
          deletable_flag_ids = all_flags.filter_map { |flag_id, thread_id| flag_id if deletable_set.include?(thread_id) }
          notifications = deletable_flag_ids.any? ? Notification.where(notifiable_type: "StudyHelperFlag", notifiable_id: deletable_flag_ids).delete_all : 0
          notifications + StudyHelperThread.where(id: deletable_ids).delete_all
        end
        break if candidates.size < batch_size
      end
      total
    end

    def delete_expired_flags!(now:, batch_size:)
      total = 0
      loop do
        batch_count = 0
        deleted = StudyHelperFlag.transaction do
          ids = StudyHelperFlag.where(metadata_expires_at: ..now)
            .order(:id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").pluck(:id)
          next 0 if ids.empty?

          batch_count = ids.size
          notifications = Notification.where(notifiable_type: "StudyHelperFlag", notifiable_id: ids).delete_all
          notifications + StudyHelperFlag.where(id: ids).delete_all
        end
        total += deleted
        break if batch_count < batch_size
      end
      total
    end

    def delete_expired_counters!(now:, batch_size:)
      total = 0
      loop do
        deleted = StudyHelperExerciseCounter.transaction do
          ids = StudyHelperExerciseCounter.where(metadata_expires_at: ..now)
            .order(:id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").pluck(:id)
          ids.empty? ? 0 : StudyHelperExerciseCounter.where(id: ids).delete_all
        end
        total += deleted
        break if deleted < batch_size
      end
      total
    end

    def delete_expired_alert_windows!(now:, batch_size:)
      cutoff = now - StudyHelperAlertWindow::RETENTION
      total = 0
      loop do
        deleted = StudyHelperAlertWindow.transaction do
          ids = StudyHelperAlertWindow.where(last_claimed_at: ..cutoff)
            .order(:id).limit(batch_size).lock("FOR UPDATE SKIP LOCKED").pluck(:id)
          ids.empty? ? 0 : StudyHelperAlertWindow.where(id: ids).delete_all
        end
        total += deleted
        break if deleted < batch_size
      end
      total
    end

    # Returns the number of rows deleted or cleared.
    def purge_user_content(school_id:, user_id:, now: Time.current)
      total = 0
      turn_ids = StudyHelperTurn.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      total += StudyHelperTurn.where(id: turn_ids).delete_all if turn_ids.any?

      thread_ids = StudyHelperThread.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      if thread_ids.any?
        total += StudyHelperMessage.where(school_id: school_id, thread_id: thread_ids).count
        total += StudyHelperReviewMark.where(school_id: school_id, thread_id: thread_ids).delete_all
        flag_ids = StudyHelperFlag.where(school_id: school_id, thread_id: thread_ids).order(:id).lock.pluck(:id)
        if flag_ids.any?
          total += Notification.where(notifiable_type: "StudyHelperFlag", notifiable_id: flag_ids).delete_all
          total += flag_ids.size
        end
        total += StudyHelperThread.where(id: thread_ids).delete_all
      end

      counter_ids = StudyHelperExerciseCounter.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      total += StudyHelperExerciseCounter.where(id: counter_ids).delete_all if counter_ids.any?

      total += StudyHelperAlertWindow.where(school_id: school_id, user_id: user_id).delete_all
      readiness_ids = StudyHelperReadiness.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      total += StudyHelperReadiness.where(id: readiness_ids).delete_all if readiness_ids.any?
      total += StudyHelperDisclosureAck.where(school_id: school_id, user_id: user_id).delete_all
      total + clear_staff_refs!(school_id: school_id, user_id: user_id, now: now)
    end

    def clear_staff_refs!(school_id:, user_id:, now:)
      cleared = 0
      cleared += StudyHelperReviewMark.where(school_id: school_id, reviewer_user_id: user_id).update_all(reviewer_user_id: nil, updated_at: now)
      cleared += StudyHelperReadiness.where(school_id: school_id, set_by_user_id: user_id).update_all(set_by_user_id: nil, updated_at: now)
      cleared += StudyHelperTestCohort.where(school_id: school_id, set_by_user_id: user_id).update_all(set_by_user_id: nil, updated_at: now)
      cleared += StudyHelperBlockCheck.where(school_id: school_id, recorded_by_user_id: user_id).update_all(recorded_by_user_id: nil)
      cleared + StudyHelperGateRecord.where(school_id: school_id, recorded_by_user_id: user_id).update_all(recorded_by_user_id: nil, updated_at: now)
    end

    # Called from User#before_destroy (prepend: true), before dependent: :delete_all
    # removes the user's threads and cascades their flags. Deletes notifications
    # whose polymorphic notifiable is one of those flags.
    def cleanup_for_deleted_user!(user_id)
      return 0 unless user_id

      delete_flag_notifications_for_threads!(StudyHelperThread.where(user_id: user_id))
    end

    # Called from Cohort#before_destroy, before DELETE FROM cohorts cascades
    # the cohort's threads and their flags. Deletes notifications whose
    # polymorphic notifiable is one of those flags.
    def cleanup_for_deleted_cohort!(cohort_id, school_id: nil)
      return 0 unless cohort_id

      scope = StudyHelperThread.where(cohort_id: cohort_id)
      scope = scope.where(school_id: school_id) if school_id
      delete_flag_notifications_for_threads!(scope)
    end

    def delete_flag_notifications_for_threads!(thread_scope)
      rows = thread_scope.order(:id).lock.pluck(:id, :school_id)
      return 0 if rows.empty?

      thread_ids = rows.map(&:first)
      school_ids = rows.map(&:last).uniq
      flag_ids = StudyHelperFlag.where(school_id: school_ids, thread_id: thread_ids).order(:id).lock.pluck(:id)
      return 0 if flag_ids.empty?

      Notification.where(notifiable_type: "StudyHelperFlag", notifiable_id: flag_ids).delete_all
    end
  end
end
