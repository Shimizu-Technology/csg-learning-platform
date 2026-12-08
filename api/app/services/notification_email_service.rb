require "cgi"

class NotificationEmailService
  class DeliveryError < StandardError; end
  class ConfigurationError < DeliveryError; end
  class DailyUnlockNotAttempted < DeliveryError; end
  class DailyUnlockRejected < DeliveryError; end

  class << self
    # Sends only the lessons this learner can open in this cohort today, by the
    # same rule as the lesson page (LessonReadAccess). Returns nil, and sends
    # nothing, when none are readable; true when sent; false on failure. A
    # recipient blocked by mail suppression, or a school whose sending is
    # paused (SendBudget), returns :suppressed.
    def send_daily_unlock(user:, cohort:, lessons:)
      return false unless configured?

      lessons = readable_lessons(user, cohort, lessons)
      return nil if lessons.empty?

      deliver_daily_unlock(user: user, cohort: cohort, lessons: lessons)
    end

    # Scheduler has already batch-loaded LearnerProgress. Recheck using those
    # same loaded assignments, avoiding a fresh enrollment lookup per recipient.
    # `school_brand` comes from the scheduler's batch load (SchoolBranding.for_users).
    def send_daily_unlock_for_enrollment(enrollment:, lessons:, on: LearningCalendar.today(school_id: enrollment[:school_id]), school_brand: nil, release_dates: nil)
      begin
        modules = enrollment.module_assignments.index_by(&:module_id)
        assignments = enrollment.lesson_assignments.index_by(&:lesson_id)
        release_dates ||= CohortLearningDateLookup.releases_for_cohort(enrollment.cohort)
        lessons = lessons.uniq(&:id).select { |lesson| LessonReadAccess.readable?(enrollment, lesson, modules[lesson.module_id], assignments[lesson.id], on: on, release_dates: release_dates) }
        return nil if lessons.empty?

        user = enrollment.user
        cohort = enrollment.cohort
      rescue StandardError => e
        Rails.logger.error("[DailyUnlock] preflight_failed enrollment_id=#{enrollment.id} error_class=#{e.class.name}")
        raise DailyUnlockNotAttempted, "Could not check daily unlock eligibility"
      end
      deliver_daily_unlock(user: user, cohort: cohort, lessons: lessons, raise_rejection: true, school_brand: school_brand)
    end

    def daily_unlock_subject(brand = SchoolBranding.deployment)
      SchoolBranding.email_subject("New content unlocked - #{brand.name}")
    end

    def daily_unlock_lesson_url(lesson, cohort, school_slug: nil)
      return nil unless frontend_url.present?

      path = RecordDestination.to_web_path(RecordDestination.build(kind: "lesson", id: lesson.id, context: { cohort_id: cohort.id }))
      frontend_path(SchoolBranding.notification_path(path, school_slug))
    end

    def daily_unlock_cta_url(cohort)
      return nil unless frontend_url.present?

      frontend_path("/materials?cohort_id=#{cohort.id}")
    end

    def deliver_daily_unlock(user:, cohort:, lessons:, raise_rejection: false, school_brand: nil)
      attempted = false
      raise ConfigurationError, "Daily unlock email is not configured" unless configured?

      school_brand = SchoolContext.enabled? ? SchoolBranding.for_notification(user, cohort.school_id) : (school_brand || brand(user))
      school_id = delivery_school_id(cohort.school_id)
      return :suppressed if SchoolMailDelivery.suppressed?(school_id, user.email)
      sender = school_brand.email_sender.presence
      raise ConfigurationError, "No safe sender for school_id=#{school_brand.school_id}" unless sender

      lessons = lessons.uniq(&:id)
      slug = SchoolBranding.notification_slug(school_brand)
      lesson_list = lessons.map { |lesson| daily_unlock_lesson_item(lesson, cohort, school_slug: slug) }.join

      payload = {
        from: sender,
        tags: [ { name: "application", value: "csg_learn" } ],
        to: user.email,
        subject: notification_subject(daily_unlock_subject(school_brand), school_brand, user),
        html: school_brand.paint_email(daily_unlock_html(
          user: user, cohort: cohort, lesson_list: lesson_list, count: lessons.size, school_brand: school_brand
        ))
      }
      return :suppressed if over_budget?(school_id)

      attempted = true
      response = send_and_record(school_id, school_brand, payload)

      Rails.logger.info(
        "[DailyUnlock] delivered recipient_user_id=#{user.id} lesson_count=#{lessons.size} " \
        "provider_message_id=#{provider_message_id(response).presence || "unavailable"}"
      )
      true
    rescue StandardError => e
      unless attempted
        reason = " reason=#{e.message}" if e.is_a?(ConfigurationError)
        Rails.logger.error(
          "[DailyUnlock] preflight_failed recipient_user_id=#{user.id} school_id=#{school_brand&.school_id} error_class=#{e.class.name}#{reason}"
        )
        raise DailyUnlockNotAttempted, e.message if raise_rejection
        return false
      end

      # resend 1.1.0 stores HTTP status in @code (no public reader); even its
      # 422/429 classes inherit ServerError, so classify by the actual status.
      code = e.instance_variable_get(:@code) if e.is_a?(Resend::Error)
      if raise_rejection && code.is_a?(Integer) && (400..499).cover?(code) && code != 408
        raise DailyUnlockRejected, "Resend rejected daily unlock (HTTP #{code})"
      end
      Rails.logger.error(
        "[DailyUnlock] delivery_failed recipient_user_id=#{user.id} error_class=#{e.class.name}"
      )
      false
    end

    # A learner reminder (W9.3). True when the provider accepted it, false on
    # any failure, and :suppressed for a blocked recipient. It never raises,
    # because the reminder is already recorded
    # and is attempted at most once.
    def send_learner_nudge(user:, cohort:, title:, body:, path:, essential:)
      return false unless configured?

      school_brand = SchoolBranding.for_notification(user, cohort.school_id)
      school_id = delivery_school_id(cohort.school_id)
      return :suppressed if SchoolMailDelivery.suppressed?(school_id, user.email)
      return false unless (sender = sender_for(school_brand))

      payload = {
        from: sender,
        tags: [ { name: "application", value: "csg_learn" } ],
        to: user.email,
        subject: notification_subject("#{title} - #{school_brand.name}", school_brand, user),
        html: school_brand.paint_email(learner_nudge_html(user: user, cohort: cohort, title: title, body: body, path: path, essential: essential, school_brand: school_brand))
      }
      return :suppressed if over_budget?(school_id)

      send_and_record(school_id, school_brand, payload)
      Rails.logger.info("[LearnerNudgeEmail] delivered recipient_user_id=#{user.id}")
      true
    rescue StandardError => e
      Rails.logger.error("[LearnerNudgeEmail] delivery_failed recipient_user_id=#{user.id} error_class=#{e.class.name}")
      false
    end

    # Redo and grade feedback emails are academic actions addressed to one
    # learner, so a school's send hold and email budget do not apply to them
    # (SendBudget, "exempt mail"). Recipient suppression still does.
    def send_redo_notification(user:, submission:, feedback:)
      return false unless configured?

      school_brand = SchoolBranding.for_notification(user, submission.try(:school_id))
      school_id = delivery_school_id(submission.try(:school_id))
      return false if SchoolMailDelivery.suppressed?(school_id, user.email)
      payload = redo_payload(user: user, submission: submission, feedback: feedback, school_brand: school_brand)
      return false unless payload

      send_and_record(school_id, school_brand, payload)
      Rails.logger.info("[RedoEmail] delivered recipient_user_id=#{user.id} content_block_id=#{submission.content_block_id}")
      true
    rescue StandardError => e
      log_redo_failure(user, submission, e)
      false
    end

    def send_scoped_redo_notification(user:, submission:, school:, idempotency_key:)
      return :not_configured unless configured?

      school_brand = SchoolBranding.for_school(school)
      school_id = delivery_school_id(school.id)
      return :suppressed if SchoolMailDelivery.suppressed?(school_id, user.email)
      payload = redo_payload(user: user, submission: submission, feedback: submission.feedback,
        school_brand: school_brand)
      return :no_sender unless payload

      # The pinned Resend SDK does not forward timeout options to HTTParty.
      response = HTTParty.post(
        URI.join(Resend::Request::BASE_URL, "emails").to_s,
        headers: {
          "Authorization" => "Bearer #{ENV.fetch('RESEND_API_KEY')}",
          "Content-Type" => "application/json",
          "Idempotency-Key" => idempotency_key
        },
        body: with_reply_to(payload, school_brand).to_json, timeout: 5, follow_redirects: false
      )
      code = response.code
      return :invalid_idempotent_request if code == 409 && response.parsed_response.is_a?(Hash) && response.parsed_response["name"] == "invalid_idempotent_request"
      if (400..499).cover?(code) && ![ 408, 409, 429 ].include?(code)
        DeliverySignals.failure!(school_id, :email, detail: "redo_rejected")
        return :rejected
      end
      if (200..299).cover?(code) && (id = provider_message_id(response.parsed_response)).present?
        record_acceptance(school_id, user.email, id)
        return :sent
      end

      DeliverySignals.failure!(school_id, :email, detail: "redo_transient")
      yield parse_retry_after(response.headers["retry-after"]) if block_given?
      :transient
    rescue StandardError => e
      DeliverySignals.failure!(school_id, :email, detail: "redo_transient") if school_id
      log_redo_failure(user, submission, e)
      :transient
    end

    # Leon's email about a worrying hint helper message (design note G5),
    # sent only by StudyHelper::AlertDelivery to the operational alert list
    # (to). It carries the learner's name, the course and a link, never what
    # they wrote. Like the scoped redo email it is one Resend request with a
    # 5-second timeout and an Idempotency-Key, checks recipient suppression
    # and never the school's email budget or send hold, so neither can drop
    # it. Returns :sent, :transient, or a permanent outcome (:rejected,
    # :suppressed, :not_configured, :no_sender, :invalid_idempotent_request).
    def send_study_helper_alert(flag:, copy:, to:, idempotency_key:)
      return :not_configured unless configured? && to.any?

      school_brand = SchoolBranding.for_school(flag.school)
      school_id = delivery_school_id(flag.school_id)
      recipients = to.reject { |address| SchoolMailDelivery.suppressed?(school_id, address) }
      return :suppressed if recipients.empty?
      return :no_sender unless (sender = sender_for(school_brand))

      link = frontend_path(copy.path)
      payload = {
        from: sender,
        tags: [ { name: "application", value: "csg_learn" } ],
        to: recipients,
        subject: SchoolBranding.email_subject("#{copy.title} - #{school_brand.name}"),
        text: study_helper_alert_text(copy, link),
        html: school_brand.paint_email(study_helper_alert_html(copy, link, school_brand))
      }
      response = HTTParty.post(
        URI.join(Resend::Request::BASE_URL, "emails").to_s,
        headers: {
          "Authorization" => "Bearer #{ENV.fetch('RESEND_API_KEY')}",
          "Content-Type" => "application/json",
          "Idempotency-Key" => idempotency_key
        },
        body: payload.to_json, timeout: 5, follow_redirects: false
      )
      code = response.code
      return :invalid_idempotent_request if code == 409 && response.parsed_response.is_a?(Hash) && response.parsed_response["name"] == "invalid_idempotent_request"
      if (400..499).cover?(code) && ![ 408, 409, 429 ].include?(code)
        DeliverySignals.failure!(school_id, :email, detail: "study_helper_alert_rejected")
        return :rejected
      end
      if (200..299).cover?(code) && (id = provider_message_id(response.parsed_response)).present?
        recipients.each { |address| record_acceptance(school_id, address, id) }
        return :sent
      end

      DeliverySignals.failure!(school_id, :email, detail: "study_helper_alert_transient")
      :transient
    rescue StandardError => e
      DeliverySignals.failure!(school_id, :email, detail: "study_helper_alert_transient") if school_id
      Rails.logger.error("[StudyHelperAlertEmail] delivery_failed flag_id=#{flag.id} error_class=#{e.class.name}")
      :transient
    end

    def send_message_mention(user:, message:)
      return false unless configured?
      return false if user.email.blank?

      school_brand = SchoolBranding.for_notification(user, message.school_id)
      school_id = delivery_school_id(message.school_id)
      return false if SchoolMailDelivery.suppressed?(school_id, user.email)
      return false unless (sender = sender_for(school_brand))

      payload = {
        from: sender,
        **message.provider_application_tags,
        to: user.email,
        subject: notification_subject("#{message.author.full_name} mentioned you - #{school_brand.name}", school_brand, user),
        html: school_brand.paint_email(mention_html(user: user, message: message, school_brand: school_brand))
      }
      return false if over_budget?(school_id)

      response = send_and_record(school_id, school_brand, payload,
        options: { idempotency_key: "message-mention/#{message.id}/#{user.id}" })

      Rails.logger.info(
        "[MentionEmail] delivered recipient_user_id=#{user.id} message_id=#{message.id} " \
        "provider_message_id=#{provider_message_id(response).presence || "unavailable"}"
      )
      true
    rescue StandardError => e
      Rails.logger.error(
        "[MentionEmail] delivery_failed recipient_user_id=#{user.id} message_id=#{message.id} " \
        "error_class=#{e.class.name}"
      )
      false
    end

    def send_message_notification(user:, message:, notification:)
      ensure_configured!
      raise ConfigurationError, "recipient email is unavailable" if user.email.blank?

      school_brand = SchoolBranding.for_notification(user, message.school_id)
      school_id = delivery_school_id(message.school_id)
      return false if SchoolMailDelivery.suppressed?(school_id, user.email)
      sender = sender_for(school_brand)
      raise ConfigurationError, "school sender is not configured" unless sender

      payload = {
        from: sender,
        **notification.provider_application_tags,
        to: user.email,
        subject: notification_subject("#{notification.title} - #{school_brand.name}", school_brand, user),
        html: school_brand.paint_email(message_notification_html(user: user, message: message, notification: notification, school_brand: school_brand))
      }
      return false if over_budget?(school_id)

      response = send_and_record(school_id, school_brand, payload,
        options: { idempotency_key: "message-notification/#{notification.id}" })

      provider_message_id = provider_message_id(response)
      raise DeliveryError, "email provider did not return a delivery id" if provider_message_id.blank?

      Rails.logger.info(
        "[MessageEmail] delivered message_id=#{message.id} notification_id=#{notification.id} " \
        "recipient_user_id=#{user.id} provider_message_id=#{provider_message_id}"
      )
      true
    rescue DeliveryError => e
      Rails.logger.error(
        "[MessageEmail] delivery_failed message_id=#{message.id} notification_id=#{notification.id} " \
        "recipient_user_id=#{user.id} error_class=#{e.class} error=#{e.message}"
      )
      raise
    rescue StandardError => e
      Rails.logger.error(
        "[MessageEmail] delivery_failed message_id=#{message.id} notification_id=#{notification.id} " \
        "recipient_user_id=#{user.id} error_class=#{e.class} error=#{e.message}"
      )
      raise DeliveryError, "email provider request failed: #{e.message}"
    end

    def configured?
      if ENV["RESEND_API_KEY"].blank?
        Rails.logger.warn("[NotificationEmail] RESEND_API_KEY not configured; skipping")
        return false
      end
      if from_email.blank?
        Rails.logger.warn("[NotificationEmail] from email not configured; skipping")
        return false
      end
      if frontend_url.blank?
        Rails.logger.warn("[NotificationEmail] public frontend URL not configured; skipping")
        return false
      end
      true
    end

    private

    def delivery_school_id(event_school_id)
      event_school_id || School::CSG_ID
    end

    def with_reply_to(payload, school_brand)
      return payload unless SchoolContext.enabled? && !school_brand.deployment?

      payload.merge(reply_to: school_brand.support_email)
    end

    def send_and_record(school_id, school_brand, payload, **options)
      begin
        response = Resend::Emails.send(with_reply_to(payload, school_brand), **options)
      rescue StandardError
        DeliverySignals.failure!(school_id, :email)
        raise
      end
      record_acceptance(school_id, payload.fetch(:to), provider_message_id(response))
      response
    end

    # For discretionary mail (daily unlocks, reminders, DM and mention
    # emails), checked after suppression and after the sender and payload
    # are ready, so only a send that would really go out uses the school's
    # budget. A school whose sending is paused (or that has just used up its
    # daily email budget) is skipped like a suppressed recipient and not
    # retried. Exempt mail (invites, redo and grade feedback) checks
    # suppression only.
    def over_budget?(school_id)
      !SendBudget.consume(school_id, :email).allowed?
    end

    def record_acceptance(school_id, address, provider_id)
      return if provider_id.blank?

      attempts = 0
      begin
        attempts += 1
        isolate_tracking_write { SchoolMailDelivery.record_acceptance(school_id, address, provider_id) }
      rescue ActiveRecord::ActiveRecordError => error
        # A deployment awaiting CSG bootstrap can still send legacy mail.
        # The named FK lets us recognize that case without another brand query.
        cause = error.cause
        if school_id == School::CSG_ID && cause.is_a?(PG::ForeignKeyViolation) &&
            cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == "fk_school_mail_deliveries_school"
          return
        end

        retry if attempts < 2

        Rails.logger.warn("[NotificationEmail] acceptance_tracking_deferred school_id=#{school_id} " \
          "provider_message_id=#{provider_id} error_class=#{error.class.name}")
        isolate_tracking_write { PendingSchoolMailAcceptance.enqueue!(school_id, address, provider_id) }
      end
    rescue ActiveRecord::ActiveRecordError => error
      Rails.logger.error("[NotificationEmail] acceptance_recovery_enqueue_failed school_id=#{school_id} " \
        "provider_message_id=#{provider_id} error_class=#{error.class.name}")
    end

    def isolate_tracking_write(&block)
      SchoolMailDelivery.with_connection do |connection|
        return yield unless connection.transaction_open?

        connection.transaction(requires_new: true, &block)
      end
    end

    def parse_retry_after(value)
      header = value.to_s.strip
      return if header.empty?
      return header.to_i if header.match?(/\A[0-9]+\z/)

      Time.httpdate(header)
    rescue ArgumentError
      nil
    end

    def redo_payload(user:, submission:, feedback:, school_brand:)
      return unless (sender = sender_for(school_brand))

      block = submission.content_block
      {
        from: sender,
        tags: [ { name: "application", value: "csg_learn" } ],
        to: user.email,
        subject: notification_subject("Redo requested: #{block.display_title} - #{school_brand.name}", school_brand, user),
        html: school_brand.paint_email(redo_html(
          user: user, lesson: block.lesson, exercise_title: block.display_title,
          feedback: feedback, destination: LearningDestination.submission(submission), school_brand: school_brand
        ))
      }
    end

    def study_helper_alert_text(copy, link)
      [
        "A learner sent the hint helper a message that may be worrying. The helper stopped and showed them the crisis text.",
        "",
        "Learner: #{copy.learner_name}",
        "Course: #{copy.course_name}",
        "",
        "Open the conversation: #{link}",
        "",
        "The message isn't included here. Open the conversation to read it."
      ].join("\n")
    end

    def study_helper_alert_html(copy, link, school_brand)
      <<~HTML
        <!doctype html>
        <html>
          <head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"></head>
          <body style="margin: 0; padding: 0; background-color: #f1f5f9; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif;">
            <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f1f5f9;">
              <tr><td align="center" style="padding: 40px 16px;">
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width: 500px; background-color: #ffffff; border: 1px solid #e2e8f0; border-radius: 12px; overflow: hidden;">
                  <tr><td style="height: 4px; background-color: #9c292b; font-size: 0;">&nbsp;</td></tr>
                  <tr><td style="padding: 32px 32px 0; text-align: center;">#{school_email_header(school_brand)}
                    <h1 style="margin: 0; color: #0f172a; font-size: 22px; font-weight: 700;">#{h(copy.title)}</h1>
                  </td></tr>
                  <tr><td style="padding: 20px 32px 0;">
                    <p style="margin: 0 0 12px; font-size: 14px; line-height: 1.7; color: #334155;">A learner sent the hint helper a message that may be worrying. The helper stopped and showed them the crisis text.</p>
                    <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #334155;">Learner: <strong>#{h(copy.learner_name)}</strong><br>Course: #{h(copy.course_name)}</p>
                  </td></tr>
                  <tr><td style="padding: 24px 32px 0;" align="center">
                    <table role="presentation" cellspacing="0" cellpadding="0">
                      <tr><td style="border-radius: 6px; background-color: #9c292b;">
                        <a href="#{h(link)}" target="_blank" style="display: inline-block; padding: 13px 36px; color: #ffffff; text-decoration: none; font-size: 14px; font-weight: 700;">Open the conversation</a>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 24px 32px 32px;">
                    <p style="margin: 0; font-size: 12px; line-height: 1.6; color: #64748b;">The message isn't included here. Open the conversation to read it.</p>
                  </td></tr>
                </table>
              </td></tr>
            </table>
          </body>
        </html>
      HTML
    end

    def log_redo_failure(user, submission, error)
      Rails.logger.error(
        "[RedoEmail] delivery_failed recipient_user_id=#{user.id} " \
        "content_block_id=#{submission.content_block_id} error_class=#{error.class.name}"
      )
    end

    def ensure_configured!
      raise ConfigurationError, "RESEND_API_KEY is not configured" if ENV["RESEND_API_KEY"].blank?
      raise ConfigurationError, "sender email is not configured" if from_email.blank?
      raise ConfigurationError, "public frontend URL is not configured" if frontend_url.blank?
    end

    def readable_lessons(user, cohort, lessons)
      return [] if lessons.empty?

      access = LessonReadAccess.check_many(user, lessons, cohort_id: cohort.id)
      lessons.uniq.select { |lesson| access[lesson.id]&.allowed? }
    end

    def provider_message_id(response)
      return response[:id] || response["id"] if response.respond_to?(:[])
      return response.id if response.respond_to?(:id)

      nil
    end

    # The deployment sender, for configuration checks.
    def from_email
      SchoolBrand.email_sender
    end

    # The From header for this brand; nil (and a log line) means do not send.
    def sender_for(school_brand)
      school_brand.email_sender.presence.tap do |sender|
        Rails.logger.warn("[NotificationEmail] skipped: no safe sender for school_id=#{school_brand.school_id}") unless sender
      end
    end

    # The school brand for mail to this person (SchoolBranding).
    def brand(user)
      SchoolBranding.for(user)
    end

    def notification_subject(title, school_brand, user)
      SchoolBranding.email_subject(SchoolBranding.notification_title(title, school_brand, user))
    end

    def notification_url(path, school_brand)
      frontend_path(SchoolBranding.notification_path(path, SchoolBranding.notification_slug(school_brand)))
    end

    def school_email_header(school_brand)
      return "" if school_brand.deployment? || !SchoolContext.enabled?

      logo = school_brand.logo_url
      logo = frontend_path(logo) if logo&.start_with?("/")
      html = logo.present? ? %(<img src="#{h(logo)}" alt="" width="40" height="40" style="object-fit: contain; margin-bottom: 8px;">) : ""
      %(#{html}<p style="margin: 0 0 8px; color: #842225; font-size: 14px; font-weight: 700;">#{h(school_brand.product_name)}</p>)
    end

    def school_email_support(school_brand)
      return "" if school_brand.deployment? || !SchoolContext.enabled? || school_brand.support_email.blank?

      %(<br><a href="mailto:#{h(school_brand.support_email)}" style="color: #842225;">Contact #{h(school_brand.name)} support</a>)
    end

    def frontend_url
      FrontendUrlResolver.resolve
    end

    def frontend_path(path)
      FrontendUrlResolver.safe_deep_link(path)
    end

    def h(value)
      CGI.escapeHTML(value.to_s)
    end

    # Each lesson opens in this cohort (L-3.7). Absolute, so it works from any mail client.
    def daily_unlock_lesson_item(lesson, cohort, school_slug:)
      %(<li style="margin-bottom: 8px;"><a href="#{h(daily_unlock_lesson_url(lesson, cohort, school_slug: school_slug))}" target="_blank" style="color: #9c292b; font-weight: 600; text-decoration: underline;">#{h(lesson.numbered_title)}</a></li>)
    end

    def daily_unlock_html(user:, cohort:, lesson_list:, count:, school_brand: brand(user))
      name = h(user.first_name.presence || user.email.split("@").first)
      <<~HTML
        <!doctype html>
        <html>
          <head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"></head>
          <body style="margin: 0; padding: 0; background-color: #f1f5f9; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif;">
            <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f1f5f9;">
              <tr><td align="center" style="padding: 40px 16px;">
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width: 500px; background-color: #ffffff; border: 1px solid #e2e8f0; border-radius: 12px; overflow: hidden;">
                  <tr><td style="height: 4px; background-color: #9c292b; font-size: 0;">&nbsp;</td></tr>
                  <tr><td style="padding: 32px 32px 0; text-align: center;">#{school_email_header(school_brand)}
                    <p style="margin: 0 0 8px; color: #842225; font-size: 12px; letter-spacing: 0.18em; text-transform: uppercase; font-weight: 700;">New Content</p>
                    <h1 style="margin: 0; color: #0f172a; font-size: 22px; font-weight: 700;">
                      #{count} new lesson#{count > 1 ? "s" : ""} unlocked!
                    </h1>
                  </td></tr>
                  <tr><td style="padding: 20px 32px 0; text-align: center;">
                    <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #64748b;">
                      Hey #{name}, new content is available in <strong style="color: #0f172a;">#{h(cohort.name)}</strong>:
                    </p>
                  </td></tr>
                  <tr><td style="padding: 16px 32px 0;">
                    <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f8fafc; border: 1px solid #e2e8f0; border-radius: 8px;">
                      <tr><td style="padding: 16px;">
                        <ul style="margin: 0; padding-left: 20px; font-size: 14px; color: #334155; line-height: 1.6;">
                          #{lesson_list}
                        </ul>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 24px 32px 0;" align="center">
                    <table role="presentation" cellspacing="0" cellpadding="0">
                      <tr><td style="border-radius: 6px; background-color: #9c292b;">
                        <a href="#{h(notification_url("/materials?cohort_id=#{cohort.id}", school_brand))}" target="_blank" style="display: inline-block; padding: 13px 36px; color: #ffffff; text-decoration: none; font-size: 14px; font-weight: 700;">
                          Open Learn
                        </a>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 28px 32px 32px;">
                    <table role="presentation" width="100%" cellspacing="0" cellpadding="0">
                      <tr><td style="height: 1px; background-color: #e2e8f0; font-size: 0;">&nbsp;</td></tr>
                    </table>
                    <p style="margin: 16px 0 0; font-size: 11px; color: #94a3b8; text-align: center;">
                      #{school_brand.footer_names.map { |part| h(part) }.join(" &middot; ")} &mdash; #{h(cohort.name)}#{school_email_support(school_brand)}
                    </p>
                  </td></tr>
                </table>
              </td></tr>
            </table>
          </body>
        </html>
      HTML
    end

    def learner_nudge_html(user:, cohort:, title:, body:, path:, essential:, school_brand: brand(user))
      name = h(user.first_name.presence || user.email.split("@").first)
      footer = if essential
        "This message about your course access is sent even when reminders are turned off."
      else
        "You can turn reminders off in your #{h(school_brand.product_name)} profile."
      end
      <<~HTML
        <!doctype html>
        <html>
          <head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"></head>
          <body style="margin: 0; padding: 0; background-color: #f1f5f9; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif;">
            <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f1f5f9;">
              <tr><td align="center" style="padding: 40px 16px;">
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width: 500px; background-color: #ffffff; border: 1px solid #e2e8f0; border-radius: 12px; overflow: hidden;">
                  <tr><td style="height: 4px; background-color: #9c292b; font-size: 0;">&nbsp;</td></tr>
                  <tr><td style="padding: 32px 32px 0;">#{school_email_header(school_brand)}
                    <p style="margin: 0 0 8px; color: #842225; font-size: 12px; letter-spacing: 0.18em; text-transform: uppercase; font-weight: 700;">#{h(cohort.name)}</p>
                    <h1 style="margin: 0; color: #0f172a; font-size: 22px; font-weight: 700;">#{h(title)}</h1>
                  </td></tr>
                  <tr><td style="padding: 16px 32px 0;">
                    <p style="margin: 0 0 8px; font-size: 14px; line-height: 1.7; color: #334155;">Hi #{name},</p>
                    <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #334155;">#{h(body)}</p>
                  </td></tr>
                  <tr><td style="padding: 24px 32px 0;">
                    <table role="presentation" cellspacing="0" cellpadding="0">
                      <tr><td style="border-radius: 6px; background-color: #9c292b;">
                        <a href="#{h(notification_url(path, school_brand))}" target="_blank" style="display: inline-block; padding: 13px 36px; color: #ffffff; text-decoration: none; font-size: 14px; font-weight: 700;">#{path == LearnerWorkExport::PROFILE_PATH ? "Download my work" : "Open Learn"}</a>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 28px 32px 32px;">
                    <table role="presentation" width="100%" cellspacing="0" cellpadding="0">
                      <tr><td style="height: 1px; background-color: #e2e8f0; font-size: 0;">&nbsp;</td></tr>
                    </table>
                    <p style="margin: 16px 0 0; font-size: 11px; color: #94a3b8;">#{footer}#{school_email_support(school_brand)}</p>
                  </td></tr>
                </table>
              </td></tr>
            </table>
          </body>
        </html>
      HTML
    end

    def redo_html(user:, lesson:, exercise_title:, feedback:, destination:, school_brand: brand(user))
      name = h(user.first_name.presence || user.email.split("@").first)
      <<~HTML
        <!doctype html>
        <html>
          <head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"></head>
          <body style="margin: 0; padding: 0; background-color: #f1f5f9; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif;">
            <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f1f5f9;">
              <tr><td align="center" style="padding: 40px 16px;">
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width: 500px; background-color: #ffffff; border: 1px solid #e2e8f0; border-radius: 12px; overflow: hidden;">
                  <tr><td style="height: 4px; background-color: #9c292b; font-size: 0;">&nbsp;</td></tr>
                  <tr><td style="padding: 32px 32px 0; text-align: center;">#{school_email_header(school_brand)}
                    <p style="margin: 0 0 8px; color: #92400e; font-size: 12px; letter-spacing: 0.18em; text-transform: uppercase; font-weight: 700;">Redo Requested</p>
                    <h1 style="margin: 0; color: #0f172a; font-size: 22px; font-weight: 700;">
                      #{h(exercise_title)}
                    </h1>
                  </td></tr>
                  <tr><td style="padding: 20px 32px 0; text-align: center;">
                    <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #64748b;">
                      Hey #{name}, your instructor has requested a redo for this exercise.
                    </p>
                  </td></tr>
                  #{feedback.present? ? redo_feedback_section(feedback) : ""}
                  <tr><td style="padding: 24px 32px 0;" align="center">
                    <table role="presentation" cellspacing="0" cellpadding="0">
                      <tr><td style="border-radius: 6px; background-color: #9c292b;">
                        <a href="#{h(notification_url(destination, school_brand))}" target="_blank" style="display: inline-block; padding: 13px 36px; color: #ffffff; text-decoration: none; font-size: 14px; font-weight: 700;">
                          View Exercise
                        </a>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 28px 32px 32px;">
                    <table role="presentation" width="100%" cellspacing="0" cellpadding="0">
                      <tr><td style="height: 1px; background-color: #e2e8f0; font-size: 0;">&nbsp;</td></tr>
                    </table>
                    <p style="margin: 16px 0 0; font-size: 12px; color: #5f6b7f; text-align: center;">#{school_brand.footer_names.map { |part| h(part) }.join(" &middot; ")}#{school_email_support(school_brand)}</p>
                  </td></tr>
                </table>
              </td></tr>
            </table>
          </body>
        </html>
      HTML
    end

    def redo_feedback_section(feedback)
      <<~HTML
        <tr><td style="padding: 16px 32px 0;">
          <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #fffbeb; border: 1px solid #fde68a; border-radius: 8px;">
            <tr><td style="padding: 16px;">
              <p style="margin: 0 0 4px; color: #92400e; font-size: 10px; letter-spacing: 0.18em; text-transform: uppercase; font-weight: 700;">Instructor Feedback</p>
              <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #451a03;">#{h(feedback)}</p>
            </td></tr>
          </table>
        </td></tr>
      HTML
    end

    def mention_html(user:, message:, school_brand: brand(user))
      name = h(user.first_name.presence || user.email.split("@").first)
      sender = h(message.author.full_name)
      context = h(message_context_label(message))
      preview = h(mention_preview(message))
      path = h(notification_url(message_path(message), school_brand))

      <<~HTML
        <!doctype html>
        <html>
          <head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"></head>
          <body style="margin: 0; padding: 0; background-color: #f1f5f9; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif;">
            <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f1f5f9;">
              <tr><td align="center" style="padding: 40px 16px;">
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width: 500px; background-color: #ffffff; border: 1px solid #e2e8f0; border-radius: 12px; overflow: hidden;">
                  <tr><td style="height: 4px; background-color: #9c292b; font-size: 0;">&nbsp;</td></tr>
                  <tr><td style="padding: 32px 32px 0; text-align: center;">#{school_email_header(school_brand)}
                    <p style="margin: 0 0 8px; color: #842225; font-size: 12px; letter-spacing: 0.18em; text-transform: uppercase; font-weight: 700;">New Mention</p>
                    <h1 style="margin: 0; color: #0f172a; font-size: 22px; font-weight: 700;">#{sender} mentioned you</h1>
                  </td></tr>
                  <tr><td style="padding: 20px 32px 0; text-align: center;">
                    <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #64748b;">
                      Hey #{name}, you were mentioned in <strong style="color: #0f172a;">#{context}</strong>.
                    </p>
                  </td></tr>
                  <tr><td style="padding: 16px 32px 0;">
                    <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f8fafc; border: 1px solid #e2e8f0; border-radius: 8px;">
                      <tr><td style="padding: 16px;">
                        <p style="margin: 0 0 4px; color: #842225; font-size: 12px; letter-spacing: 0.18em; text-transform: uppercase; font-weight: 700;">Message Preview</p>
                        <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #334155;">#{preview}</p>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 24px 32px 0;" align="center">
                    <table role="presentation" cellspacing="0" cellpadding="0">
                      <tr><td style="border-radius: 6px; background-color: #9c292b;">
                        <a href="#{path}" target="_blank" style="display: inline-block; padding: 13px 36px; color: #ffffff; text-decoration: none; font-size: 14px; font-weight: 700;">
                          Open Conversation
                        </a>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 28px 32px 32px;">
                    <table role="presentation" width="100%" cellspacing="0" cellpadding="0">
                      <tr><td style="height: 1px; background-color: #e2e8f0; font-size: 0;">&nbsp;</td></tr>
                    </table>
                    <p style="margin: 16px 0 0; font-size: 12px; color: #5f6b7f; text-align: center;">#{school_brand.footer_names.map { |part| h(part) }.join(" &middot; ")}#{school_email_support(school_brand)}</p>
                  </td></tr>
                </table>
              </td></tr>
            </table>
          </body>
        </html>
      HTML
    end

    def message_path(message)
      RecordDestination.to_web_path(RecordDestination.build(
        kind: message.direct_message? ? "dm" : "channel",
        id: message.direct_message? ? message.direct_conversation_id : message.channel_id,
        anchor: { message_id: message.id }
      ))
    end

    def message_notification_html(user:, message:, notification:, school_brand: brand(user))
      name = h(user.first_name.presence || user.email.split("@").first)
      sender = h(message.author.full_name)
      context = h(message_context_label(message))
      title = h(notification.title)
      preview = h(strip_markdown(notification.body.presence || mention_preview(message)))
      path = h(notification_url(message_path(message), school_brand))

      <<~HTML
        <!doctype html>
        <html>
          <head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1.0"></head>
          <body style="margin: 0; padding: 0; background-color: #f1f5f9; font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif;">
            <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f1f5f9;">
              <tr><td align="center" style="padding: 40px 16px;">
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width: 500px; background-color: #ffffff; border: 1px solid #e2e8f0; border-radius: 12px; overflow: hidden;">
                  <tr><td style="height: 4px; background-color: #9c292b; font-size: 0;">&nbsp;</td></tr>
                  <tr><td style="padding: 32px 32px 0; text-align: center;">#{school_email_header(school_brand)}
                    <p style="margin: 0 0 8px; color: #842225; font-size: 12px; letter-spacing: 0.18em; text-transform: uppercase; font-weight: 700;">New Message</p>
                    <h1 style="margin: 0; color: #0f172a; font-size: 22px; font-weight: 700;">#{title}</h1>
                  </td></tr>
                  <tr><td style="padding: 20px 32px 0; text-align: center;">
                    <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #64748b;">
                      Hey #{name}, #{sender} sent a message in <strong style="color: #0f172a;">#{context}</strong>.
                    </p>
                  </td></tr>
                  <tr><td style="padding: 16px 32px 0;">
                    <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #f8fafc; border: 1px solid #e2e8f0; border-radius: 8px;">
                      <tr><td style="padding: 16px;">
                        <p style="margin: 0 0 4px; color: #842225; font-size: 12px; letter-spacing: 0.18em; text-transform: uppercase; font-weight: 700;">Message Preview</p>
                        <p style="margin: 0; font-size: 14px; line-height: 1.7; color: #334155;">#{preview}</p>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 24px 32px 0;" align="center">
                    <table role="presentation" cellspacing="0" cellpadding="0">
                      <tr><td style="border-radius: 6px; background-color: #9c292b;">
                        <a href="#{path}" target="_blank" style="display: inline-block; padding: 13px 36px; color: #ffffff; text-decoration: none; font-size: 14px; font-weight: 700;">
                          Open Conversation
                        </a>
                      </td></tr>
                    </table>
                  </td></tr>
                  <tr><td style="padding: 28px 32px 32px;">
                    <table role="presentation" width="100%" cellspacing="0" cellpadding="0">
                      <tr><td style="height: 1px; background-color: #e2e8f0; font-size: 0;">&nbsp;</td></tr>
                    </table>
                    <p style="margin: 16px 0 0; font-size: 11px; color: #94a3b8; text-align: center;">
                      You are receiving this because message notifications are enabled in #{h(school_brand.product_name)}.#{school_email_support(school_brand)}
                    </p>
                  </td></tr>
                </table>
              </td></tr>
            </table>
          </body>
        </html>
      HTML
    end

    def message_context_label(message)
      return "your direct messages" if message.direct_message?

      "##{message.channel&.name || 'channel'}"
    end

    def attachment_preview(message)
      count = message.message_attachments.size
      return "Sent an attachment" if count == 1
      return "Sent #{count} attachments" if count > 1

      "Sent a message"
    end

    def mention_preview(message)
      strip_markdown(message.body).presence&.truncate(280) || attachment_preview(message)
    end

    def strip_markdown(value)
      MarkdownExcerpt.call(value, max_length: Float::INFINITY)
    end
  end
end
