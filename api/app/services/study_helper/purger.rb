module StudyHelper
  # The helper's user-content purger for Ai::OperatorPurger: one learner's
  # study helper records at one school (design note section 12). It deletes
  # the turns, then the threads, whose deletion cascades to their messages (the
  # student's text and every reply, staff-only ones too) and flags, after
  # deleting the threads' weekly review marks and the notifications whose
  # notifiable is one of those flags (Leon's worrying-message alerts, which
  # have no foreign key to cascade), then the learner's exercise counters,
  # alert windows and disclosure acknowledgements, and clears the user as the
  # reviewer of any other review mark at the school. Deleting a thread also
  # nulls the thread of any help request link Ask Leon made to it (the foreign
  # key's ON DELETE SET NULL): the request is the Support queue's and stays,
  # and staff see "Conversation expired" there. Nothing is written back, so
  # no message text or note reaches a log. The order matches
  # TurnRecorder's (turn, thread, then counter), so a send in flight or a
  # staff ladder reset can't deadlock with it. Ai::OperatorPurger already holds the
  # school row FOR NO KEY UPDATE, which turn admission (FOR SHARE) waits on, so
  # no new turn appears after the purge selects the learner's turns. Other schools' rows, and other
  # learners' at this school, are never touched.
  #
  # Its retention purgers for Ai::RetentionPurger (hourly): the content purge
  # nulls each weekly review note at its content_expires_at (90 days), and the
  # metadata purge deletes each review mark at its metadata_expires_at (12
  # months). Each step runs in batches of its own short transactions, and a
  # step that fails is reported without stopping the steps after it; the
  # first failure is raised once every step has run, so the task reports it.
  module Purger
    FEATURE_KEY = TurnEnvelope::FEATURE_KEY
    DEFAULT_BATCH_SIZE = 200

    module_function

    def register!
      Ai::OperatorPurger.register_user_content_purger(FEATURE_KEY, method(:purge_user_content))
      Ai::RetentionPurger.register_content_purger(FEATURE_KEY, method(:purge_expired_content))
      Ai::RetentionPurger.register_metadata_purger(FEATURE_KEY, method(:purge_expired_metadata))
    end

    # Registered on Ai::RetentionPurger: content past its expiry. Returns the
    # number of rows changed.
    def purge_expired_content(now: Time.current, batch_size: DEFAULT_BATCH_SIZE)
      run_steps("content", review_notes: -> { null_expired_review_notes!(now: now, batch_size: batch_size) })
    end

    # Registered on Ai::RetentionPurger: metadata past its expiry. Returns the
    # number of rows deleted.
    def purge_expired_metadata(now: Time.current, batch_size: DEFAULT_BATCH_SIZE)
      run_steps("metadata", review_marks: -> { delete_expired_review_marks!(now: now, batch_size: batch_size) })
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

    # Returns the number of rows deleted.
    def purge_user_content(school_id:, user_id:)
      total = 0
      turn_ids = StudyHelperTurn.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      total += StudyHelperTurn.where(id: turn_ids).delete_all if turn_ids.any?

      thread_ids = StudyHelperThread.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      if thread_ids.any?
        total += StudyHelperMessage.where(school_id: school_id, thread_id: thread_ids).count
        total += StudyHelperReviewMark.where(school_id: school_id, thread_id: thread_ids).delete_all
        flags = StudyHelperFlag.where(school_id: school_id, thread_id: thread_ids)
        total += Notification.where(notifiable_type: "StudyHelperFlag", notifiable_id: flags.select(:id)).delete_all
        total += flags.count
        total += StudyHelperThread.where(id: thread_ids).delete_all
      end

      counter_ids = StudyHelperExerciseCounter.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      total += StudyHelperExerciseCounter.where(id: counter_ids).delete_all if counter_ids.any?

      total += StudyHelperAlertWindow.where(school_id: school_id, user_id: user_id).delete_all
      total += StudyHelperReviewMark.where(school_id: school_id, reviewer_user_id: user_id).update_all(reviewer_user_id: nil)
      total + StudyHelperDisclosureAck.where(school_id: school_id, user_id: user_id).delete_all
    end
  end
end
