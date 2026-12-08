module StudyHelper
  # The only code that sends a worrying-message alert (design note G5). The
  # request runs it right after WorryingAlert records a match, and the
  # scheduled tick (drain!) runs it for every due flag, so an alert a crash,
  # an outage or a failed provider left undelivered goes out later. Each run:
  #
  # 1. Claim, under the flag's row lock: only a pending flag that is due. The
  #    attempt is counted and the next attempt moved LEASE out, so the
  #    request and the tick never send one flag at once. On the tick, a flag
  #    past the email replay window fails (idempotency_window_expired).
  #    Leon's in-app notice is made here if it is missing (no owner was
  #    configured when the match was recorded).
  # 2. Push, outside any transaction, unless both providers were already
  #    attempted for Leon's notification: PushNotificationJob claims the
  #    notification id on the flag per provider, so each provider pushes at
  #    most once; one that never started is released and retried. The
  #    school's push budget and spam hold don't apply to Leon.
  # 3. Email to the platform's operational alert list (OpsAlerts), unless it
  #    was accepted already or refused for good: one Resend request with an
  #    idempotency key per flag, so a retry after a crash sends it once. The
  #    school's email budget and send hold don't apply.
  # 4. Settle, under the row lock: delivered once both providers were
  #    attempted for Leon's notice and the email was accepted (the
  #    worrying_alert_sent audit event, once per flag). With no platform owner
  #    there is no one to push to, so it is never delivered (no_owner). Only
  #    the tick marks a flag failed: past the replay window, or when the
  #    email was refused for good and push is done. Anything else stays
  #    pending and due, for the next tick.
  #
  # Nothing here reads or sends what the learner wrote. Errors are stored and
  # logged as codes and classes.
  module AlertDelivery
    LEASE = 2.minutes
    EMAIL_REPLAY_WINDOW = SubmissionGradeNotificationIntent::EMAIL_REPLAY_WINDOW
    PERMANENT_EMAIL = %w[rejected suppressed not_configured no_sender invalid_idempotent_request].freeze
    BATCH_LIMIT = 50
    # Reported in place of a flag id when the missing notices couldn't be
    # looked up at all.
    NOTICES_UNCHECKED = "notices_unchecked".freeze
    BUDGET_SECONDS = 120

    # Raised by the tick when a flag it ran is still pending or failed, so the
    # task ends in error and the ops list is alerted. Flag ids only.
    class AlertDeliveryIncomplete < StandardError
      def initialize(flag_ids)
        super("study helper alerts not delivered: flag_ids=#{flag_ids.join(',')}")
      end
    end

    module_function

    # Returns the flag's alert_state after the run, or nil when this run
    # didn't claim it: not due, settled, gone, or leased by another run (the
    # request still sending it), which the tick skips rather than counts.
    def run(flag_id, tick: false, now: Time.current)
      flag = claim!(flag_id, tick: tick, now: now)
      return nil unless flag
      # The tick ended it at the claim: past the email replay window.
      return flag.alert_state unless flag.alert_state == "pending"

      notification = owner_notification(flag) || WorryingAlert.notify_missing!(flag.id, school_id: flag.school_id)
      push!(flag, notification) if notification && !flag.push_attempted?(notification.id)
      email = email!(flag) unless flag.alert_email_sent_at || PERMANENT_EMAIL.include?(flag.alert_last_error)
      settle!(flag.id, email: email, tick: tick, now: now)
    end

    # The tick's step: first any missing in-app notices (reconcile_notices!),
    # then due flags, oldest first, within a batch and a time budget. A notice
    # that couldn't be made never stops the due alerts; it is reported with
    # them. Raises AlertDeliveryIncomplete after the batch when any flag it
    # ran is still pending or failed.
    def drain!(now:, metrics:, monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      started = monotonic.call
      incomplete = []
      metrics[:notices_made] = reconcile_notices!(failed: incomplete)
      StudyHelperFlag.alert_due(now).order(:alert_next_attempt_at, :id).limit(BATCH_LIMIT).pluck(:id).each do |flag_id|
        break if monotonic.call >= started + BUDGET_SECONDS

        state = begin
          run(flag_id, tick: true, now: now)
        rescue StandardError => e
          Rails.logger.warn("study_helper.alert_delivery_failed flag_id=#{flag_id} error=#{e.class.name}")
          "pending"
        end
        # Another run holds it (the request still sending it): its own.
        next unless state

        metrics[:claimed] += 1
        if state == "delivered" then metrics[:sent] += 1
        elsif %w[pending failed].include?(state)
          metrics[:failed] += 1
          incomplete << flag_id
        end
      end
      raise AlertDeliveryIncomplete, incomplete if incomplete.any?
    end

    def claim!(flag_id, tick:, now:)
      StudyHelperFlag.transaction do
        flag = StudyHelperFlag.lock.find_by(id: flag_id)
        claim_time = [ now, Time.current ].max
        next nil unless flag&.alert_state == "pending" && flag.alert_next_attempt_at && flag.alert_next_attempt_at <= claim_time

        if flag.alert_first_attempted_at && claim_time >= flag.alert_first_attempted_at + EMAIL_REPLAY_WINDOW
          next nil unless tick

          flag.update_columns(alert_state: "failed", alert_last_error: "idempotency_window_expired", alert_next_attempt_at: nil,
            alert_settled_at: claim_time)
          next flag
        end
        flag.update_columns(alert_attempts: flag.alert_attempts + 1, alert_first_attempted_at: flag.alert_first_attempted_at || claim_time,
          alert_next_attempt_at: claim_time + LEASE)
        flag
      end
    end

    # Leon's notice for the flag.
    def owner_notification(flag)
      owner = PlatformOwner.user
      owner && Notification.find_by(notifiable: flag, notification_type: :study_helper_alert, user_id: owner.id, school_id: nil)
    end

    # Every worrying flag without a notice, oldest first, gets Leon's
    # (WorryingAlert.notify_missing!), whatever its push and email state and
    # however old: matches recorded while no owner was configured, repeats in
    # the app only included. Push and email stay with the flag's alert state.
    # Each flag on its own: one that fails is logged with ids only and its id
    # added to failed. When the lookup itself fails, NOTICES_UNCHECKED is
    # added, so the tick still reports it once the due alerts have gone out.
    # Returns the number made.
    def reconcile_notices!(limit: BATCH_LIMIT, failed: [])
      return 0 unless PlatformOwner.user

      noticed = Notification.where(notifiable_type: "StudyHelperFlag", notification_type: :study_helper_alert).select(:notifiable_id)
      StudyHelperFlag.where(kind: "worrying").where.not(id: noticed).order(:id).limit(limit).pluck(:id, :school_id).count do |flag_id, school_id|
        WorryingAlert.notify_missing!(flag_id, school_id: school_id)
      rescue StandardError => e
        Rails.logger.warn("study_helper.alert_notice_failed flag_id=#{flag_id} error=#{e.class.name}")
        failed << flag_id
        false
      end
    rescue StandardError => e
      # The lookup itself: the due alerts still go out first.
      Rails.logger.warn("study_helper.alert_notices_failed error=#{e.class.name}")
      failed << NOTICES_UNCHECKED
      0
    end

    def push!(flag, notification)
      PushNotificationJob.perform_now("StudyHelperFlag", flag.id, [ notification.id ])
    end

    # The email's outcome as a string, from NotificationEmailService.
    def email!(flag)
      copy = WorryingAlert.copy(flag)
      return "no_target" unless copy

      NotificationEmailService.send_study_helper_alert(
        flag: flag, copy: copy, to: OpsAlerts.recipients, idempotency_key: "study-helper-alert/#{flag.school_id}/#{flag.id}"
      ).to_s
    end

    # now: the run's clock, the same one its claim used.
    def settle!(flag_id, email:, tick:, now:)
      StudyHelperFlag.transaction do
        flag = StudyHelperFlag.lock.find_by(id: flag_id)
        next nil unless flag
        next flag.alert_state unless flag.alert_state == "pending"

        now = [ now, Time.current ].max
        email_sent_at = flag.alert_email_sent_at || (now if email == "sent")
        notification = owner_notification(flag)
        push_done = notification.present? && flag.push_attempted?(notification.id)
        # A permanent email refusal is kept, so later runs skip the email.
        error = flag.alert_last_error
        unless PERMANENT_EMAIL.include?(error)
          error = email if email && email != "sent"
          error = (notification ? "push_not_started" : "no_owner") unless push_done || PERMANENT_EMAIL.include?(error)
        end
        changes = { alert_email_sent_at: email_sent_at, alert_last_error: error }

        if push_done && email_sent_at
          changes.merge!(alert_state: "delivered", alert_last_error: nil, alert_settled_at: now, alert_next_attempt_at: nil)
          audit_sent!(flag, now)
        elsif tick && (now >= flag.alert_first_attempted_at + EMAIL_REPLAY_WINDOW || (PERMANENT_EMAIL.include?(error) && push_done))
          changes.merge!(alert_state: "failed", alert_settled_at: now, alert_next_attempt_at: nil)
        else
          changes[:alert_next_attempt_at] = now
        end
        flag.update_columns(changes)
        flag.alert_state
      end
    end

    # worrying_alert_sent, written once per flag, with ids and the source.
    def audit_sent!(flag, now)
      return if AiAuditEvent.where(school_id: flag.school_id, event_type: "worrying_alert_sent")
        .where("payload_meta ->> 'alert_id' = ?", flag.id.to_s).exists?

      thread = flag.thread
      source = flag.message&.kind == "discarded_worrying" ? "model_flag" : "phrase_list"
      AiAuditEvent.create!(
        school_id: flag.school_id, feature_key: TurnEnvelope::FEATURE_KEY, event_type: "worrying_alert_sent",
        actor_user_id: nil, subject_user_id: thread.user_id, cohort_id: thread.cohort_id,
        payload_meta: { "conversation_id" => thread.id, "alert_id" => flag.id, "category" => source },
        expires_at: now + AiAuditEvent::DEFAULT_RETENTION, created_at: now
      )
    end
  end
end
