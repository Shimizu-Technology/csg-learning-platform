require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

class CalendarSubscriptionRacesTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  setup do
    @threads = []
    @slugs, @origin = ENV.values_at("ACTIVE_SCHOOL_SLUGS", "CALENDAR_FEED_ORIGIN")
    suffix = SecureRandom.hex(5)
    @school = School.create!(slug: "calendar-race-#{suffix}", name: "Calendar race", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    ENV["CALENDAR_FEED_ORIGIN"] = "https://calendar-api.example.test"
    @settings = SchoolSetting.create!(school_id: @school.id, features: { "calendar_subscriptions" => true })
    @learner = User.create!(clerk_id: "calendar-race-#{suffix}", email: "calendar-race-#{suffix}@example.test")
    @admin = User.create!(clerk_id: "calendar-admin-#{suffix}", email: "calendar-admin-#{suffix}@example.test", role: :admin)
    @school.school_memberships.create!(user: @learner, state: :active, role: :student)
    @school.school_memberships.create!(user: @admin, state: :active, role: :admin)
    @curriculum = Curriculum.create!(name: "Race curriculum", school_id: @school.id)
    @cohort = Cohort.create!(name: "Race cohort", school_id: @school.id, curriculum: @curriculum,
      status: :active, start_date: Date.current)
    @enrollment = @cohort.enrollments.create!(user: @learner, school_id: @school.id, curriculum_id: @curriculum.id)
  end

  teardown do
    finish_test_threads(@threads)
    ENV["ACTIVE_SCHOOL_SLUGS"] = @slugs
    ENV["CALENDAR_FEED_ORIGIN"] = @origin
    if @school
      CalendarSubscription.where(school: @school).delete_all
      DataDeletionRequest.where(user: @learner).delete_all if @learner
      @enrollment&.destroy!
      @cohort&.destroy!
      @curriculum&.destroy!
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      SchoolMembership.where(school: @school).delete_all
      @settings&.delete
      @school.delete
      delete_test_users(@learner, @admin)
    end
  end

  test "competing issues and rotations each yield one URL and one stale result" do
    issue = competing_writes(:issue, subscription.status.fetch(:generation))
    assert_equal 1, @learner.calendar_subscriptions.active.count
    assert_equal issue[:generation], subscription.status.fetch(:generation)

    replacement = competing_writes(:rotate, issue.fetch(:generation))
    rows = CalendarSubscription.where(user: @learner)
    assert_equal 2, rows.count
    assert_equal 1, rows.active.count
    refute_equal issue.fetch(:generation), replacement.fetch(:generation)
    refute_equal issue.fetch(:url), replacement.fetch(:url)
  end

  test "a committed blocking request fences both new issue and rotation" do
    initial = subscription.status.fetch(:generation)
    waiting = nil
    DataDeletionRequest.transaction do
      DataDeletionRequest.create!(user: @learner)
      waiting = in_thread { try_write(:issue, initial) }
      wait_until_blocked_or_done(waiting)
      assert waiting.alive?
    end
    assert_equal :unavailable, waiting.value

    @learner.data_deletion_requests.first!.update!(status: :declined, retention_note: "Declined")
    issue = subscription.issue(generation: subscription.status.fetch(:generation))
    DataDeletionRequest.transaction do
      DataDeletionRequest.create!(user: @learner)
      waiting = in_thread { try_write(:rotate, issue.fetch(:generation)) }
      wait_until_blocked_or_done(waiting)
      assert waiting.alive?
    end
    assert_equal :unavailable, waiting.value
    assert_empty @learner.calendar_subscriptions.active
  end

  test "scope revocation acquires the same fence as rotation" do
    issued = subscription.issue(generation: subscription.status.fetch(:generation))
    acting_membership = @school.school_memberships.find_by!(user: @admin)
    context = SchoolContext.from_membership(acting_membership)
    waiting = nil
    SchoolMembership.transaction do
      SchoolDirectory.new(context).revoke(@learner.id)
      waiting = in_thread { try_write(:rotate, issued.fetch(:generation)) }
      wait_until_blocked_or_done(waiting)
      assert waiting.alive?
    end
    assert_equal :unavailable, waiting.value
    assert_empty @learner.calendar_subscriptions.active
  end

  test "in-flight refresh is discarded when rotation or revocation commits" do
    issued = subscription.issue(generation: subscription.status.fetch(:generation))
    replacement = nil
    assert_refresh_denied_after(issued) do
      replacement = subscription.rotate(generation: issued.fetch(:generation))
    end

    assert_refresh_denied_after(replacement) do
      subscription.revoke(generation: replacement.fetch(:generation))
    end
  end

  test "in-flight refresh is discarded when deletion or disablement commits" do
    issued = subscription.issue(generation: subscription.status.fetch(:generation))
    assert_refresh_denied_after(issued) { @settings.update!(features: {}) }
    @settings.update!(features: { "calendar_subscriptions" => true })
    assert_refresh_denied_after(issued) { DataDeletionRequest.create!(user: @learner) }
  end

  test "in-flight refresh is discarded when cohort or school entitlement ends" do
    issued = subscription.issue(generation: subscription.status.fetch(:generation))
    assert_refresh_denied_after(issued) { @enrollment.update!(status: :dropped) }
    @enrollment.update!(status: :active)
    context = SchoolContext.from_membership(@school.school_memberships.find_by!(user: @admin))
    assert_refresh_denied_after(issued) { SchoolDirectory.new(context).revoke(@learner.id) }
  end

  test "in-flight refresh is discarded when the learner loses an individual deadline" do
    mod = @curriculum.modules.create!(name: "Assigned module", school_id: @school.id, total_days: 7)
    lesson = mod.lessons.create!(title: "Practice", release_day: 0, published: true)
    lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: mod)
    @cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1, submissions_close_at: 1.day.from_now)
    issued = subscription.issue(generation: subscription.status.fetch(:generation))

    assert_refresh_denied_after(issued, contains_event: true) { lesson.update_column(:published, false) }
  end

  test "in-flight teaching refresh is discarded when the holder loses the assignment" do
    @learner.update!(role: :instructor)
    @school.school_memberships.find_by!(user: @learner).update!(role: :instructor)
    assignment = @cohort.cohort_instructor_assignments.create!(user: @learner)
    mod = @curriculum.modules.create!(name: "Teaching week", school_id: @school.id, total_days: 7)
    @cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1, submissions_close_at: 1.day.from_now)
    management = CalendarSubscriptionManagement.new(user: @learner, school_id: @school.id, cohort_id: @cohort.id)
    issued = management.issue(generation: management.status.fetch(:generation))

    # Leave the token active to prove that the refresh independently checks the assignment.
    assert_refresh_denied_after(issued, contains_event: true) { assignment.delete }
  end

  private

  def subscription
    CalendarSubscriptionManagement.new(user: User.find(@learner.id), school_id: @school.id)
  end

  def competing_writes(action, generation)
    contenders = []
    @learner.with_lock do
      contenders = 2.times.map { in_thread { try_write(action, generation) } }
      contenders.each do |thread|
        wait_until_blocked_or_done(thread)
        assert thread.alive?
      end
    end
    results = contenders.map(&:value)
    assert_equal 1, results.count(:stale)
    results.find { |result| result.is_a?(Hash) }.tap { |result| assert result&.fetch(:url) }
  end

  def try_write(action, generation)
    subscription.public_send(action, generation: generation)
  rescue CalendarSubscriptionManagement::StaleGeneration
    :stale
  rescue CalendarSubscriptionManagement::Unavailable
    :unavailable
  end

  def assert_refresh_denied_after(issued, contains_event: false)
    started, resume = Queue.new, Queue.new
    serialize = CalendarIcalendar.method(:serialize)
    pause = lambda do |events|
      started << events.present?
      Timeout.timeout(10) { resume.pop }
      serialize.call(events)
    end
    CalendarIcalendar.stub(:serialize, pause) do
      worker = in_thread do
        client = open_session
        client.get(URI(issued.fetch(:url)).request_uri)
        [ client.response.status, client.response.body ]
      end
      begin
        assert_equal contains_event, Timeout.timeout(10) { started.pop }
        yield
      ensure
        resume << true
      end
      assert_equal [ 404, '{"error":"Not found"}' ], worker.value
    end
  end
end
