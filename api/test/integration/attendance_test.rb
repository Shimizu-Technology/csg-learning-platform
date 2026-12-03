require "test_helper"
require "csv"
require_relative "../support/lock_wait_helpers"
require_relative "../support/query_counter"

class AttendanceTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include QueryCounter

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,attendance-test"
    @school = School.create!(slug: "attendance-test", name: "Attendance Test", time_zone: "America/Chicago")
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: "CSG", time_zone: School::CSG_TIME_ZONE)
    @cohort = cohort_for(@school)
    @admin = person("admin", :admin)
    @second_admin = person("second-admin", :admin)
    @instructor = person("instructor", :instructor)
    @second_instructor = person("second-instructor", :instructor)
    @unassigned = person("unassigned", :instructor)
    @learner = person("learner", :student)
    @other_learner = person("other-learner", :student)
    @observer = person("observer", :observer)
    @foreign_observer = person("foreign-observer", :observer, school: @csg)
    @paused_observer = person("paused-observer", :observer)
    @school.school_memberships.find_by!(user: @paused_observer).paused!
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    @cohort.cohort_instructor_assignments.create!(user: @second_instructor)
    @cohort.update!(support_instructor: @second_instructor)
    @enrollment = @cohort.enrollments.create!(user: @learner, enrolled_at: 30.days.ago)
    @other_enrollment = @cohort.enrollments.create!(user: @other_learner, enrolled_at: 25.days.ago)
    @setting = SchoolSetting.create!(school_id: @school.id, features: { "attendance" => true, "grade_progress_csv" => true })
    @original_verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |token| { "sub" => token, "iss" => "https://test.clerk.invalid" } }
  end

  teardown do
    ClerkAuth.define_singleton_method(:verify, @original_verify) if @original_verify
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
  end

  test "takes and edits an entire live class roster and audits each saved mark" do
    event = class_at(2.days.ago)
    @other_enrollment.update!(enrolled_at: 1.day.ago)
    get session_path(event), headers: headers(@instructor)
    assert_response :success
    assert_equal [ [ @enrollment.id, "present" ] ], body.fetch("roster").map { |row| row.values_at("enrollment_id", "status") }
    assert_equal false, body["recorded"]

    put_marks(event, "late", actor: @instructor, note: "Arrived after the start")
    assert_response :success
    record = AttendanceRecord.find_by!(office_hour_id: event.id)
    assert_equal [ "late", "Arrived after the start", @instructor.id ], [ record.status, record.note, record.marked_by_id ]

    put_marks(event, "excused")
    assert_response :success
    assert_equal "excused", record.reload.status
    events = SchoolAuditEvent.where(subject_type: "AttendanceRecord", subject_id: record.id).order(:id)
    assert_equal %w[attendance.recorded attendance.changed], events.pluck(:action)
    assert_equal [ nil, "late" ], events.first.changeset["status"]
    assert_equal [ "late", "excused" ], events.last.changeset["status"]
    assert_equal @cohort.id, events.last.details["cohort"]
    assert_equal event.starts_at.iso8601, events.last.details["occurrence"]
    refute_includes events.first.changeset.to_json, "Arrived after the start"
  end

  test "edits audit only changed marks and hide revoked learners from the unrecorded roster" do
    event = class_at(2.days.ago)
    put_marks(event, "present")
    assert_response :success
    assert_difference("SchoolAuditEvent.where(action: 'attendance.changed').count", 1) do
      rows = [
        { enrollment_id: @enrollment.id, status: "present", note: "Documented late arrival" },
        { enrollment_id: @other_enrollment.id, status: "present" }
      ]
      put_rows(event, rows, actor: @instructor)
      assert_response :success
    end
    change = SchoolAuditEvent.where(action: "attendance.changed").sole
    assert_equal({ "note" => [ nil, SchoolAuditLedger::REDACTED ] }, change.changeset)

    @school.school_memberships.find_by!(user: @other_learner).revoked!
    get session_path(class_at(1.day.ago)), headers: headers(@instructor)
    assert_response :success
    assert_equal [ @enrollment.id ], body.fetch("roster").pluck("enrollment_id")
  end

  test "the schedule row retains an attendance entry after class ends" do
    event = class_at(2.days.ago)
    get "/api/v1/cohorts/#{@cohort.id}/office_hours", headers: headers(@instructor)
    assert_response :success
    row = body.fetch("office_hours").find { |item| item["id"] == event.id }
    assert_empty row.fetch("occurrences")
    assert_equal event.starts_at.utc.iso8601(6), row.dig("attendance_occurrence", "starts_at")

    get "/api/v1/cohorts/#{@cohort.id}/office_hours", headers: headers(@learner)
    assert_response :success
    refute body.fetch("office_hours").sole.key?("attendance_occurrence")
  end

  test "office hours batch the recorded state for the selected attendance occurrences" do
    start = 2.days.ago.in_time_zone("America/Chicago").change(hour: 12)
    recorded = class_at(start)
    weekly = class_at(start - 1.week, recurrence: :weekly)
    put_marks(recorded, "present")
    assert_response :success
    put_marks(weekly, "late")
    assert_response :success

    path = "/api/v1/cohorts/#{@cohort.id}/office_hours"
    queries = capture_queries { get path, headers: headers(@instructor) }
    assert_response :success
    occurrences = body.fetch("office_hours").to_h { |row| [ row.fetch("id"), row.fetch("attendance_occurrence") ] }
    assert_equal [ start.utc.iso8601(6), true ], occurrences.fetch(recorded.id).values_at("starts_at", "recorded")
    assert_equal [ start.utc.iso8601(6), false ], occurrences.fetch(weekly.id).values_at("starts_at", "recorded")
    attendance_queries = queries.grep(/SELECT .*FROM "attendance_records"/)
    assert_equal 1, attendance_queries.size
    assert_match(/"school_id".*"cohort_id".*GROUP BY/, attendance_queries.first)
  end

  test "historical rosters use the enrollment status at class time" do
    earlier = class_at(4.days.ago)
    later = class_at(2.days.ago)
    travel_to(3.days.ago) { @enrollment.update!(status: :dropped) }

    get session_path(earlier), headers: headers(@instructor)
    assert_response :success
    assert_includes body.fetch("roster").pluck("enrollment_id"), @enrollment.id
    get session_path(later), headers: headers(@instructor)
    assert_response :success
    refute_includes body.fetch("roster").pluck("enrollment_id"), @enrollment.id
  end

  test "historical rosters include learners active before a drop while attendance was off" do
    event = class_at(5.days.ago)
    @setting.update!(features: @setting.features.merge("attendance" => false))
    travel_to(4.days.ago) { @enrollment.update!(status: :dropped) }
    @setting.update!(features: @setting.features.merge("attendance" => true))
    travel_to(3.days.ago) { @enrollment.update!(status: :active) }

    get session_path(event), headers: headers(@instructor)
    assert_response :success
    assert_includes body.fetch("roster").pluck("enrollment_id"), @enrollment.id
  end

  test "rejects a stale attendance form with the same roster and accepts edits after reload" do
    event = class_at(2.days.ago)
    path = session_path(event)
    get path, headers: headers(@instructor)
    revision = body["revision"]
    rows = [ { enrollment_id: @enrollment.id, status: "absent" },
      { enrollment_id: @other_enrollment.id, status: "present" } ]
    put path, headers: headers(@instructor), params: { records: rows, revision: revision }, as: :json
    assert_response :success

    stale_rows = [ rows.first.merge(status: "present"), rows.last.merge(status: "late") ]
    assert_no_difference "SchoolAuditEvent.count" do
      put path, headers: headers(@second_instructor), params: { records: stale_rows, revision: revision }, as: :json
      assert_response :conflict
      assert_match(/Attendance changed/, body.fetch("error"))
    end
    get path, headers: headers(@second_instructor)
    fresh_revision = body.fetch("revision")
    refute_equal revision, fresh_revision
    put path, headers: headers(@second_instructor), params: { records: [ rows.first, stale_rows.last ], revision: fresh_revision }, as: :json
    assert_response :success
    assert_equal %w[absent late], AttendanceRecord.where(office_hour: event).order(:enrollment_id).pluck(:status)
  end

  test "rejects impossible dates for attendance sessions and history cursors" do
    travel_to(Time.utc(2026, 3, 4, 16)) do
      event = class_at(Time.utc(2026, 3, 2, 16))
      invalid = CGI.escape("2026-02-30T16:00:00Z")
      get cohort_path("sessions/#{event.id}/#{invalid}"), headers: headers(@instructor)
      assert_response :not_found
      get cohort_path("schedule"), headers: headers(@instructor), params: { before: "2026-02-30T16:00:00Z" }
      assert_response :unprocessable_entity
    end
  end

  test "schedule selects the latest weekly occurrence at or before the attendance window" do
    start = 2.days.ago.change(usec: 0)
    event = class_at(start - 1.week, recurrence: :weekly)
    path = "/api/v1/cohorts/#{@cohort.id}/office_hours"

    travel_to(start - 15.minutes - 0.5.seconds, with_usec: true) do
      get path, headers: headers(@instructor)
      assert_equal event.starts_at.utc.iso8601(6), body.fetch("office_hours").sole.dig("attendance_occurrence", "starts_at")
    end
    travel_to(start - 15.minutes) do
      get path, headers: headers(@instructor)
      assert_equal start.utc.iso8601(6), body.fetch("office_hours").sole.dig("attendance_occurrence", "starts_at")
    end
  end

  test "attendance history paginates older recorded sessions after a full tie of inactive classes" do
    start = 2.days.ago.change(usec: 0)
    tied = Array.new(AttendanceSchedule::PAGE_SIZE + 1) { class_at(start) }
    older = class_at(start - 1.day)
    (tied + [ older ]).each do |event|
      AttendanceRecord.create!(office_hour: event, occurrence_starts_at: event.starts_at, school: @school, cohort: @cohort,
        enrollment: @enrollment, user: @learner, status: :present, marked_by: @admin)
      event.update!(active: false)
    end
    get cohort_path("schedule"), headers: headers(@instructor)
    assert_response :success
    assert_equal tied.map(&:id).sort, body.fetch("occurrences").pluck("office_hour_id").sort
    assert_equal start.utc.iso8601(6), body.fetch("before")
    get cohort_path("schedule"), headers: headers(@instructor), params: { before: body.fetch("before") }
    assert_response :success
    assert_equal [ older.id ], body.fetch("occurrences").pluck("office_hour_id")
    assert_nil body.fetch("before")
  end

  test "later rosters include a learner reactivated while attendance was off" do
    travel_to(4.days.ago) { @enrollment.update!(status: :dropped) }
    @setting.update!(features: @setting.features.merge("attendance" => false))
    travel_to(3.days.ago) { @enrollment.update!(status: :active) }
    @setting.update!(features: @setting.features.merge("attendance" => true))

    get session_path(class_at(2.days.ago)), headers: headers(@instructor)
    assert_response :success
    assert_includes body.fetch("roster").pluck("enrollment_id"), @enrollment.id
  end

  test "later rosters exclude a learner dropped while attendance was off" do
    @setting.update!(features: @setting.features.merge("attendance" => false))
    travel_to(5.days.ago) { @enrollment.update!(status: :dropped) }
    @setting.update!(features: @setting.features.merge("attendance" => true))
    travel_to(4.days.ago) { @enrollment.update!(status: :active) }
    @setting.update!(features: @setting.features.merge("attendance" => false))
    travel_to(3.days.ago) { @enrollment.update!(status: :dropped) }
    @setting.update!(features: @setting.features.merge("attendance" => true))

    get session_path(class_at(2.days.ago)), headers: headers(@instructor)
    assert_response :success
    refute_includes body.fetch("roster").pluck("enrollment_id"), @enrollment.id
  end

  test "staff actions require a cohort instructor or admin and observers can only read" do
    event = class_at(2.days.ago)
    [ @learner, @observer, @unassigned ].each do |user|
      get session_path(event), headers: headers(user)
      assert_response :forbidden
      put_marks(event, "absent", actor: user)
      assert_response :forbidden
      get cohort_path("summary"), headers: headers(user)
      assert_response :forbidden
    end

    assert_no_difference("AttendanceRecord.count") do
      put session_path(event), headers: headers(@admin), params: { records: [] }, as: :json
      assert_response :conflict
      put_marks(event, "absent", note: "a" * 281)
      assert_response :unprocessable_entity
      put session_path(event, starts_at: event.starts_at - 1.hour), headers: headers(@admin), params: { records: [] }, as: :json
      assert_response :not_found
      get session_path(class_at(2.days.ago, kind: :office_hours)), headers: headers(@instructor)
      assert_response :not_found
    end

    put_marks(event, "absent")
    assert_response :success
    get cohort_path("summary"), headers: headers(@instructor)
    assert_response :success
    get cohort_path("learners/#{@enrollment.id}"), headers: headers(@admin)
    assert_response :success
    get observer_path("summary"), headers: headers(@observer)
    assert_response :success
    assert_equal 1, body.fetch("learners").find { |row| row["enrollment_id"] == @enrollment.id }.fetch("absences")
    assert_difference("SchoolAccessAudit.where(export_kind: 'attendance_learner').count", 1) do
      get observer_path("learners/#{@enrollment.id}"), headers: headers(@observer)
      assert_response :success
    end
    assert_equal [ "absent" ], body.fetch("history").pluck("status")
    refute body.fetch("history").first.key?("note")
    get observer_path("learners/#{@enrollment.id}"), headers: headers(@learner)
    assert_response :forbidden
  end

  test "counting ignores untaken sessions and excludes lates by default, with opt-in conversion" do
    %w[absent late late late excused present].each_with_index do |status, index|
      put_marks(class_at((index + 1).days.ago), status)
      assert_response :success
    end
    class_at(9.days.ago)
    get me_path, headers: headers(@learner)
    assert_response :success
    assert_equal [ 1, 3, 1, 6 ], body.fetch("summary").values_at("absences", "lates", "excused", "attendance_sessions_taken")
    assert_not body["summary"].key?("absence_threshold")
    get me_path, headers: headers(@other_learner)
    assert_equal 0, body.dig("summary", "absences")
    get me_path, headers: headers(@admin)
    assert_response :forbidden

    @cohort.update!(settings: { "attendance_lates_per_absence" => 2, "attendance_absence_threshold" => 2 })
    get me_path, headers: headers(@learner)
    assert_response :success
    assert_equal [ 2, 2, true ], body.fetch("summary").values_at("absences", "absence_threshold", "at_or_over_attendance_threshold")
  end

  test "escalates once, updates evidence, renotifies owner once when urgent, and opens a new case after resolution" do
    mark_absences(2.days.ago, 3.days.ago)
    assert_empty cases
    mark_absences(4.days.ago)
    intervention = cases.sole
    assert_equal @second_instructor, intervention.owner
    assert intervention.severity_normal?
    assert_equal 3, intervention.evidence_snapshot.fetch("absences")
    assert_equal 3, intervention.evidence_snapshot.fetch("missed_session_dates").length
    assert_equal [ @admin.id, @second_admin.id, @instructor.id, @second_instructor.id ].sort, intervention.notifications.pluck(:user_id).sort

    get "/api/v1/notifications", headers: headers(@instructor)
    assert_response :success
    assert_equal [ intervention.id ], body.fetch("notifications").map { |notice| notice.dig("notifiable", "id") }

    intervention.notifications.update_all(read_at: 1.minute.ago)
    mark_absences(5.days.ago)
    assert_equal 1, cases.count
    assert_equal 4, intervention.reload.evidence_snapshot["absences"]
    assert_empty intervention.notifications.unread
    fifth = class_at(6.days.ago)
    put_marks(fifth, "absent")
    assert_response :success
    assert intervention.reload.severity_urgent?
    assert_equal [ @second_instructor.id ], intervention.notifications.unread.pluck(:user_id)
    intervention.notifications.update_all(read_at: 1.minute.ago)
    mark_absences(7.days.ago)
    put_marks(fifth, "present")
    assert_response :success
    put_marks(fifth, "absent")
    assert_response :success
    assert_empty intervention.notifications.unread
    assert_equal 1, cases.count

    intervention.update!(status: :resolved, outcome: :support_resolved)
    put_marks(fifth, "absent")
    assert_response :success
    assert_equal 1, cases.count
    mark_absences(8.days.ago)
    assert_equal 2, cases.count
    assert cases.active.sole.severity_urgent?
    assert_equal 0, Notification.intervention.where(user: @learner).count
  end

  test "school observer opt-in adds a read-only school-scoped notice and the urgent update reuses it" do
    @setting.update!(features: @setting.features.merge("attendance_notify_observers" => true))
    @cohort.update!(support_instructor: nil)
    @cohort.cohort_instructor_assignments.destroy_all
    mark_absences(2.days.ago, 3.days.ago, 4.days.ago)
    intervention = cases.sole
    assert_equal @admin, intervention.owner
    notice = intervention.notifications.find_by!(user: @observer)
    assert_equal "/cohorts/#{@cohort.id}/attendance/learners/#{@enrollment.id}", notice.path
    assert_empty intervention.notifications.where(user: [ @learner, @paused_observer, @foreign_observer ])
    assert_equal [ @admin.id, @second_admin.id, @observer.id ].sort, intervention.notifications.pluck(:user_id).sort

    endpoint = "/api/v1/observer/attendance/notifications"
    get endpoint, headers: headers(@observer)
    assert_response :success
    assert_equal [ notice.path ], body.fetch("notifications").pluck("path")
    patch "/api/v1/notifications/#{notice.id}/read", headers: headers(@observer)
    assert_response :forbidden
    intervention.notifications.update_all(read_at: 1.minute.ago)
    mark_absences(5.days.ago)
    assert_empty intervention.notifications.unread
    mark_absences(6.days.ago)
    assert_equal notice.id, intervention.notifications.find_by!(user: @observer).id
    assert_equal [ @admin.id, @observer.id ].sort, intervention.notifications.unread.pluck(:user_id).sort
    assert_match(/Urgent/, notice.reload.title)
    @setting.update!(features: @setting.features.merge("attendance_notify_observers" => false))
    get endpoint, headers: headers(@observer)
    assert_response :success
    assert_empty body.fetch("notifications")
  end

  test "urgent attendance updates send redacted pushes to current instructors and admins if the owner lost cohort access" do
    mark_absences(2.days.ago, 3.days.ago, 4.days.ago, 5.days.ago)
    intervention = cases.sole
    assert_equal @second_instructor, intervention.owner
    stale_notice = intervention.notifications.find_by!(user: @second_instructor)
    intervention.notifications.update_all(read_at: 1.minute.ago)
    @cohort.update!(support_instructor: nil)
    @cohort.cohort_instructor_assignments.find_by!(user: @second_instructor).destroy!

    fallback_notices = intervention.notifications.unread
    fallback_push_args = ->(args) do
      type, id, notice_ids = args
      type == "Intervention" && id == intervention.id && notice_ids.sort == fallback_notices.ids.sort
    end
    assert_enqueued_with(job: PushNotificationJob, args: fallback_push_args) do
      mark_absences(6.days.ago)
    end
    assert intervention.reload.severity_urgent?
    recipient_ids = [ @admin.id, @second_admin.id, @instructor.id ].sort
    assert_equal recipient_ids, fallback_notices.pluck(:user_id).sort
    assert_equal 1, cases.count

    # Include the old queued notice so delivery must recheck the former owner's access.
    deliveries = attendance_push_deliveries(intervention, fallback_notices.ids + [ stale_notice.id ])
    expected = recipient_ids.map { |id| [ id, "Attendance update", "Open the app to see the attendance follow-up." ] }
    assert_equal({ WebPushNotificationService => expected, ExpoPushNotificationService => expected }, deliveries)
  end

  test "attendance escalations keep names and counts out of push copy while preserving the in-app notice" do
    @setting.update!(features: @setting.features.merge("attendance_notify_observers" => true))
    mark_absences(2.days.ago, 3.days.ago, 4.days.ago)
    intervention = cases.sole
    owner_notice = intervention.notifications.find_by!(user: @second_instructor)
    observer_notice = intervention.notifications.find_by!(user: @observer)
    deliveries = attendance_push_deliveries(intervention, [ owner_notice.id, observer_notice.id ])
    expected = [ [ @second_instructor.id, "Attendance update", "Open the app to see the attendance follow-up." ] ]
    assert_equal({ WebPushNotificationService => expected, ExpoPushNotificationService => expected }, deliveries)
    [ owner_notice, observer_notice ].each do |notice|
      assert_includes notice.reload.title, @learner.full_name
      assert_equal "3 missed classes", notice.body
    end
  end

  test "observer notifications are disabled when every accessible cohort has attendance off" do
    @setting.update!(features: @setting.features.merge("attendance_notify_observers" => true))
    @cohort.update!(settings: { "features" => { "attendance" => false } })
    cohort_for(@school, delivery: "self_paced")

    get "/api/v1/observer/attendance/notifications", headers: headers(@observer)
    assert_response :forbidden
    assert_equal "feature_disabled", body.fetch("code")
  end

  test "accepts the first weekly occurrence when the scheduled start has fractional seconds" do
    event = class_at(2.days.ago, recurrence: :weekly)
    event.update!(starts_at: event.starts_at.change(usec: 500_000))
    occurrence = event.upcoming_occurrences(limit: 1, from: event.starts_at - 1.minute).sole.fetch(:starts_at)

    get session_path(event, starts_at: occurrence), headers: headers(@instructor)
    assert_response :success
    put_marks(event, "absent", starts_at: occurrence)
    assert_response :success
    assert_equal occurrence, AttendanceRecord.find_by!(office_hour_id: event.id, enrollment_id: @enrollment.id).occurrence_starts_at
  end

  test "weekly 23:30 Central occurrence is UTC in storage and keeps its class date" do
    zone = Time.find_zone!("America/Chicago")
    date = zone.today - 9.days
    first = zone.local(date.year, date.month, date.day, 23, 30)
    event = class_at(first, recurrence: :weekly)
    class_date = date + 7.days
    occurrence = zone.local(class_date.year, class_date.month, class_date.day, 23, 30)
    put_marks(event, "absent", starts_at: occurrence)
    assert_response :success
    assert_equal class_date.iso8601, body.dig("session", "class_date")
    record = AttendanceRecord.find_by!(office_hour_id: event.id, enrollment_id: @enrollment.id)
    assert_equal occurrence.utc, record.occurrence_starts_at
    assert_equal class_date + 1.day, record.occurrence_starts_at.utc.to_date
    get me_path, headers: headers(@learner)
    assert_equal class_date.iso8601, body.fetch("history").sole["class_date"]

    get cohort_path("schedule"), headers: headers(@instructor)
    assert_response :success
    assert_equal [ [ class_date.iso8601, true ], [ date.iso8601, false ] ],
      body.fetch("occurrences").map { |row| row.values_at("class_date", "recorded") }
  end

  test "pending learners use the school-safe name on attendance rosters and notices" do
    @learner.update!(first_name: "Private", last_name: "Learner")
    @school.school_memberships.find_by!(user: @learner).pending!
    @setting.update!(features: @setting.features.merge("attendance_notify_observers" => true, "attendance_absence_threshold" => 1))
    event = class_at(2.days.ago)
    get session_path(event), headers: headers(@instructor)
    assert_response :success
    assert_equal "learner", body.fetch("roster").find { |row| row["enrollment_id"] == @enrollment.id }.fetch("full_name")
    put_marks(event, "absent")
    assert_response :success
    notice = cases.sole.notifications.find_by!(user: @observer)
    assert_match(/for learner$/, notice.title)
    get observer_path("learners/#{@enrollment.id}"), headers: headers(@observer)
    assert_response :success
    assert_equal "learner", body["full_name"]
  end

  test "an escalation flag reaches the staff cohort roster, grading review and learner record" do
    @cohort.update!(settings: { "attendance_absence_threshold" => 1 })
    mod = @cohort.curriculum.modules.create!(name: "Synthetic Module", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = mod.all_lessons.create!(title: "Synthetic Lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Synthetic Exercise", body: "Practice",
      submission_type: :text_submission)
    submission = Submission.create!(user: @learner, enrollment: @enrollment, content_block: block, text: "Synthetic work")
    put_marks(class_at(2.days.ago), "absent")
    assert_response :success
    get "/api/v1/cohorts/#{@cohort.id}", headers: headers(@instructor)
    assert_response :success
    assert_equal 1, body.dig("cohort", "students").find { |row| row["enrollment_id"] == @enrollment.id }.dig("attendance", "absences")
    get "/api/v1/submissions/#{submission.id}", headers: headers(@instructor)
    assert_response :success
    assert_equal 1, body.dig("submission", "attendance", "absences")
    get "/api/v1/progress/student/#{@learner.id}?cohort_id=#{@cohort.id}", headers: headers(@instructor)
    assert_response :success
    assert_equal 1, body.dig("attendance", "absences")
  end

  test "staff Today includes live sessions only inside its attendance window" do
    travel_to Time.current.change(usec: 0) do
      eligible = [ class_at(14.days.ago), class_at(15.minutes.from_now) ]
      class_at(14.days.ago - 1.minute)
      class_at(16.minutes.from_now)
      class_at(2.hours.ago, kind: :office_hours)
      get "/api/v1/dashboard", headers: headers(@instructor)
      assert_response :success
      assert_equal eligible.map(&:id).reverse, body.dig("dashboard", "today", "attendance_sessions").pluck("office_hour_id")
      @cohort.update!(settings: { "features" => { "attendance" => false } })
      get "/api/v1/dashboard", headers: headers(@instructor)
      assert_response :success
      refute body.dig("dashboard", "today").key?("attendance_sessions")
    end
  end

  test "staff Today batches recorded status by exact class occurrence" do
    event = class_at(9.days.ago, recurrence: :weekly)
    put_marks(event, "present")
    assert_response :success
    one_off = class_at(1.day.ago)
    one_off.update!(starts_at: one_off.starts_at.change(usec: 123_456))
    put_marks(one_off, "present")
    assert_response :success

    queries = capture_queries do
      get "/api/v1/dashboard", headers: headers(@instructor)
    end
    assert_response :success
    rows = body.dig("dashboard", "today", "attendance_sessions")
    assert_equal [ [ one_off.id, true ], [ event.id, false ], [ event.id, true ] ], rows.map { |row| row.values_at("office_hour_id", "recorded") }
    assert_equal one_off.starts_at.utc.iso8601(6), rows.first.fetch("starts_at")
    attendance_queries = queries.grep(/FROM "attendance_records"/)
    assert_equal 1, attendance_queries.size
    predicate = attendance_queries.sole[/\bWHERE\b(.+?)\bGROUP BY\b/m, 1]
    assert_match(/"attendance_records"\."school_id"\s*(?:=|IN\b)/, predicate)
    assert_match(/"attendance_records"\."cohort_id"\s*(?:=|IN\b)/, predicate)
  end

  test "staff Today ignores marks from the original cohort of a previously moved live class" do
    other_cohort = cohort_for(@school)
    event = class_at(2.days.ago)
    put_marks(event, "present")
    assert_response :success
    original_session = class_at(1.day.ago)
    event.update_column(:cohort_id, other_cohort.id) # Simulate a move before the model guard existed.

    get "/api/v1/dashboard", headers: headers(@admin)

    assert_response :success
    rows = body.dig("dashboard", "today", "attendance_sessions")
    assert_equal [ [ @cohort.id, original_session.id, false ], [ other_cohort.id, event.id, false ] ],
      rows.map { |row| row.values_at("cohort_id", "office_hour_id", "recorded") }
  end

  test "model rejects another school's live class and database ties the learner to the enrollment" do
    foreign = cohort_for(@csg)
    event = class_at(2.days.ago)
    mark = { school_id: @school.id, cohort_id: @cohort.id, enrollment_id: @enrollment.id,
      user_id: @enrollment.user_id, office_hour_id: event.id, marked_by_id: @admin.id,
      occurrence_starts_at: event.starts_at, status: :present }
    assert AttendanceRecord.new(mark).valid?
    record = AttendanceRecord.new(mark.merge(school_id: foreign.school_id, cohort_id: foreign.id))
    refute record.valid?
    assert record.errors[:office_hour].any?
    assert_raises ActiveRecord::InvalidForeignKey do
      AttendanceRecord.transaction(requires_new: true) do
        AttendanceRecord.insert_all!([ mark.merge(user_id: @other_learner.id) ])
      end
    end
  end

  test "cannot read or write another school's attendance" do
    foreign = cohort_for(@csg)
    foreign_admin = person("foreign-admin", :admin, school: @csg)
    get cohort_path("summary"), headers: headers(foreign_admin, school: @csg)
    assert_response :not_found
    get "/api/v1/observer/cohorts/#{foreign.id}/attendance/summary", headers: headers(@observer)
    assert_response :not_found
    event = class_at(2.days.ago)
    assert_no_difference("AttendanceRecord.count") do
      put_marks(event, "absent", actor: foreign_admin, school: @csg)
      assert_response :not_found
      put session_path(event, cohort: foreign), headers: headers(@admin), params: { records: [] }, as: :json
      assert_response :not_found
    end
  end

  test "rejects attendance IDs from another cohort in the same school" do
    event = class_at(2.days.ago)
    other_cohort = cohort_for(@school)
    other_event = class_at(event.starts_at, cohort: other_cohort)
    other_enrollment = other_cohort.enrollments.create!(user: @learner, enrolled_at: 5.days.ago)

    get session_path(other_event), headers: headers(@admin)
    assert_response :not_found
    get cohort_path("learners/#{other_enrollment.id}"), headers: headers(@admin)
    assert_response :not_found
    get observer_path("learners/#{other_enrollment.id}"), headers: headers(@observer)
    assert_response :not_found

    rows = [ { enrollment_id: @enrollment.id, status: "absent" },
      { enrollment_id: @other_enrollment.id, status: "present" } ]
    assert_no_difference [ "AttendanceRecord.count", "SchoolAuditEvent.count", "Intervention.count", "Notification.count" ] do
      put session_path(other_event), headers: headers(@admin), params: { records: rows }, as: :json
      assert_response :not_found
      rows.first[:enrollment_id] = other_enrollment.id
      put session_path(event), headers: headers(@admin), params: { records: rows }, as: :json
      assert_response :conflict
    end
  end

  test "the model allows moving a live class without attendance" do
    event = class_at(2.days.ago)
    other_cohort = cohort_for(@school)

    event.update!(cohort: other_cohort)

    assert_equal other_cohort.id, event.reload.cohort_id
  end

  test "the model refuses to move a live class with attendance" do
    event = class_at(2.days.ago)
    put_marks(event, "present")
    assert_response :success
    other_cohort = cohort_for(@school)

    refute event.update(cohort: other_cohort)
    assert_includes event.errors[:cohort_id], "cannot change for a class with attendance records"
    assert_equal @cohort.id, event.reload.cohort_id
  end

  test "attendance in a previous cohort still protects kind, timezone, and deletion" do
    event = class_at(2.days.ago)
    put_marks(event, "present")
    assert_response :success
    other_cohort = cohort_for(@school)
    event.update_column(:cohort_id, other_cohort.id) # Simulate a move before the model guard existed.
    path = "/api/v1/cohorts/#{other_cohort.id}/office_hours/#{event.id}"

    { event_kind: "office_hours", timezone: "UTC" }.each do |attribute, value|
      patch path, headers: headers(@admin), params: { attribute => value }, as: :json
      assert_response :unprocessable_entity
      assert_match(/cannot change for a class with attendance records/, body.fetch("errors").join)
    end
    assert event.reload.event_kind_live_class?
    assert_equal "America/Chicago", event.timezone

    assert_no_difference [ "OfficeHour.count", "AttendanceRecord.count" ] do
      delete path, headers: headers(@admin)
      assert_response :no_content
    end
    refute event.reload.active?
  end

  test "a live class without attendance can change timezone" do
    event = class_at(2.days.ago, recurrence: :weekly)
    path = "/api/v1/cohorts/#{@cohort.id}/office_hours/#{event.id}"

    patch path, headers: headers(@instructor), params: { timezone: "UTC" }, as: :json

    assert_response :success
    assert_equal "UTC", event.reload.timezone
    assert event.event_kind_live_class?
  end

  test "a live class with attendance cannot become office hours and is deactivated on delete" do
    event = class_at(2.days.ago)
    put_marks(event, "absent")
    assert_response :success
    path = "/api/v1/cohorts/#{@cohort.id}/office_hours/#{event.id}"

    patch path, headers: headers(@instructor), params: { event_kind: "office_hours" }, as: :json
    assert_response :unprocessable_entity
    assert_match(/cannot change for a class with attendance records/, body.fetch("errors").join)
    assert event.reload.event_kind_live_class?

    patch path, headers: headers(@instructor), params: { timezone: "UTC" }, as: :json
    assert_response :unprocessable_entity
    assert_match(/Timezone cannot change for a class with attendance records/, body.fetch("errors").join)
    assert_equal "America/Chicago", event.reload.timezone

    assert_no_difference [ "OfficeHour.count", "AttendanceRecord.count" ] do
      delete path, headers: headers(@instructor)
      assert_response :no_content
    end
    refute event.reload.active?
    get session_path(event), headers: headers(@instructor)
    assert_response :success
    assert_equal true, body.fetch("recorded")
  end

  test "flag off omits learner fields and renders blank CSV columns" do
    cohort = cohort_for(@csg)
    admin = person("csg-admin", :admin, school: @csg)
    learner = person("csg-learner", :student, school: @csg)
    enrollment = cohort.enrollments.create!(user: learner)
    SchoolSetting.find_or_initialize_by(id: 1).update!(school_id: @csg.id, features: { "grade_progress_csv" => true })
    cohort.update!(settings: { "features" => { "grade_progress_csv" => true } })
    get "/api/v1/session", headers: headers(learner, school: @csg)
    assert_response :success
    session_keys = body.fetch("enrollments").sole.fetch("cohort").fetch("features").keys.sort
    assert_equal %w[announcements class_channels github_app github_sync help_requests interventions knowledge_checks
      learner_nudges learning_plans office_hours private_meetings recordings self_paced_peer_space student_experience_v2], session_keys
    refute_includes session_keys, "attendance"

    get "/api/v1/cohorts/#{cohort.id}", headers: headers(admin, school: @csg)
    assert_response :success
    refute body.dig("cohort", "students").sole.key?("attendance")
    get me_path(cohort), headers: headers(learner, school: @csg)
    assert_response :forbidden
    assert_equal "feature_disabled", body["code"]
    get cohort_path("learners/#{enrollment.id}", cohort: cohort), headers: headers(admin, school: @csg)
    assert_response :forbidden
    assert_equal "feature_disabled", body["code"]
    csv = export(cohort, admin, @csg)
    assert_equal [ nil, nil, nil, nil, nil ], csv.first.fields.last(5)
  end

  test "export appends the five attendance fields for each learner" do
    @cohort.update!(settings: { "features" => { "grade_progress_csv" => true }, "attendance_absence_threshold" => 1 })
    put_marks(class_at(2.days.ago), "absent")
    assert_response :success
    csv = export(@cohort, @admin, @school)
    assert_equal CohortGradeProgressExport::ATTENDANCE_HEADERS, csv.headers.last(5)
    row = csv.find { |entry| entry["Enrollment ID"] == @enrollment.id.to_s }
    assert_equal [ "1", "0", "0", "1", "true" ], row.fields.last(5)
  end

  test "feature settings enforce delivery defaults, explicit override, and validated school defaults" do
    scope = "/api/v1/feature_settings"
    cohort_scope = "/api/v1/cohorts/#{@cohort.id}/feature_settings"
    get cohort_scope, headers: headers(@admin)
    assert_response :success
    assert_equal true, body.dig("features", "attendance")
    assert_equal 3, body["attendance_absence_threshold_default"]
    assert_nil body["attendance_lates_per_absence"]
    %w[guided self_paced].each do |delivery|
      cohort = cohort_for(@school, delivery: delivery)
      get "/api/v1/cohorts/#{cohort.id}/feature_settings", headers: headers(@admin)
      assert_response :success
      assert_equal false, body.dig("features", "attendance")
    end
    patch scope, headers: headers(@admin), params: { features: { attendance: false }, attendance_absence_threshold: 4, attendance_notify_observers: true }, as: :json
    assert_response :success
    assert_equal true, body["attendance_notify_observers"]
    patch cohort_scope, headers: headers(@admin), params: { features: { attendance: true }, attendance_lates_per_absence: 2 }, as: :json
    assert_response :success
    assert_equal true, body.dig("features", "attendance")
    assert_equal 4, body["attendance_absence_threshold_default"]
    assert_equal 2, body["attendance_lates_per_absence"]

    [ [ scope, { attendance_absence_threshold: 21 } ], [ scope, { attendance_notify_observers: "true" } ],
      [ cohort_scope, { attendance_lates_per_absence: 0 } ], [ cohort_scope, { attendance_absence_threshold: "3" } ] ].each do |path, params|
      patch path, headers: headers(@admin), params: params, as: :json
      assert_response :unprocessable_entity
    end
  end

  private

  def cohort_for(school, delivery: "program")
    curriculum = Curriculum.create!(name: "Synthetic Curriculum", school_id: school.id)
    Cohort.create!(name: "Synthetic Cohort", school_id: school.id, curriculum: curriculum,
      start_date: 1.month.ago.to_date, status: :active, course_delivery: delivery)
  end

  def person(name, role, school: @school)
    user = User.create!(email: "#{name}@attendance.example.test", clerk_id: "attendance-test-#{name}", first_name: name)
    user.clerk_identities.find_or_create_by!(issuer: "https://test.clerk.invalid", clerk_user_id: user.clerk_id)
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def headers(user, school: @school)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => school.slug }
  end

  def class_at(time, kind: :live_class, recurrence: :once, cohort: @cohort)
    time = time.change(usec: 0)
    cohort.office_hours.create!(title: "Synthetic live class", starts_at: time, ends_at: time + 1.hour,
      timezone: "America/Chicago", meeting_url: "https://example.test/synthetic-class", event_kind: kind,
      recurrence: recurrence, created_by: @admin)
  end

  def cohort_path(suffix, cohort: @cohort) = "/api/v1/cohorts/#{cohort.id}/attendance/#{suffix}"
  def observer_path(suffix) = "/api/v1/observer/cohorts/#{@cohort.id}/attendance/#{suffix}"
  def me_path(cohort = @cohort) = "/api/v1/me/attendance?cohort_id=#{cohort.id}"

  def session_path(event, cohort: @cohort, starts_at: event.starts_at)
    cohort_path("sessions/#{event.id}/#{CGI.escape(starts_at.utc.iso8601(6))}", cohort: cohort)
  end

  def put_marks(event, status, actor: @admin, school: @school, starts_at: event.starts_at, note: nil)
    rows = [ @enrollment, @other_enrollment ].filter_map do |enrollment|
      next if enrollment.enrolled_at > starts_at

      { enrollment_id: enrollment.id, status: (enrollment == @enrollment ? status : "present"), note: note }
    end
    put_rows(event, rows, actor: actor, school: school, starts_at: starts_at)
  end

  def put_rows(event, rows, actor: @admin, school: @school, starts_at: event.starts_at)
    path = session_path(event, starts_at: starts_at)
    request_headers = headers(actor, school: school)
    get path, headers: request_headers
    revision = body["revision"] if response.successful?
    put path, headers: request_headers, params: { records: rows, revision: revision }, as: :json
  end

  def mark_absences(*times)
    times.each do |time|
      put_marks(class_at(time), "absent")
      assert_response :success
    end
  end

  def attendance_push_deliveries(intervention, notification_ids)
    providers = [ WebPushNotificationService, ExpoPushNotificationService ]
    originals = providers.to_h { |provider| [ provider, provider.method(:intervention_changed) ] }
    deliveries = {}
    providers.each do |provider|
      provider.define_singleton_method(:intervention_changed) do |_, notices|
        deliveries[provider] = notices.map { |notice| [ notice.user_id, notice.title, notice.body ] }.sort
      end
    end

    PushNotificationJob.perform_now("Intervention", intervention.id, notification_ids)
    deliveries
  ensure
    originals&.each { |provider, original| provider.define_singleton_method(:intervention_changed, original) }
  end

  def cases = Intervention.where(enrollment: @enrollment, trigger_type: :attendance)
  def body = JSON.parse(response.body)

  def export(cohort, admin, school)
    get "/api/v1/cohorts/#{cohort.id}/grade_progress.csv", headers: headers(admin, school: school)
    assert_response :success
    CSV.parse(response.body.delete_prefix("\uFEFF").lines[0...-1].join, headers: true)
  end
end

class AttendanceRacesTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include LockWaitHelpers
  include ActiveJob::TestHelper

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @slug = "attendance-race-#{SecureRandom.hex(4)}"
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,#{@slug}"
    unless School.csg
      @created_csg = School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
    end
    @school = School.create!(slug: @slug, name: "Attendance Race", time_zone: "America/Chicago")
    @users = []
    @instructor = member(:instructor)
    @admin = member(:admin)
    @observer = member(:observer)
    @learner = member(:student)
    @curriculum = Curriculum.create!(name: "Synthetic Curriculum", school_id: @school.id)
    @cohort = Cohort.create!(name: "Synthetic Cohort", school_id: @school.id, curriculum: @curriculum,
      start_date: 1.month.ago.to_date, status: :active, course_delivery: "program")
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    @enrollment = @cohort.enrollments.create!(user: @learner, enrolled_at: 1.week.ago)
    SchoolSetting.create!(school_id: @school.id,
      features: { "attendance" => true, "attendance_absence_threshold" => 1, "attendance_notify_observers" => true })
    @original_verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |token| { "sub" => token, "iss" => "https://test.clerk.invalid" } }
  end

  teardown do
    finish_test_threads(@threads)
    ClerkAuth.define_singleton_method(:verify, @original_verify) if @original_verify
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation

    @cohort&.destroy!
    @curriculum&.destroy!
    SchoolSetting.where(school_id: @school.id).delete_all if @school
    SchoolMembership.where(school_id: @school.id).delete_all if @school
    SchoolAuditEvent.where(school_id: [ @school&.id, @created_csg&.id ].compact).delete_all
    School.where(id: [ @school&.id, @created_csg&.id ].compact).delete_all
    delete_test_users(@users)
  end

  test "concurrent saves of one session record one absence and notify once" do
    event = live_class(2.days.ago)
    assert_enqueued_jobs(1, only: PushNotificationJob) do
      save_together([ event, event ], blocked_on: event, expected: [ 200, 409 ])
    end

    assert_equal [ event.id ], AttendanceRecord.where(enrollment_id: @enrollment.id, status: :absent).pluck(:office_hour_id)
    assert_one_escalation(absences: 1)
  end

  test "concurrent saves of different sessions share one intervention and notify once" do
    events = [ live_class(2.days.ago), live_class(1.day.ago) ]
    assert_enqueued_jobs(1, only: PushNotificationJob) { save_together(events, blocked_on: @enrollment) }

    assert_equal events.map(&:id).sort, AttendanceRecord.where(enrollment_id: @enrollment.id, status: :absent).pluck(:office_hour_id).sort
    assert_one_escalation(absences: 2)
  end

  private

  def member(role)
    token = "#{@slug}-#{role}"
    user = User.create!(clerk_id: token, email: "#{token}@example.test", first_name: role.to_s)
    @users << user
    user.clerk_identities.find_or_create_by!(issuer: "https://test.clerk.invalid", clerk_user_id: token)
    @school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def live_class(time)
    time = time.change(usec: 0)
    @cohort.office_hours.create!(title: "Synthetic live class", starts_at: time, ends_at: time + 1.hour,
      timezone: "America/Chicago", meeting_url: "https://example.test/synthetic-class", event_kind: :live_class, created_by: @instructor)
  end

  def save_together(events, blocked_on:, expected: [ 200, 200 ])
    blocked_on.with_lock do
      holder_pid = ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
      @threads = events.zip([ @instructor, @admin ]).map do |event, actor|
        Thread.new { save_attendance(event, actor) }
      end
      wait_for_lock_waiters(holder_pid, workers: @threads)
    end
    assert_equal expected, @threads.map { |thread| thread.join(15) && thread.value }.sort
  end

  def save_attendance(event, actor)
    ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
      request = ActionDispatch::Integration::Session.new(Rails.application)
      occurrence = CGI.escape(event.starts_at.utc.iso8601(6))
      path = "/api/v1/cohorts/#{@cohort.id}/attendance/sessions/#{event.id}/#{occurrence}"
      headers = { "Authorization" => "Bearer #{actor.clerk_id}", "X-School-Slug" => @slug }
      request.get path, headers: headers
      revision = request.response.parsed_body.fetch("revision")
      request.put path, params: { revision: revision, records: [ { enrollment_id: @enrollment.id, status: "absent" } ] }, headers: headers, as: :json
      request.response.status
    end
  end

  def assert_one_escalation(absences:)
    intervention = Intervention.where(school_id: @school.id, enrollment_id: @enrollment.id, trigger_type: :attendance).sole
    assert_equal absences, intervention.evidence_snapshot.fetch("absences")
    assert_equal [ @admin.id, @instructor.id, @observer.id ].sort, intervention.notifications.pluck(:user_id).sort
  end
end
