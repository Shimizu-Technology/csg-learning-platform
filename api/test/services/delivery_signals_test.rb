require "test_helper"
require "minitest/mock"
require_relative "../support/locked_delivery_counters"

# W5-SIGNALS (#37): per-school failure counts, alerts and the read-only canary.
class DeliverySignalsTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include LockedDeliveryCounters

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS OPS_ALERT_EMAILS RESEND_API_KEY RESEND_FROM_EMAIL].freeze

  setup do
    @env = ENV.to_h.slice(*ENV_KEYS)
    ENV_KEYS.each { |key| ENV.delete(key) }
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "UTC")
    @other = School.create!(slug: "signals-other", name: "Signals Other", time_zone: "America/Chicago")
    @csg_admin = admin("signals-csg", @csg)
    @other_admin = admin("signals-other", @other)
    @emails = []
    @original_send = Resend::Emails.method(:send)
    emails = @emails
    Resend::Emails.define_singleton_method(:send) { |params, *_args, **_options| emails << params; { id: "ops-#{emails.size}" } }
    travel_to Time.utc(2026, 12, 1, 10, 15)
  end

  teardown do
    travel_back
    Resend::Emails.define_singleton_method(:send, @original_send)
    ENV_KEYS.each { |key| @env.key?(key) ? ENV[key] = @env[key] : ENV.delete(key) }
  end

  test "counts per school and alerts once when the threshold is first reached" do
    activate("csg,signals-other")
    perform_enqueued_jobs do
      9.times { DeliverySignals.failure!(@other.id, :email) }
      assert_equal 0, SchoolDeliveryAlert.count
      DeliverySignals.failure!(@other.id, :email)
      DeliverySignals.failure!(@other.id, :email)
    end

    alert = SchoolDeliveryAlert.sole
    assert_equal [ @other.id, "failure:email", 10, 10 ], [ alert.school_id, alert.kind, alert.count, alert.threshold ]
    assert_equal 11, DeliverySignals.current(@other.id).fetch("email")
    notice = @other_admin.notifications.sole
    assert_equal [ "Delivery problems: email delivery", "/admin/settings?tab=sending", @other.id ], [ notice.title, notice.path, notice.school_id ]
    assert_includes notice.body, "10 email delivery failures in the last hour"
  end

  test "one school's failures never count toward or alert another school" do
    activate("csg,signals-other")
    perform_enqueued_jobs { 12.times { DeliverySignals.failure!(@other.id, :push) } }

    assert_equal 12, DeliverySignals.current(@other.id).fetch("push")
    assert_equal 0, DeliverySignals.current(@csg.id).fetch("push")
    assert_equal [ @other.id ], SchoolDeliveryAlert.pluck(:school_id)
    assert_empty @csg_admin.notifications
    assert_equal 1, @other_admin.notifications.count
  end

  test "a lasting outage alerts once per 6-hour UTC window, and again once the window turns over" do
    travel_to Time.utc(2026, 12, 1, 1, 10)
    perform_enqueued_jobs do
      6.times { DeliverySignals.failure!(@other.id, :push) }
      travel_to Time.utc(2026, 12, 1, 5, 50)
      7.times { DeliverySignals.failure!(@other.id, :push) }
      travel_to Time.utc(2026, 12, 1, 6, 5)
      4.times { DeliverySignals.failure!(@other.id, :push) }
      assert_equal 1, SchoolDeliveryAlert.count, "under the threshold in the new hour"
      DeliverySignals.failure!(@other.id, :push)
    end
    alerts = SchoolDeliveryAlert.where(school_id: @other.id, kind: "failure:push").order(:created_at)
    assert_equal [ "cooldown:#{Time.utc(2026, 12, 1, 0).to_i}", "cooldown:#{Time.utc(2026, 12, 1, 6).to_i}" ], alerts.pluck(:dedupe_key)
  end

  test "an alert stays unique per school, kind and window even when two processes cross together" do
    args = { school_id: @other.id, kind: "failure:email", count: 10, threshold: 10, window_start: Time.current }
    first = DeliveryAlerts.raise!(**args)
    second = DeliveryAlerts.raise!(**args.merge(count: 11))
    assert first
    assert_nil second
    assert DeliveryAlerts.raise!(**args.merge(school_id: @csg.id)), "another school has its own alert"
    assert DeliveryAlerts.raise!(**args.merge(school_id: nil)), "the platform has its own alert"
    assert_nil DeliveryAlerts.raise!(**args.merge(school_id: nil))
    assert_equal 3, SchoolDeliveryAlert.count
    assert_enqueued_jobs 3, only: DeliveryAlertJob
  end

  test "a real counter failure inside a transaction never aborts it" do
    with_locked_delivery_counters do
      ActiveRecord::Base.transaction do
        DeliverySignals.failure!(@other.id, :email)
        assert_not SendBudget.consume(@other.id, :email).nil?
        assert User.create!(clerk_id: "signals-after-lock", email: "signals-after-lock@example.test", role: :student)
      end
    end
    assert User.exists?(clerk_id: "signals-after-lock")
    assert_equal 0, DeliverySignals.current(@other.id).fetch("email")
  end

  test "a hold alert delivered late describes its own hold, and a newer hold separately" do
    activate("csg,signals-other")
    first = SendBudget.trip!(@other.id, "email_budget", { "count" => 5_001, "limit" => 5_000 })
    first_alert = SchoolDeliveryAlert.find_by!(dedupe_key: "hold:#{first.id}")
    first.release!(user: @other_admin)
    second = SendBudget.trip!(@other.id, "complaint_rate", { "count" => 4 })
    second_alert = SchoolDeliveryAlert.find_by!(dedupe_key: "hold:#{second.id}")
    assert_equal first.id, first_alert.hold_id

    DeliveryAlertJob.perform_now(first_alert.id)
    DeliveryAlertJob.perform_now(second_alert.id)

    late = @other_admin.notifications.find_by!(notifiable: first_alert)
    assert_equal "Sending was paused", late.title
    assert_equal "Sending for Signals Other was paused (the school reached its daily email limit) and has since been resumed. " \
      "Sending is paused again because too many recipients marked the school's email as spam.", late.body
    current = @other_admin.notifications.find_by!(notifiable: second_alert)
    assert_equal [ "Sending paused", second.staff_message ], [ current.title, current.body ]
  end

  test "flag off: CSG admins get no new notifications, while the ops list gets the alert" do
    ENV["OPS_ALERT_EMAILS"] = "admin@shimizu-technology.com"
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    perform_enqueued_jobs { 10.times { DeliverySignals.failure!(@csg.id, :email) } }

    assert_equal 1, SchoolDeliveryAlert.where(school_id: @csg.id).count
    assert_empty Notification.where(notifiable_type: "SchoolDeliveryAlert")
    ops = @emails.sole
    assert_equal [ "admin@shimizu-technology.com" ], ops[:to]
    assert_includes ops[:subject], "Delivery problems: email delivery"
    assert_includes ops[:text], "#{@csg.name} (#{@csg.slug}"
  end

  test "platform failures alert only the ops list and are logged when the list is unset" do
    activate("csg,signals-other")
    perform_enqueued_jobs { DeliverySignals.failure!(nil, :scheduled_task, detail: "github_reconciliation") }

    alert = SchoolDeliveryAlert.sole
    assert alert.platform?
    assert_empty Notification.where(notifiable_type: "SchoolDeliveryAlert")
    assert_empty @emails
    assert_equal 1, DeliverySignals.current(nil).fetch("scheduled_task")
  end

  test "a failure inside a transaction that rolls back is still counted" do
    ActiveRecord::Base.transaction do
      DeliverySignals.failure!(@other.id, :message_fanout)
      assert_equal 0, DeliverySignals.current(@other.id).fetch("message_fanout")
      raise ActiveRecord::Rollback
    end
    assert_equal 1, DeliverySignals.current(@other.id).fetch("message_fanout")

    ActiveRecord::Base.transaction { DeliverySignals.failure!(@other.id, :message_fanout) }
    assert_equal 2, DeliverySignals.current(@other.id).fetch("message_fanout")
  end

  test "recording never raises into the send path" do
    DeliveryCounter.stub(:increment!, ->(*, **) { raise ActiveRecord::ConnectionNotEstablished }) do
      assert_nothing_raised { DeliverySignals.failure!(@other.id, :email) }
    end
  end

  test "counters increment atomically, read in one query and prune in bounded batches" do
    assert_equal 1, DeliveryCounter.increment!("probe", window: 1.hour)
    assert_equal 4, DeliveryCounter.increment!("probe", window: 1.hour, by: 3)
    assert_equal({ "probe" => 4 }, DeliveryCounter.read(%w[probe missing], window: 1.hour))
    DeliveryCounter.increment!("old", window: 1.hour, now: 9.days.ago)

    metrics = DeliveryCounter.prune!
    assert_operator metrics[:claimed], :>=, 1
    assert DeliveryCounter.exists?(key: "probe")
    assert_not DeliveryCounter.exists?(key: "old")
  end

  test "admins only see delivery alert notices while they are admins" do
    activate("csg,signals-other")
    perform_enqueued_jobs { 3.times { DeliverySignals.failure!(@other.id, :message_fanout) } }
    notice = @other_admin.notifications.sole
    context = SchoolContext.resolve(user: @other_admin, selector: @other.slug)
    assert_includes Notification.visible_to(@other_admin, context: context), notice

    @other.school_memberships.find_by!(user: @other_admin).update!(role: :instructor)
    context = SchoolContext.resolve(user: @other_admin, selector: @other.slug)
    assert_not_includes Notification.visible_to(@other_admin, context: context), notice
  end

  test "the canary reads every school's delivery paths without writing" do
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    activate("csg,signals-other")
    before = [ DeliveryCounter.count, SchoolDeliveryAlert.count, SchoolSendHold.count, Notification.count ]

    results = DeliveryCanary.new.call([ @csg, @other ])

    assert_equal before, [ DeliveryCounter.count, SchoolDeliveryAlert.count, SchoolSendHold.count, Notification.count ]
    assert_equal %w[csg signals-other], results.map { |result| result[:school] }
    assert_equal %w[enforced enforced], results.map { |result| result[:mode] }
    checks = results.last[:checks].index_by(&:name)
    assert_equal "pass", checks.fetch("email.provider").status
    assert_equal "pass", checks.fetch("alerts.admins").status
    assert_equal "warn", checks.fetch("alerts.ops").status
    assert_equal "pass", checks.fetch("sending.hold").status
    assert_match(/email 0\/5000/, checks.fetch("sending.budget").detail)
  end

  test "the canary refuses to write" do
    error = assert_raises(ActiveRecord::StatementInvalid) do
      DeliveryCanary.new.stub(:platform_checks, -> { DeliveryCounter.increment!("canary", window: 1.hour); [] }) do |canary|
        canary.call([ @other ])
      end
    end
    assert_match(/read-only transaction/, error.message)
  end

  private

  def activate(slugs)
    ENV["ACTIVE_SCHOOL_SLUGS"] = slugs
  end

  def admin(name, school)
    user = User.create!(clerk_id: name, email: "#{name}@example.test", first_name: name, last_name: "Admin", role: :admin)
    school.school_memberships.create!(user: user, role: :admin, state: :active)
    user
  end
end
