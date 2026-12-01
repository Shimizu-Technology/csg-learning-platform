require "test_helper"
require "rake"

class LegacyPushSettlementTest < ActiveJob::TestCase
  setup do
    @environment = ENV.to_h
    %w[APPLY CONFIRM DRY_RUN].each { |key| ENV.delete(key) }
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "UTC")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "UTC")
    @recipient = admin("recipient", @csg)
    @announcement = announcement
    @notice = notice(@announcement)
  end

  teardown do
    ENV.replace(@environment)
  end

  test "the operator sweep reports unique pending IDs and only confirmed apply changes them" do
    @announcement.update_columns(push_requested_at: Time.current)
    queue(@notice)
    queue(@notice)
    missing = notice(announcement)
    missing.notifiable.delete
    queue(missing)
    historical = notice(announcement)
    queue(historical, finished_at: Time.current)
    unrelated_tuple = notice(announcement)
    queue(unrelated_tuple, notifiable_id: @announcement.id)

    before = Notification.order(:id).pluck(:id, :school_id, :legacy_push_retirement_reason, :updated_at)
    assert_equal({ "missing_notifiable" => 1, "stamped_school_1" => 1 }, report.fetch("outcomes"))
    ENV["APPLY"] = "1"
    assert_raises(SystemExit) { capture_io { invoke_task } }
    ENV.update("CONFIRM" => "settle-legacy-pushes", "DRY_RUN" => "1")
    assert_equal "dry_run", report.fetch("mode")
    assert_equal before, Notification.order(:id).pluck(:id, :school_id, :legacy_push_retirement_reason, :updated_at)

    ENV["DRY_RUN"] = "0"
    assert_equal({ "missing_notifiable" => 1, "stamped_school_1" => 1 }, report.fetch("outcomes"))
    assert_equal @csg.id, @notice.reload.school_id
    assert_equal "missing_notifiable", missing.reload.legacy_push_retirement_reason
    assert_nil historical.reload.school_id
    assert_nil unrelated_tuple.reload.school_id
    assert_equal({ "mode" => "apply", "total" => 0, "outcomes" => {} }, report)
  end

  test "activated delivery stamps a provably CSG notice and rechecks its audience" do
    dual = admin("dual", @csg, @actualize)
    revoked = admin("revoked", @csg)
    dual_notice = notice(@announcement, user: dual)
    revoked_notice = notice(@announcement, user: revoked)
    revoked.school_memberships.sole.update!(state: :revoked)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    deliveries = capture_deliveries do
      PushNotificationJob.perform_now("Announcement", @announcement.id, [ @notice.id, dual_notice.id, revoked_notice.id ])
    end

    assert_equal [ [ @notice.id ], [ @notice.id ] ], deliveries
    assert_equal @csg.id, @notice.reload.school_id
    assert_nil dual_notice.reload.school_id
    assert_equal "ambiguous_recipient", dual_notice.legacy_push_retirement_reason
    assert_equal "ineligible_recipient", revoked_notice.reload.legacy_push_retirement_reason

    # An ownership pass may populate school_id after the push was retired.
    Notification.where(id: dual_notice.id).update_all(school_id: @csg.id)
    dual.school_memberships.find_by!(school: @actualize).update!(state: :revoked)
    assert_empty capture_deliveries { PushNotificationJob.perform_now("Announcement", @announcement.id, [ dual_notice.id ]) }
  end

  test "an active observer membership does not make a legacy recipient ambiguous" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    @recipient.school_memberships.create!(school: @actualize, role: :observer, state: :active)

    assert_equal [ [ @notice.id ], [ @notice.id ] ],
      capture_deliveries { PushNotificationJob.perform_now("Announcement", @announcement.id, [ @notice.id ]) }
    assert_equal @csg.id, @notice.reload.school_id
    assert_nil @notice.legacy_push_retirement_reason
  end

  test "delivery retires a missing source and leaves a notice for a different source alone" do
    @announcement.delete
    other = notice(announcement)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"

    assert_empty capture_deliveries { PushNotificationJob.perform_now("Announcement", @announcement.id, [ @notice.id, other.id ]) }
    assert_equal "missing_notifiable", @notice.reload.legacy_push_retirement_reason
    assert_nil other.reload.legacy_push_retirement_reason
    assert_nil other.school_id
  end

  test "disabled school work is stamped and can be retried after reactivation" do
    recipient = admin("actualize", @actualize)
    source = announcement(school: @actualize, author: recipient)
    pending = notice(source, user: recipient)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"

    assert_empty capture_deliveries { PushNotificationJob.perform_now("Announcement", source.id, [ pending.id ]) }
    assert_equal @actualize.id, pending.reload.school_id
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    assert_equal [ [ pending.id ], [ pending.id ] ],
      capture_deliveries { PushNotificationJob.perform_now("Announcement", source.id, [ pending.id ]) }
  end

  test "platform owner receives an unscoped deletion alert under activation" do
    ENV.update("ACTIVE_SCHOOL_SLUGS" => "csg,actualize", "PLATFORM_OWNER_USER_ID" => @recipient.id.to_s,
      "WEB_PUSH_PUBLIC_KEY" => "fixture", "WEB_PUSH_PRIVATE_KEY" => "fixture", "WEB_PUSH_SUBJECT" => "mailto:test@example.test")
    requester = User.create!(clerk_id: "s16-deletion", email: "deletion@example.test")
    request = DataDeletionRequest.create!(user: requester)
    pending = NotificationDeliveryService.admin_alert(request, push: false).sole
    assert_equal @recipient.id, pending.user_id
    assert_nil pending.school_id
    queue(pending)
    ENV.update("APPLY" => "1", "CONFIRM" => "settle-legacy-pushes")
    assert_equal 0, report.fetch("total")

    @recipient.mobile_push_tokens.create!(token: "ExpoPushToken[platform-deletion]", platform: "ios", last_seen_at: Time.current)
    web, expo = capture_platform_alert_payloads do
      PushNotificationJob.perform_now("DataDeletionRequest", request.id, [ pending.id ])
    end

    assert_equal @recipient.id, web.first
    assert_equal pending.title, web.last.fetch("title")
    refute web.last.key?("school_slug")
    assert_equal pending.title, expo.fetch(:title)
    assert_equal @recipient.id, expo.dig(:data, :recipient_user_id)
    refute expo.fetch(:data).key?(:school_slug)
    assert_nil pending.reload.school_id
    assert_nil pending.legacy_push_retirement_reason
  end

  test "settlement preserves an unscoped needs-attention purchase alert only for the platform owner" do
    buyer = User.create!(clerk_id: "s16-buyer", email: "s16-buyer@example.test")
    curriculum = Curriculum.create!(name: "Legacy checkout")
    cohort = Cohort.create!(curriculum:, name: "Legacy cohort", start_date: Date.current)
    purchase = CoursePurchase.create!(user: buyer, cohort:, stripe_price_id: "price_fixture", status: "paid",
      terms_snapshot: { fulfillment_attention: "unresolvable_school" })
    unrelated = admin("unrelated", @csg)
    ENV.update("ACTIVE_SCHOOL_SLUGS" => "csg", "PLATFORM_OWNER_USER_ID" => @recipient.id.to_s)
    alert = NotificationDeliveryService.admin_alert(purchase, push: false).sole
    stray = purchase.notifications.create!(user: unrelated, notification_type: :course_purchase,
      title: alert.title, path: alert.path)
    queue(alert)
    queue(stray)

    assert_equal [ stray.id ], LegacyPushSettlement.unsettled(LegacyPushSettlement.pending).ids
    assert_equal({ "unscoped_notifiable" => 1 }, LegacyPushSettlement.run(apply: true))
    assert_nil alert.reload.school_id
    assert_nil alert.legacy_push_retirement_reason
    assert alert.push_delivery_allowed?
    refute stray.reload.push_delivery_allowed?
    assert_equal [ alert.id ], LegacyPushSettlement.delivery_scope(purchase.notifications).ids
  end

  test "both modes bound the candidate query and restore caller timeouts" do
    queue(@notice)
    settings = "SELECT current_setting('lock_timeout'), current_setting('statement_timeout')"
    before = Notification.connection.select_rows(settings)
    pending = LegacyPushSettlement.pending.where(
      "current_setting('lock_timeout') = '5s' AND current_setting('statement_timeout') = '1min'"
    )
    assert_equal({ "stamped_school_1" => 1 }, LegacyPushSettlement.run(pending))
    assert_nil @notice.reload.school_id
    assert_equal({ "stamped_school_1" => 1 }, LegacyPushSettlement.run(pending, apply: true))
    assert_equal before, Notification.connection.select_rows(settings)
    assert_equal @csg.id, @notice.reload.school_id
  end

  test "a cancelled batch rolls back and can be rerun" do
    queue(@notice)
    connection = Notification.connection
    slow = LegacyPushSettlement.pending.where("pg_sleep(0.1) IS NOT NULL")
    shorten_timeout = lambda do |*args|
      if args.last[:sql] == "SET LOCAL statement_timeout = '60s'"
        connection.execute("SET LOCAL statement_timeout = '5ms'")
      end
    end

    ActiveSupport::Notifications.subscribed(shorten_timeout, "sql.active_record") do
      assert_raises(ActiveRecord::QueryCanceled) { LegacyPushSettlement.run(slow, apply: true) }
    end
    assert_nil @notice.reload.school_id
    assert_equal({ "stamped_school_1" => 1 }, LegacyPushSettlement.run(apply: true))
    assert_equal @csg.id, @notice.reload.school_id
  end

  test "flag off keeps NULL-school delivery and leaves settlement fields untouched" do
    Notification.where(id: @notice.id).update_all(legacy_push_retirement_reason: "ambiguous_recipient")
    before = @notice.reload.attributes
    assert_equal [ [ @notice.id ], [ @notice.id ] ],
      capture_deliveries { PushNotificationJob.perform_now("Announcement", @announcement.id, [ @notice.id ]) }
    assert_equal before, @notice.reload.attributes
  end

  private

  def admin(name, *schools)
    user = User.create!(clerk_id: "s16-#{name}", email: "#{name}@example.test", role: :admin)
    user.school_memberships.where.not(school_id: schools.map(&:id)).delete_all
    schools.each do |school|
      user.school_memberships.find_or_initialize_by(school:).update!(state: :active, role: :admin)
    end
    user
  end

  def announcement(school: @csg, author: @recipient)
    Announcement.create!(school_id: school.id, author:, title: "Queued update", body: "Welcome", audience: :global, status: :published)
  end

  def notice(source, user: @recipient)
    user.notifications.create!(notifiable: source, notification_type: :announcement, title: source.title, path: "/updates")
  end

  def queue(notice, notifiable_id: notice.notifiable_id, finished_at: nil)
    job = PushNotificationJob.new(notice.notifiable_type, notifiable_id, [ notice.id ])
    SolidQueue::Job.create!(class_name: job.class.name, queue_name: job.queue_name, active_job_id: job.job_id,
      arguments: job.serialize, finished_at:)
  end

  def invoke_task
    Rails.application.load_tasks unless Rake::Task.task_defined?("schools:settle_legacy_pushes")
    task = Rake::Task["schools:settle_legacy_pushes"]
    task.reenable
    task.invoke
  end

  def report
    output, = capture_io { invoke_task }
    JSON.parse(output)
  end

  def capture_platform_alert_payloads
    original_web_new = WebPushNotificationService.method(:new)
    original_expo_new = ExpoPushNotificationService.method(:new)
    web = original_web_new.call
    expo = original_expo_new.call
    web_payloads = []
    expo_payloads = []
    web.define_singleton_method(:deliver_to_user) { |user_id, payload| web_payloads << [ user_id, JSON.parse(payload) ] }
    expo.define_singleton_method(:deliver_batches) do |batches|
      expo_payloads.concat(batches.flatten(1).map { |_, payload, _| payload })
      []
    end
    WebPushNotificationService.define_singleton_method(:new) { web }
    ExpoPushNotificationService.define_singleton_method(:new) { expo }
    yield
    [ web_payloads.sole, expo_payloads.sole ]
  ensure
    WebPushNotificationService.define_singleton_method(:new, original_web_new)
    ExpoPushNotificationService.define_singleton_method(:new, original_expo_new)
  end

  def capture_deliveries
    deliveries = []
    providers = [ WebPushNotificationService, ExpoPushNotificationService ]
    originals = providers.map { |provider| provider.method(:announcement_published) }
    providers.each do |provider|
      provider.define_singleton_method(:announcement_published) { |_, items| deliveries << items.pluck(:id) }
    end
    yield
    deliveries
  ensure
    providers.zip(originals).each { |provider, original| provider.define_singleton_method(:announcement_published, original) }
  end
end
