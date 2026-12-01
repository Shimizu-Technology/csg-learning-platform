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
