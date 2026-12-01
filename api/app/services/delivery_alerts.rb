# Raises a SchoolDeliveryAlert at most once per school, kind and cooldown,
# then notifies after any open transaction commits (DeliveryAlertJob).
module DeliveryAlerts
  SETTINGS_PATH = "/admin/settings?tab=sending".freeze

  def self.raise!(school_id:, kind:, count:, threshold:, window_start:, now: Time.current)
    recent = SchoolDeliveryAlert.where(school_id: school_id, kind: kind).where(created_at: (now - SchoolDeliveryAlert::COOLDOWN)..)
    if recent.exists?
      Rails.logger.info("[DeliveryAlert] cooldown school_id=#{school_id || 'platform'} kind=#{kind} count=#{count}")
      return nil
    end

    school_id = nil if school_id && !School.exists?(id: school_id)
    alert = SchoolDeliveryAlert.create!(school_id: school_id, kind: kind, count: count, threshold: threshold,
      window_start: window_start, created_at: now)
    Rails.logger.warn("[DeliveryAlert] raised id=#{alert.id} school_id=#{school_id || 'platform'} kind=#{kind} count=#{count} threshold=#{threshold}")
    DeliveryAlertJob.perform_later(alert.id)
    alert
  end

  # In-app alerts go to a school's admins only while the school is active
  # (ACTIVE_SCHOOL_SLUGS). With the flag off, CSG admins see no new
  # notifications; the ops list and the logs still carry the alert.
  def self.notify_admins?(school)
    school.present? && SchoolContext.active_slugs.include?(school.slug)
  end

  def self.title(alert)
    return "Sending paused" if alert.hold?

    "Delivery problems: #{channel_label(alert.channel)}"
  end

  def self.body(alert, hold: nil)
    return hold.staff_message if alert.hold? && hold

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
