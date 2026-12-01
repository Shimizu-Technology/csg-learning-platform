# Delivers a SchoolDeliveryAlert (W5-SIGNALS #37): an in-app notice to each of
# the school's admins (active schools only) and an email to the ops list.
# In-app notices are unique per alert and admin, so a replay sends nothing
# twice to admins.
class DeliveryAlertJob < ApplicationJob
  queue_as :default

  def perform(alert_id)
    alert = SchoolDeliveryAlert.find_by(id: alert_id)
    return unless alert

    school = alert.school
    if alert.hold? && school
      # Describe this alert's own hold, even if another has replaced it.
      own = SchoolSendHold.find_by(id: alert.hold_id, school_id: school.id)
      hold = own if own&.active?
      current = SchoolSendHold.active_for(school.id) unless hold
    end
    title = DeliveryAlerts.title(alert, released: alert.hold? && hold.nil?)
    body = DeliveryAlerts.body(alert, hold: hold, current_hold: current, school: school)
    notify_admins(alert, school, title, body) if DeliveryAlerts.notify_admins?(school)
    OpsAlerts.deliver(subject: "#{title} - #{school ? "#{school.name} (#{school.slug})" : 'platform'}", text: ops_text(alert, school, body))
  end

  private

  def notify_admins(alert, school, title, body)
    SchoolRecipients.admins(school: school.id).find_each do |admin|
      Notification.create!(user: admin, notifiable: alert, school_id: school.id, notification_type: :system,
        title: title, body: body, path: DeliveryAlerts::SETTINGS_PATH)
    rescue ActiveRecord::RecordNotUnique
      next
    end
  end

  def ops_text(alert, school, body)
    [
      body,
      "",
      "School: #{school ? "#{school.name} (#{school.slug}, id #{school.id})" : 'platform (not per school)'}",
      "Alert: #{alert.kind} (id #{alert.id})",
      "Count: #{alert.count} (threshold #{alert.threshold}) in the window starting #{alert.window_start.utc.iso8601}",
      (alert.hold? ? "Each new pause alerts once." : "Next alert for this school and kind: not before #{(DeliveryAlerts.cooldown_start(alert.created_at) + SchoolDeliveryAlert::COOLDOWN).utc.iso8601} (UTC 6-hour windows)"),
      "",
      "Runbook: docs/DEPLOYMENT.md, \"Delivery signals and send holds\"."
    ].join("\n")
  end
end
