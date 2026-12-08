module StudyHelper
  # The one exit path of a turn (design note 5.6). Runs in the ensure around
  # everything after the turn row, so every refusal, failure and exception
  # passes through it. Idempotent: each part does nothing once its work is
  # done.
  # 1. End the turn with its outcome's status if it isn't terminal yet: a
  #    turn still in progress past its deadline is discarded_late when it
  #    kept a reply and interrupted when not, and one ended by an exception
  #    is interrupted.
  # 2. Keep every model reply no learner sees for staff (TurnRecorder), each
  #    flagged, with the student's message once beside them. A committed
  #    turn already wrote them with its reply, and a worrying one with the
  #    fixed text. Turns without a model reply store no messages.
  # 3. Release the turn's daily hold unless its commit used it, so a turn
  #    that showed no reply uses no message. A failed release is logged; the
  #    hold expires shortly after the turn's deadline, and the learner's next
  #    send releases it at once.
  # 4. Release every claim of the turn's envelope still reserved. Outside any
  #    transaction, because it locks the school's ledger row. A failed release
  #    never replaces the turn's answer (a committed reply stays the answer)
  #    or an error from the parts above: it is logged with ids only, and the
  #    ledger's stale sweep releases the claims once they expire. `spend` is
  #    the turn's claim side (SpendClaims in production).
  module TurnFinisher
    module_function

    def finish!(turn, outcome:, subject:, thread_id:, now: Time.current, spend: SpendClaims)
      SpendClaims.refuse_in_production!(spend: spend)
      finish_turn!(turn, outcome, subject, thread_id, now, spend)
    end

    def finish_turn!(turn, outcome, subject, thread_id, now, spend)
      status, error_code = terminal_status(turn, outcome, now)
      if outcome.staff_only? && !outcome.recorded?
        keep_for_staff!(turn, outcome, subject, thread_id, status, error_code, now)
      elsif status == "worrying"
        end_worrying_turn!(turn, error_code, now)
      else
        end_turn!(turn, status, error_code, now)
      end
    ensure
      release_hold(turn)
      release_claims(turn, spend)
    end

    def release_hold(turn)
      token = StudyHelperTurn.where(id: turn.id).pick(:quota_hold_token)
      Ai::Throttles.release_quota!(hold_token: token) if token
    rescue StandardError => e
      Rails.logger.warn("study_helper.release_hold_failed turn_id=#{turn.id} error=#{e.class.name}")
    end

    def release_claims(turn, spend = SpendClaims)
      spend.release_reserved!(turn.envelope_id)
    rescue StandardError => e
      Rails.logger.warn("study_helper.release_claims_failed envelope_id=#{turn.envelope_id} error=#{e.class.name}")
    end

    def terminal_status(turn, outcome, now)
      return [ outcome.status, outcome.error_code ] if outcome.status

      turn.reload
      return [ "discarded_late", nil ] if outcome.staff_only? && turn.in_progress? && now >= turn.deadline_at

      [ "interrupted", "exception" ]
    end

    def keep_for_staff!(turn, outcome, subject, thread_id, status, error_code, now)
      TurnRecorder.record_staff_only!(
        turn: turn, subject: subject, thread_id: thread_id, student_message: outcome.student_message,
        redactions: outcome.redactions, code_card: outcome.code_card, replies: outcome.kept,
        status: status, error_code: error_code, ladder_step: outcome.ladder&.step || Ladder::ASK, now: now
      )
    rescue ActiveRecord::RecordNotFound
      # The block or cohort is gone; there is nowhere to keep the reply.
      end_turn!(turn, status, error_code, now)
    rescue StandardError => e
      # A staff-only copy that can't be saved must never leave the turn in
      # progress, where it would hold the learner's next send until its
      # deadline. The turn still ends and its claims are still released.
      # Logs ids and the error class only, never text.
      Rails.logger.warn("study_helper.keep_for_staff_failed turn_id=#{turn.id} error=#{e.class.name}")
      end_turn!(turn, status, error_code, now)
    end

    # A worrying turn's learner always gets the fixed text, so ending its row
    # is best effort: a failure is logged with ids and the error class, and
    # reported to the ops list with them, unless the unrecorded match already
    # sent that alert (TurnService#worrying_not_recorded). The daily hold and
    # claims are still released (finish!'s ensure); a row left in progress
    # expires at the learner's next send after its deadline.
    def end_worrying_turn!(turn, error_code, now)
      end_turn!(turn, "worrying", error_code, now)
    rescue ActiveRecord::ActiveRecordError => e
      Rails.logger.warn("study_helper.end_worrying_turn_failed turn_id=#{turn.id} error=#{e.class.name}")
      return if error_code == TurnService::NOT_RECORDED

      WorryingAlert.ops_alert!("worrying turn not ended", turn_id: turn.id, school_id: turn.school_id, user_id: turn.user_id,
        turn_update_error: e.class.name)
    end

    def end_turn!(turn, status, error_code, now)
      StudyHelperTurn.where(id: turn.id, status: StudyHelperTurn::ACTIVE_STATUSES)
        .update_all(status: status, error_code: error_code, completed_at: now, updated_at: now)
    end
  end
end
