# A cheap, read-only check that each school's delivery paths are wired
# (W5-SIGNALS #37). It sends nothing and writes nothing: every query runs in
# a READ ONLY transaction, so Postgres refuses any write it might attempt.
#
#   bin/rails delivery:canary                 # every school
#   SCHOOL=csg bin/rails delivery:canary      # one school
#
# Each check is "pass", "warn" (works, but a signal or fallback is missing)
# or "fail" (this school cannot deliver on that path). The task exits 1 when
# any check fails.
class DeliveryCanary
  Check = Data.define(:name, :status, :detail)

  SCHEDULE_STALE_AFTER = 26.hours

  def initialize(now: Time.current)
    @now = now
  end

  def call(schools)
    ApplicationRecord.transaction do
      ApplicationRecord.connection.execute("SET TRANSACTION READ ONLY")
      platform = platform_checks
      schools.map { |school| { school: school.slug, school_id: school.id, mode: mode(school), checks: platform + school_checks(school) } }
    end
  end

  private

  def mode(school)
    SendBudget.enforced_slug?(school.slug) ? "enforced" : "shadow"
  end

  def platform_checks
    [
      check("email.provider", ENV["RESEND_API_KEY"].present?, "RESEND_API_KEY is #{ENV['RESEND_API_KEY'].present? ? 'set' : 'missing'}"),
      check("email.links", FrontendUrlResolver.resolve.present?, "public frontend URL #{FrontendUrlResolver.resolve.present? ? 'resolves' : 'is missing'}"),
      check("email.bounce_webhook", ENV["RESEND_WEBHOOK_SECRET"].to_s.start_with?("whsec_"),
        "RESEND_WEBHOOK_SECRET #{ENV['RESEND_WEBHOOK_SECRET'].to_s.start_with?('whsec_') ? 'is set' : 'is missing: bounce and complaint holds cannot trip'}", missing: "warn"),
      check("push.web", WebPushNotificationService.configured?, "web push keys #{WebPushNotificationService.configured? ? 'are set' : 'are missing: web push is skipped'}", missing: "warn"),
      check("alerts.ops", OpsAlerts.recipients.any?, OpsAlerts.recipients.any? ? "#{OpsAlerts.recipients.size} ops recipient(s)" : "OPS_ALERT_EMAILS is empty: alerts are logged only", missing: "warn"),
      schedule_check("scheduled.platform", %w[scheduled_updates expo_push_receipts github_issue_deliveries delivery_counter_retention].map { |name| ScheduledTaskRun.task_key(name, school_id: nil) })
    ]
  end

  def school_checks(school)
    brand = SchoolBranding.for_school(school)
    sender = brand.email_sender.presence
    members = SchoolContext.enabled? ? SchoolMembership.active.where(school_id: school.id).select(:user_id) : User.not_archived.select(:id)
    tokens = MobilePushToken.where(user_id: members, failed_at: nil).count
    subscriptions = PushSubscription.where(user_id: members, failed_at: nil).count
    admins = SchoolRecipients.admins(school: school.id).count
    hold = SchoolSendHold.active_for(school.id)
    usage = SendBudget.usage(school.id, now: @now)
    failures = DeliverySignals.current(school.id, now: @now)
    over = failures.select { |channel, count| count >= DeliverySignals::THRESHOLDS.fetch(channel) }
    school_tasks = ScheduledTick::SCHOOL_TASKS.map { |name| ScheduledTaskRun.task_key(name, school_id: (school.id if SchoolContext.enabled?)) }
    [
      check("email.sender", sender.present?, sender ? "sends as #{sender}" : "no safe sender for this school: its email is skipped"),
      Check.new(name: "email.recent", status: "pass",
        detail: "#{SchoolMailDelivery.where(school_id: school.id, created_at: (@now - 7.days)..).count} accepted send(s) in 7 days"),
      check("push.devices", (tokens + subscriptions).positive?, "#{tokens} mobile token(s), #{subscriptions} web subscription(s) among members", missing: "warn"),
      check("alerts.admins", admins.positive?, "#{admins} admin(s) receive in-app alerts#{' (active schools only)' unless SendBudget.enforced_slug?(school.slug)}",
        missing: SendBudget.enforced_slug?(school.slug) ? "fail" : "warn"),
      check("sending.hold", hold.nil?, hold ? "paused since #{hold.created_at.utc.iso8601}: #{hold.reason}" : "not paused", missing: "warn"),
      Check.new(name: "sending.budget", status: "pass",
        detail: SendBudget::CHANNELS.map { |channel| "#{channel} #{usage.fetch(channel)}/#{SendBudget.limit_for(school.slug, channel)}" }.join(", ")),
      check("signals.failures", over.empty?, failures.map { |channel, count| "#{channel} #{count}" }.join(", ") + " this hour", missing: "warn"),
      schedule_check("scheduled.school", school_tasks)
    ]
  end

  def schedule_check(name, keys)
    runs = ScheduledTaskRun.where(name: keys).pluck(:name, :last_succeeded_at).to_h
    stale = keys.reject { |key| runs[key] && runs[key] >= @now - SCHEDULE_STALE_AFTER }
    check(name, stale.empty?, stale.empty? ? "#{keys.size} task(s) succeeded within #{SCHEDULE_STALE_AFTER.in_hours.to_i}h" : "stale or never run: #{stale.join(', ')}", missing: "warn")
  end

  def check(name, ok, detail, missing: "fail")
    Check.new(name: name, status: ok ? "pass" : missing, detail: detail)
  end
end
