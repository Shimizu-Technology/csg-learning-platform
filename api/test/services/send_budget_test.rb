require "test_helper"
require "minitest/mock"
require_relative "../support/locked_delivery_counters"

# W5-SEND-BUDGET (#38): per-school budgets, the spam hold and its release.
class SendBudgetTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include LockedDeliveryCounters

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS SCHOOL_SEND_BUDGETS OPS_ALERT_EMAILS].freeze

  setup do
    @env = ENV.to_h.slice(*ENV_KEYS)
    ENV_KEYS.each { |key| ENV.delete(key) }
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "UTC")
    @school_a = School.create!(slug: "budget-a", name: "Budget A", time_zone: "America/Chicago")
    @school_b = School.create!(slug: "budget-b", name: "Budget B", time_zone: "America/Chicago")
    @admin_a = User.create!(clerk_id: "budget-admin-a", email: "budget-admin-a@example.test", first_name: "Ada", last_name: "Admin", role: :admin)
    @school_a.school_memberships.create!(user: @admin_a, role: :admin, state: :active)
    travel_to Time.utc(2026, 12, 1, 10, 15)
  end

  teardown do
    travel_back
    ENV_KEYS.each { |key| @env.key?(key) ? ENV[key] = @env[key] : ENV.delete(key) }
  end

  test "flag off: CSG is counted in shadow mode and never refused, even far over its budget" do
    ENV["SCHOOL_SEND_BUDGETS"] = { "csg" => { "email" => 2 } }.to_json
    logs = capture_logs do
      decisions = 5.times.map { SendBudget.consume(@csg.id, :email) }
      assert decisions.all?(&:allowed?)
    end
    assert_equal 5, SendBudget.usage(@csg.id).fetch("email")
    assert_equal 0, SchoolSendHold.count
    assert_equal 1, logs.scan("[SendBudget] would_hold school_id=#{@csg.id} channel=email count=3 limit=2").size
  end

  test "a nil school (legacy CSG rows) counts as CSG" do
    SendBudget.consume(nil, :push, by: 3)
    assert_equal 3, SendBudget.usage(@csg.id).fetch("push")
  end

  test "an enforced school trips its hold at the budget, refuses every channel, and leaves other schools alone" do
    activate
    ENV["SCHOOL_SEND_BUDGETS"] = { "budget-a" => { "announcements" => 2 } }.to_json
    perform_enqueued_jobs do
      2.times { assert SendBudget.consume(@school_a.id, :announcements).allowed? }
      refused = SendBudget.consume(@school_a.id, :announcements)
      assert_equal :held, refused.status
      assert_includes refused.message, "reached its daily announcement limit"
    end

    hold = SchoolSendHold.active_for(@school_a.id)
    assert_equal [ "announcement_budget", 3, 2 ], [ hold.reason, hold.detail["count"], hold.detail["limit"] ]
    assert_not SendBudget.consume(@school_a.id, :email).allowed?
    assert_not SendBudget.consume(@school_a.id, :push, by: 10).allowed?
    assert_equal 0, SendBudget.usage(@school_a.id).fetch("email"), "refused sends are not counted"

    assert SendBudget.consume(@school_b.id, :announcements).allowed?
    assert SendBudget.consume(@school_b.id, :email).allowed?
    assert_nil SchoolSendHold.active_for(@school_b.id)

    alert = SchoolDeliveryAlert.sole
    assert_equal [ @school_a.id, "hold:announcement_budget" ], [ alert.school_id, alert.kind ]
    notice = @admin_a.notifications.sole
    assert_equal "Sending paused", notice.title
    assert_equal hold.staff_message, notice.body
  end

  test "two sends that both read the last free slot go out, and the one that crosses the budget trips the hold" do
    activate
    ENV["SCHOOL_SEND_BUDGETS"] = { "budget-a" => { "email" => 2 } }.to_json
    assert SendBudget.consume(@school_a.id, :email).allowed?

    # Both checks run before either increment is written, as with two
    # concurrent requests; the increments land when their transactions end.
    decisions = []
    perform_enqueued_jobs do
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.transaction(requires_new: true) { decisions << SendBudget.consume(@school_a.id, :email) }
        ActiveRecord::Base.transaction(requires_new: true) { decisions << SendBudget.consume(@school_a.id, :email) }
        assert_nil SchoolSendHold.active_for(@school_a.id)
      end
    end

    assert decisions.all?(&:allowed?), "each saw one slot left"
    assert_equal 3, SendBudget.usage(@school_a.id).fetch("email")
    hold = SchoolSendHold.active_for(@school_a.id)
    assert_equal [ "email_budget", 3, 2 ], [ hold.reason, hold.detail["count"], hold.detail["limit"] ]
    assert_equal 1, @admin_a.notifications.where(notifiable_type: "SchoolDeliveryAlert").count
    assert_not SendBudget.consume(@school_a.id, :email).allowed?
    assert_nil SchoolSendHold.active_for(@school_b.id)
  end

  test "a held school is refused with the hold's reason from the one guarded read" do
    activate
    hold = SchoolSendHold.trip!(@school_a.id, "bounce_rate", { "count" => 12 })
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name].to_s.match?(/SCHEMA|TRANSACTION/) || payload[:sql].match?(/\A\s*(SAVEPOINT|RELEASE|ROLLBACK)/) }
    decision = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { SendBudget.consume(@school_a.id, :email) }
    assert_equal :held, decision.status
    assert_equal hold.staff_message, decision.message
    assert_equal 1, queries.size, queries.join("\n")
  end

  test "a lock on school_send_holds never aborts the caller's transaction" do
    activate
    with_locked_delivery_counters(table: "school_send_holds") do
      ActiveRecord::Base.transaction do
        assert SendBudget.consume(@school_a.id, :announcements, charge_on: :commit).allowed?, "fails open"
        assert User.create!(clerk_id: "budget-after-hold-lock", email: "budget-after-hold-lock@example.test", role: :student)
      end
    end
    assert User.exists?(clerk_id: "budget-after-hold-lock")
  end

  test "release restarts the tripped channel's daily count and keeps the hold as history" do
    activate
    ENV["SCHOOL_SEND_BUDGETS"] = { "budget-a" => { "email" => 3 } }.to_json
    4.times { SendBudget.consume(@school_a.id, :email) }
    hold = SchoolSendHold.active_for(@school_a.id)
    assert_equal "email_budget", hold.reason

    assert hold.release!(user: @admin_a, note: "Graduation week reminders")
    assert_not hold.release!(user: @admin_a), "a released hold cannot be released twice"
    assert_equal [ @admin_a.id, "Graduation week reminders" ], hold.reload.values_at(:released_by_id, :release_note)
    assert_equal 0, SendBudget.usage(@school_a.id).fetch("email")
    assert SendBudget.consume(@school_a.id, :email).allowed?
    assert_equal 1, SchoolSendHold.where(school_id: @school_a.id).count
  end

  test "only one hold is active per school, even when two sends trip it at once" do
    activate
    first = SchoolSendHold.trip!(@school_a.id, "push_budget", { "count" => 1 })
    second = SchoolSendHold.trip!(@school_a.id, "email_budget", { "count" => 1 })
    assert first
    assert_nil second
    assert_equal "push_budget", SchoolSendHold.active_for(@school_a.id).reason
  end

  test "complaint and bounce rates trip an enforced school after the minimum volume" do
    activate
    sends = 60.times.map { |index| deliver(@school_a, "a-#{index}") }
    2.times { |index| event(sends[index], "email.complained") }
    assert_nil SendBudget.evaluate_mail_reputation(@school_a.id)[:reason], "two complaints stay under the minimum"

    event(sends[2], "email.complained")
    assert_equal "complaint_rate", SendBudget.evaluate_mail_reputation(@school_a.id)[:reason]
    hold = SchoolSendHold.active_for(@school_a.id)
    assert_equal [ "complaint_rate", 60, 3 ], hold.detail.values_at("sent", "complaints").unshift(hold.reason)

    hold.release!(user: @admin_a)
    travel 1.minute
    assert_nil SendBudget.evaluate_mail_reputation(@school_a.id)[:reason], "the rate window restarts at the release"
    assert_nil SchoolSendHold.active_for(@school_a.id)
  end

  test "permanent bounces trip the bounce rate; school B's events never count for school A" do
    activate
    sends = 100.times.map { |index| deliver(@school_b, "b-#{index}") }
    10.times { |index| event(sends[index], "email.bounced") }
    50.times { |index| deliver(@school_a, "a-#{index}") }

    assert_equal "bounce_rate", SendBudget.evaluate_mail_reputation(@school_b.id)[:reason]
    assert_equal({ sent: 50, complaints: 0, bounces: 0 }, SendBudget.mail_reputation(@school_a.id))
    assert_nil SchoolSendHold.active_for(@school_a.id)
  end

  test "flag off: a high complaint rate is logged, never held" do
    sends = 60.times.map { |index| deliver(@csg, "csg-#{index}") }
    5.times { |index| event(sends[index], "email.complained") }
    logs = capture_logs { assert_equal "complaint_rate", SendBudget.evaluate_mail_reputation(@csg.id)[:reason] }
    assert_nil SchoolSendHold.active_for(@csg.id)
    assert_includes logs, "[SendBudget] would_hold school_id=#{@csg.id} reason=complaint_rate"
  end

  test "a counter failure fails open" do
    activate
    DeliveryCounter.stub(:write, ->(*) { raise ActiveRecord::ConnectionNotEstablished }) do
      assert SendBudget.consume(@school_a.id, :email).allowed?
    end
  end

  test "a school override that is not an object falls back to the defaults" do
    ENV["SCHOOL_SEND_BUDGETS"] = { "budget-a" => 7, "budget-b" => [ 1, 2 ], "csg" => "lots" }.to_json
    assert_equal 5_000, SendBudget.limit_for("budget-a", "email")
    assert_equal 50_000, SendBudget.limit_for("budget-b", "push")
    assert_equal 100, SendBudget.limit_for("csg", "announcements")
    assert SendBudget.consume(@school_a.id, :email).allowed?
  end

  test "a hold alert sent after its hold was released says so, not that deliveries failed" do
    alert = SchoolDeliveryAlert.create!(school: @school_a, kind: "hold:email_budget", count: 5_001, threshold: 5_000,
      window_start: Time.current, dedupe_key: "hold:test", created_at: Time.current)
    body = DeliveryAlerts.body(alert, hold: nil)
    assert_equal "Sending for Budget A was paused (the school reached its daily email limit) and has since been resumed.", body
    assert_not_includes body, "failures"
    assert_equal "Sending was paused", DeliveryAlerts.title(alert, released: true)
    assert_equal "Sending paused", DeliveryAlerts.title(alert)
  end

  test "platform push notices are never charged to or held by a school once the flag is on" do
    activate
    SchoolSendHold.trip!(@csg.id, "push_budget", { "count" => 1 })
    admin = User.create!(clerk_id: "budget-platform-admin", email: "budget-platform-admin@example.test", role: :admin)
    request = DataDeletionRequest.create!(user: admin)
    notice = admin.notifications.create!(notifiable: request, notification_type: :data_deletion_request, title: "Deletion request", path: "/admin/safety")
    assert_nil notice.school_id

    assert_equal [ notice.id ], PushSendGate.new.filter(Notification.where(id: notice.id)).pluck(:id)
    assert_equal 0, SendBudget.usage(@csg.id).fetch("push")

    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    PushSendGate.new.filter(Notification.where(id: notice.id))
    assert_equal 1, SendBudget.usage(@csg.id).fetch("push"), "with the flag off, a school-less notice is CSG's"
  end

  test "documented defaults and overrides" do
    assert_equal({ "email" => 5_000, "push" => 50_000, "announcements" => 100 }, SendBudget::DEFAULT_LIMITS)
    ENV["SCHOOL_SEND_BUDGETS"] = { "budget-a" => { "push" => 10, "email" => -1 } }.to_json
    assert_equal 10, SendBudget.limit_for("budget-a", "push")
    assert_equal 5_000, SendBudget.limit_for("budget-a", "email"), "invalid overrides fall back to the default"
    ENV["SCHOOL_SEND_BUDGETS"] = "{not json"
    assert_equal 50_000, SendBudget.limit_for("budget-a", "push")
  end

  private

  def activate
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,budget-a,budget-b"
  end

  def deliver(school, name)
    address = "#{name}@example.test"
    SchoolMailDelivery.record_acceptance(school.id, address, "provider-#{name}")
    # Acceptance rows take the database clock; keep them on the test's clock.
    SchoolMailDelivery.where(provider_id: "provider-#{name}").update_all(created_at: 1.hour.ago)
    [ "provider-#{name}", address ]
  end

  def event(send, kind)
    provider_id, address = send
    ResendMailEvent.create!(webhook_id: "#{kind}-#{provider_id}", provider_id: provider_id, kind: kind, suppress: true,
      recipient_digest: SchoolMailDelivery.recipient_digest(address))
  end

  def capture_logs
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output)
    original = Rails.logger
    Rails.logger = logger
    yield
    output.string
  ensure
    Rails.logger = original
  end
end
