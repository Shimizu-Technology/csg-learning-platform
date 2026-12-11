module StudyHelper
  # The helper's user-content purger for Ai::OperatorPurger: one learner's
  # study helper records at one school (design note section 12). It deletes
  # the turns, then the threads, whose deletion cascades to their messages (the
  # student's text and every reply, staff-only ones too) and flags, after
  # deleting the notifications whose notifiable is one of those flags (Leon's
  # worrying-message alerts, which have no foreign key to cascade), then the
  # learner's exercise counters, alert windows and disclosure
  # acknowledgements. Deleting a thread also nulls the thread of any help
  # request link Ask Leon made to it (the foreign key's ON DELETE SET NULL):
  # the request is the Support queue's and stays, and staff see
  # "Conversation expired" there. Nothing is
  # written back, so no message text reaches a log. The order matches
  # TurnRecorder's (turn, thread, then counter), so a send in flight or a
  # staff ladder reset can't deadlock with it. Ai::OperatorPurger already holds the
  # school row FOR NO KEY UPDATE, which turn admission (FOR SHARE) waits on, so
  # no new turn appears after the purge selects the learner's turns. Other schools' rows, and other
  # learners' at this school, are never touched.
  module Purger
    FEATURE_KEY = TurnEnvelope::FEATURE_KEY

    module_function

    def register!
      Ai::OperatorPurger.register_user_content_purger(FEATURE_KEY, method(:purge_user_content))
    end

    # Returns the number of rows deleted.
    def purge_user_content(school_id:, user_id:)
      total = 0
      turn_ids = StudyHelperTurn.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      total += StudyHelperTurn.where(id: turn_ids).delete_all if turn_ids.any?

      thread_ids = StudyHelperThread.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      if thread_ids.any?
        total += StudyHelperMessage.where(school_id: school_id, thread_id: thread_ids).count
        flags = StudyHelperFlag.where(school_id: school_id, thread_id: thread_ids)
        total += Notification.where(notifiable_type: "StudyHelperFlag", notifiable_id: flags.select(:id)).delete_all
        total += flags.count
        total += StudyHelperThread.where(id: thread_ids).delete_all
      end

      counter_ids = StudyHelperExerciseCounter.where(school_id: school_id, user_id: user_id).order(:id).lock.pluck(:id)
      total += StudyHelperExerciseCounter.where(id: counter_ids).delete_all if counter_ids.any?

      total += StudyHelperAlertWindow.where(school_id: school_id, user_id: user_id).delete_all
      total + StudyHelperDisclosureAck.where(school_id: school_id, user_id: user_id).delete_all
    end
  end
end
