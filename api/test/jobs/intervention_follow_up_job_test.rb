require "test_helper"
require_relative "../support/query_counter"

class InterventionFollowUpJobTest < ActiveJob::TestCase
  include QueryCounter

  setup do
    @curriculum = Curriculum.create!(name: "Follow-up curriculum")
    @cohort = Cohort.create!(curriculum: @curriculum, name: "Follow-up cohort", start_date: Date.current, status: :active)
    @owner = User.create!(clerk_id: "follow_up_owner", email: "follow-up-owner@example.com", role: :instructor)
    @cohort.cohort_instructor_assignments.create!(user: @owner)
    @originals = [ WebPushNotificationService, ExpoPushNotificationService ].to_h { |service| [ service, service.method(:intervention_follow_ups) ] }
    @calls = []
    calls = @calls
    @originals.each_key do |service|
      service.define_singleton_method(:intervention_follow_ups) { |notifications| calls << [ service, notifications ] }
    end
    @intervention = build_follow_up("first")
  end

  teardown do
    @originals.each { |service, original| service.define_singleton_method(:intervention_follow_ups, original) }
  end

  test "redacts attendance follow-up pushes and preserves other follow-up copy" do
    attendance = build_follow_up("attendance", trigger_type: :attendance)
    attendance_title = "Follow-up due for #{attendance.enrollment.user.full_name}"
    inactivity_title = "Follow-up due for #{@intervention.enrollment.user.full_name}"

    InterventionFollowUpJob.perform_now

    expected = {
      attendance.id => [ @owner.id, "Attendance update", "Open the app to see the attendance follow-up." ],
      @intervention.id => [ @owner.id, inactivity_title, "Inactivity" ]
    }
    payloads = @calls.map do |provider, notices|
      [ provider, notices.to_h { |notice| [ notice.notifiable_id, notice.values_at(:user_id, :title, :body) ] } ]
    end
    assert_equal [ [ WebPushNotificationService, expected ], [ ExpoPushNotificationService, expected ] ], payloads
    assert_equal [ attendance_title, "Attendance" ], attendance.notifications.sole.values_at(:title, :body)
  end

  test "notifies an owner once for the current due date and excludes invalid owners" do
    InterventionFollowUpJob.perform_now
    notification = Notification.find_by!(notifiable: @intervention, user: @owner)
    assert_equal "intervention", notification.notification_type
    assert_equal "Follow-up due for #{@intervention.enrollment.user.full_name}", notification.title
    assert @intervention.reload.follow_up_notified_at
    assert_equal 2, @calls.size
    InterventionFollowUpJob.perform_now
    assert_equal 2, @calls.size
    @intervention.update!(next_follow_up_at: 2.hours.ago)
    @owner.update!(clerk_id: "pending_follow_up_owner")
    InterventionFollowUpJob.perform_now
    assert_nil @intervention.reload.follow_up_notified_at
    assert_equal 2, @calls.size
    @owner.update!(clerk_id: "follow_up_owner")
    @cohort.cohort_instructor_assignments.destroy_all
    InterventionFollowUpJob.perform_now
    assert_nil @intervention.reload.follow_up_notified_at
    @cohort.cohort_instructor_assignments.create!(user: @owner)
    InterventionFollowUpJob.perform_now
    assert @intervention.reload.follow_up_notified_at
    assert_equal 4, @calls.size
  end

  test "a settlement timeout rolls back the claim and the retry sends" do
    with_activated_follow_up do |school|
      original = LegacyPushSettlement.method(:run)
      LegacyPushSettlement.define_singleton_method(:run) { |*, **| raise ActiveRecord::QueryCanceled }
      begin
        assert_raises(ActiveRecord::QueryCanceled) { InterventionFollowUpJob.perform_now(school_id: school.id) }
      ensure
        LegacyPushSettlement.define_singleton_method(:run, original)
      end
      assert_nil @intervention.reload.follow_up_notified_at
      assert_empty @intervention.notifications
      assert_empty @calls

      InterventionFollowUpJob.perform_now(school_id: school.id)
      assert @intervention.reload.follow_up_notified_at
      assert_equal 2, @calls.size
    end
  end

  test "a dual-school owner receives the first activated follow-up on a legacy row" do
    notice = @intervention.notifications.create!(user: @owner, notification_type: :intervention,
      title: "Legacy follow-up", path: "/admin/interventions/#{@intervention.id}")
    with_activated_follow_up do |school|
      other = School.create!(slug: "actualize", name: "Actualize", time_zone: "UTC")
      @owner.school_memberships.create!(school: other, role: :instructor, state: :active)

      InterventionFollowUpJob.perform_now(school_id: school.id)

      assert_equal [ notice.id ], @intervention.notifications.ids
      assert_equal [ school.id, nil ], notice.reload.values_at(:school_id, :legacy_push_retirement_reason)
      assert_equal [ [ notice.id ], [ notice.id ] ], @calls.map { |_, notices| notices.map(&:id) }
    end
  end

  test "the first due follow-up reopens a retired assignment notice without an intervention edit" do
    with_activated_follow_up do |school|
      notice = @intervention.notifications.create!(user: @owner, notification_type: :intervention,
        title: "Legacy assignment", path: "/admin/interventions/#{@intervention.id}")
      assigned_at = @intervention.next_follow_up_at - 1.hour
      Notification.where(id: notice.id).update_all(updated_at: assigned_at, legacy_push_retirement_reason: "ambiguous_recipient")
      Intervention.where(id: @intervention.id).update_all(updated_at: assigned_at)

      InterventionFollowUpJob.perform_now(school_id: school.id)

      assert_equal [ school.id, nil ], notice.reload.values_at(:school_id, :legacy_push_retirement_reason)
      assert_equal "ambiguous_recipient", notice.legacy_push_retirement_audit.fetch("reason")
      assert_equal [ [ notice.id ], [ notice.id ] ], @calls.map { |_, notices| notices.map(&:id) }
    end
  end

  test "an unrelated edit does not reopen the same retired occurrence but rescheduling does" do
    with_activated_follow_up do |school|
      notice = @intervention.notifications.create!(user: @owner, notification_type: :intervention,
        title: "Legacy follow-up", path: "/admin/interventions/#{@intervention.id}")
      Notification.where(id: notice.id).update_all(legacy_push_retirement_reason: "ambiguous_recipient")
      travel 1.minute do
        @intervention.update!(action_summary: "Updated independently")
        InterventionFollowUpJob.perform_now(school_id: school.id)
      end
      assert_empty @calls
      assert_equal "ambiguous_recipient", notice.reload.legacy_push_retirement_reason

      travel 3.minutes do
        @intervention.reload.update!(next_follow_up_at: 1.minute.ago)
        InterventionFollowUpJob.perform_now(school_id: school.id)
      end
      assert_nil notice.reload.legacy_push_retirement_reason
      assert_equal "ambiguous_recipient", notice.legacy_push_retirement_audit.fetch("reason")
      assert_equal [ [ notice.id ], [ notice.id ] ], @calls.map { |_, notices| notices.map(&:id) }
    end
  end

  test "an activated tick leaves a notice scoped to a different school untouched" do
    with_activated_follow_up do |school|
      other = School.create!(slug: "actualize", name: "Actualize", time_zone: "UTC")
      @owner.school_memberships.create!(school: other, role: :instructor, state: :active)
      notice = @intervention.notifications.create!(user: @owner, school_id: other.id,
        notification_type: :intervention, title: "Other-school notice", path: "/admin/interventions/#{@intervention.id}")
      before = notice.attributes

      InterventionFollowUpJob.perform_now(school_id: school.id)

      assert_empty @calls
      assert_equal before, notice.reload.attributes
    end
  end

  test "an outer rollback discards a claimed activated follow-up without sending" do
    with_activated_follow_up do |school|
      Intervention.transaction(requires_new: true) do
        InterventionFollowUpJob.perform_now(school_id: school.id)
        assert @intervention.reload.follow_up_notified_at
        assert_empty @calls
        raise ActiveRecord::Rollback
      end
      assert_nil @intervention.reload.follow_up_notified_at
      assert_empty @intervention.notifications
      assert_empty @calls
    end
  end

  test "provider failure attempts the other provider but never repeats uncertain pushes" do
    attempts = 0
    WebPushNotificationService.define_singleton_method(:intervention_follow_ups) do |*|
      attempts += 1
      raise "accepted before connection lost"
    end
    assert_raises(RuntimeError) { InterventionFollowUpJob.perform_now }
    assert_equal 1, @calls.size, "Expo still runs after web push fails"
    InterventionFollowUpJob.perform_now
    assert_equal 1, attempts
    assert_equal 1, @calls.size
    assert @intervention.reload.follow_up_notified_at
  end

  test "follow-up planning, claims and provider preparation use flat SQL queries" do
    @originals.each { |service, original| service.define_singleton_method(:intervention_follow_ups, original) }
    configured = WebPushNotificationService.method(:configured?)
    WebPushNotificationService.define_singleton_method(:configured?) { true }
    # Real provider preparation, no subscriptions or tokens, hence no HTTP.
    InterventionFollowUpJob.perform_now
    @intervention.update_columns(follow_up_notified_at: nil)
    small = capture_queries { InterventionFollowUpJob.perform_now }
    9.times do |index|
      owner = User.create!(clerk_id: "follow_up_growth_owner#{index}", email: "follow-up-growth-owner#{index}@example.test", role: :instructor)
      @cohort.cohort_instructor_assignments.create!(user: owner)
      build_follow_up("growth#{index}", owner: owner)
    end
    Intervention.update_all(follow_up_notified_at: nil)
    large = capture_queries { InterventionFollowUpJob.perform_now }
    assert_equal 10, Notification.where(notifiable_type: "Intervention").count
    assert_equal small.size, large.size, "1 follow-up: #{small.size}; 10: #{large.size}\n#{large.join("\n")}"
  ensure
    WebPushNotificationService.define_singleton_method(:configured?, configured) if configured
  end

  private

  def with_activated_follow_up
    previous = ENV["ACTIVE_SCHOOL_SLUGS"]
    school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "UTC")
    @owner.school_memberships.find_or_initialize_by(school:).update!(role: :instructor, state: :active)
    @intervention.enrollment.user.school_memberships.find_or_initialize_by(school:).update!(role: :student, state: :active)
    Curriculum.where(id: @curriculum.id).update_all(school_id: school.id)
    Cohort.where(id: @cohort.id).update_all(school_id: school.id)
    CohortInstructorAssignment.where(cohort_id: @cohort.id).update_all(school_id: school.id)
    Enrollment.where(id: @intervention.enrollment_id).update_all(school_id: school.id, curriculum_id: @curriculum.id)
    Intervention.where(id: @intervention.id).update_all(school_id: school.id)
    @intervention.reload
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    yield school
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous
  end

  def build_follow_up(name, owner: @owner, trigger_type: :inactivity)
    user = User.create!(clerk_id: "follow_up_#{name}", email: "follow-up-#{name}@example.test", role: :student)
    enrollment = Enrollment.create!(user: user, cohort: @cohort)
    Intervention.create!(enrollment: enrollment, trigger_type: trigger_type, severity: :normal, status: :contacted,
      evidence_snapshot: {}, owner: owner, created_by: owner, next_follow_up_at: 1.hour.ago)
  end
end
