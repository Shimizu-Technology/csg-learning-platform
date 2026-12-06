# Raises a SchoolDeliveryAlert at most once per school, kind and dedupe key,
# then notifies after any open transaction commits (DeliveryAlertJob).
#
# Failure alerts use the fixed 6-hour UTC bucket (00, 06, 12, 18) as the key;
# a send hold uses its own id, so every new hold alerts. The insert is
# ON CONFLICT DO NOTHING against a unique index, so concurrent crossings in
# separate processes raise one alert.
module DeliveryAlerts
  SETTINGS_PATH = "/admin/settings?tab=sending".freeze
  COHORT_EMAIL_CAPACITY_BACKLOG_KIND = "cohort_email_capacity_backlog".freeze

  def self.raise!(school_id:, kind:, count:, threshold:, window_start:, dedupe_key: nil, now: Time.current)
    dedupe_key ||= "cooldown:#{cooldown_start(now).to_i}"
    DeliveryCounter.isolated do
      school_id = nil if school_id && !School.exists?(id: school_id)
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, school_id, kind, count, threshold, window_start, dedupe_key, now ])
        INSERT INTO school_delivery_alerts (school_id, kind, count, threshold, window_start, dedupe_key, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT DO NOTHING
        RETURNING id
      SQL
      id = SchoolDeliveryAlert.with_connection { |connection| connection.exec_query(sql, "SchoolDeliveryAlert Insert").rows.first&.first }
      unless id
        Rails.logger.info("[DeliveryAlert] deduplicated school_id=#{school_id || 'platform'} kind=#{kind} key=#{dedupe_key} count=#{count}")
        next nil
      end

      Rails.logger.warn("[DeliveryAlert] raised id=#{id} school_id=#{school_id || 'platform'} kind=#{kind} count=#{count} threshold=#{threshold}")
      DeliveryAlertJob.perform_later(id)
      SchoolDeliveryAlert.find(id)
    end
  end

  def self.cooldown_start(now)
    DeliveryCounter.window_start(now, SchoolDeliveryAlert::COOLDOWN)
  end

  # In-app alerts go to a school's admins only while the school is active
  # (ACTIVE_SCHOOL_SLUGS). With the flag off, CSG admins see no new
  # notifications; the ops list and the logs still carry the alert.
  def self.notify_admins?(school)
    school.present? && SchoolContext.active_slugs.include?(school.slug)
  end

  def self.title(alert, released: false)
    return released ? "Sending was paused" : "Sending paused" if alert.hold?
    return "Cohort email backlog at risk of expiry" if alert.kind == COHORT_EMAIL_CAPACITY_BACKLOG_KIND

    "Delivery problems: #{channel_label(alert.channel)}"
  end

  # `hold` is this alert's own hold while it is still active. Once it has
  # been released (by an admin or an operator), the body says so in the past
  # tense, and a newer pause (`current_hold`) is reported separately.
  def self.body(alert, hold: nil, current_hold: nil, school: alert.school)
    if alert.hold?
      return hold.staff_message if hold

      label = SchoolSendHold::REASON_LABELS[alert.channel]
      text = "Sending for #{school&.name || 'this school'} was paused#{" (#{label})" if label} and has since been resumed."
      text += " Sending is paused again because #{current_hold.reason_label}." if current_hold
      return text
    end

    if alert.kind == COHORT_EMAIL_CAPACITY_BACKLOG_KIND
      noun = alert.count == 1 ? "pending cohort email is" : "pending cohort emails are"
      return "#{alert.count} #{noun} at risk of expiring before the next scheduled send because the hourly dispatch budget was exhausted. " \
        "Unreached deliveries remain queued; check cohort email queue volume and API logs."
    end

    "#{alert.count} #{channel_label(alert.channel)} failures in the last hour (alert threshold #{alert.threshold}). " \
      "Sending continues; check the provider status and the API logs."
  end

  def self.channel_label(channel)
    {
      "email" => "email delivery",
      "push" => "push notification",
      "message_fanout" => "message delivery",
      "scheduled_task" => "scheduled task",
      "github" => "GitHub delivery"
    }.fetch(channel, channel.tr("_", " "))
  end
end
