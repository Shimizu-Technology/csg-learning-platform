module StudyHelper
  # The only code that writes study helper threads and messages. Every write
  # takes its locks in one order: the school (FOR SHARE), then the cohort-copy
  # lock protocol: cohort (FOR SHARE), the block (FOR KEY SHARE, as every
  # learner write does; FOR SHARE for the serve commit, which also holds off
  # block edits), the turn, then the thread. A cohort copy either committed
  # first, and the block is resolved through the cohort's content redirect, or
  # waits for this commit and then moves the new rows with the cohort's other
  # threads.
  #
  # The school row comes first, as it does for turn admission and the
  # envelope reservation. The operator purge and a readiness change hold it
  # FOR NO KEY UPDATE for their whole transaction, so the recorder waits for
  # them before it takes any lock of its own: a purge that committed first
  # deleted the turn, and the recorder saves nothing; a readiness clear that
  # committed first is seen by the serve check.
  module TurnRecorder
    Committed = Data.define(:status, :reason)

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
    def commit!(turn:, subject:, thread_id:, student_message:, redactions:, reply:, check_outcome:, code_card: nil)
      result = nil
      StudyHelperThread.transaction do
        lock_school!(subject)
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
        unless BlockSnapshot.matches?(ContentBlock.uncached { ContentBlock.find_by(id: block.id) }, locked.block_fingerprint, learner: serving)
          result = Committed.new(status: :unavailable, reason: Availability::BLOCK_CHANGED)
          raise ActiveRecord::Rollback
        end

        thread = lock_or_create_thread!(subject, cohort, block, thread_id, learner_visible: true, now: Time.current)
        now = Time.current
        unless locked.live?(now)
          result = Committed.new(status: :late, reason: nil)
          raise ActiveRecord::Rollback
        end

        StudyHelperMessage.create_quietly!([
          message_row(thread, locked, role: "student", kind: "student", visibility: "student", body: student_message, redactions: redactions,
            code_card: code_card, now: now),
          message_row(thread, locked, role: "assistant", kind: "reply", visibility: "student", body: reply, check_outcome: check_outcome, now: now)
        ])
        thread.update!(
          learner_visible: true, message_count: thread.message_count + 2, last_message_at: now,
          metadata_expires_at: now + StudyHelperThread::METADATA_RETENTION
        )
        locked.update!(status: "completed", thread_id: thread.id, error_code: nil, completed_at: now)
        result = Committed.new(status: :completed, reason: nil)
      end
      result
    end

    # A model reply no learner sees (blocked, malformed, suppressed or
    # discarded late), kept for staff with the student's message beside it.
    # A thread made here stays staff-only until a learner-visible message
    # lands in it. Ends the turn in the same transaction.
    #
    # A reply that arrives after a later send already expired the turn
    # (interrupted at admission) is still kept, and the turn, still terminal,
    # becomes discarded_late: past its deadline with a model reply (design
    # note 5.6). Once the turn has messages, a second call does nothing.
    def record_staff_only!(turn:, subject:, thread_id:, student_message:, redactions:, kind:, body:, check_outcome:,
                           status:, error_code:, code_card: nil, now: Time.current)
      StudyHelperThread.transaction do
        lock_school!(subject)
        cohort, block = lock_cohort_and_block!(subject)
        locked = StudyHelperTurn.lock.find(turn.id)
        next if locked.status == "completed" || StudyHelperMessage.exists?(turn_id: locked.id)

        thread = lock_or_create_thread!(subject, cohort, block, thread_id, learner_visible: false, now: now)
        StudyHelperMessage.create_quietly!([
          message_row(thread, locked, role: "student", kind: "student", visibility: "staff_only", body: student_message, redactions: redactions,
            code_card: code_card, now: now),
          message_row(thread, locked, role: "assistant", kind: kind, visibility: "staff_only", body: body, check_outcome: check_outcome, now: now)
        ])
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

    def lock_school!(subject)
      School.lock("FOR SHARE").find(subject.context.school_id)
    end

    def lock_cohort_and_block!(subject, strength: "FOR KEY SHARE")
      cohort = Cohort.lock("FOR SHARE").find(subject.cohort.id)
      block_id = subject.block.id
      unless ContentBlock.where(id: block_id, curriculum_id: cohort.curriculum_id).exists?
        block_id = MovedContent.id_for(subject.user, "ContentBlock", block_id, cohort_id: cohort.id, context: subject.context)
      end
      ContentBlock.lock_for_learner_write!(block_id, strength: strength)
      [ cohort, ContentBlock.uncached { ContentBlock.find(block_id) } ]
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
    def message_row(thread, turn, role:, kind:, visibility:, body:, now:, redactions: [], check_outcome: {}, code_card: nil)
      {
        school_id: thread.school_id, thread_id: thread.id, turn_id: turn.id, role: role, kind: kind, visibility: visibility,
        body: body, code_card: code_card, redactions: redactions, check_outcome: check_outcome, ladder_step: 0,
        content_expires_at: now + StudyHelperMessage::CONTENT_RETENTION, created_at: now,
        **VersionSet.current.transform_keys(&:to_sym)
      }
    end
  end
end
