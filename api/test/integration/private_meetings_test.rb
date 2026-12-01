require "test_helper"
require_relative "../support/query_counter"

class PrivateMeetingsTest < ActionDispatch::IntegrationTest
  include QueryCounter

  def setup
    curriculum = Curriculum.create!(name: "Python Fundamentals")
    @cohort = Cohort.create!(
      curriculum: curriculum,
      name: "Python pilot",
      cohort_type: :workshop,
      status: :upcoming,
      start_date: Date.current + 30,
      end_date: Date.current + 50
    )
    @admin = user("admin", :admin)
    @instructor = user("instructor", :instructor)
    @other_instructor = user("other_instructor", :instructor)
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    @student = user("student", :student)
    @other_student = user("other_student", :student)
    Enrollment.create!(user: @student, cohort: @cohort)
    Enrollment.create!(user: @other_student, cohort: @cohort)
    @start_time = Time.find_zone!("Pacific/Guam").local(@cohort.start_date.year, @cohort.start_date.month, @cohort.start_date.day, 18)

    as_user(@admin) do
      post "/api/v1/staff/private_meeting_configs", params: { cohort_id: @cohort.id, instructor_id: @instructor.id }, headers: auth_headers, as: :json
    end
    assert_response :created
  end

  test "a co-instructor who doesn't host sees who does and who to ask, never the host's bookings" do
    @cohort.cohort_instructor_assignments.create!(user: @other_instructor)
    slot = publish_slot(@start_time)
    as_user(@student) { post "/api/v1/private_meetings", params: { slot_id: slot.id }, headers: auth_headers, as: :json }
    assert_response :created
    unhosted = meeting_cohort("Unhosted", host: nil, teacher: @other_instructor)
    meeting_cohort("Switched off", host: nil, teacher: @other_instructor).update!(settings: { features: { private_meetings: false } })
    meeting_cohort("Finished", host: nil, teacher: @other_instructor).update!(status: :completed)
    self_paced = meeting_cohort("On demand", host: nil, teacher: @other_instructor)
    self_paced.update!(course_delivery: "self_paced")
    configured_self_paced = meeting_cohort("Self-paced coached", host: @instructor, teacher: @other_instructor)
    configured_self_paced.cohort_instructor_assignments.create!(user: @instructor)
    configured_self_paced.update!(course_delivery: "self_paced")
    meeting_cohort("Not mine", host: nil, teacher: @instructor)

    as_user(@other_instructor) { get "/api/v1/staff/private_meetings", headers: auth_headers }
    assert_response :success
    body = response.parsed_body
    assert_empty body["cohorts"]
    assert_equal [ [ @cohort.id, @instructor.id ], [ unhosted.id, nil ], [ configured_self_paced.id, @instructor.id ] ].sort_by(&:first),
      body["other_cohorts"].map { |item| [ item["id"], item.dig("host", "id") ] }.sort_by(&:first)
    assert_equal [ @admin.id ], body["admin_contacts"].map { |item| item["id"] }
    refute_includes response.body, @student.full_name
    refute_includes response.body, "starts_at"

    as_user(@instructor) { get "/api/v1/staff/private_meetings", headers: auth_headers }
    assert_equal [ @cohort.id, configured_self_paced.id ].sort, response.parsed_body["cohorts"].map { |item| item["id"] }.sort
    assert_equal [ "Not mine" ], response.parsed_body["other_cohorts"].map { |item| item["name"] }

    as_user(@admin) { get "/api/v1/staff/private_meetings", headers: auth_headers }
    assert_empty response.parsed_body["other_cohorts"], "admins already see and enable every cohort"
    assert_empty response.parsed_body["admin_contacts"]
  end

  test "meeting notices queue push through the existing after-commit job boundary" do
    slot = publish_slot(@start_time)
    assert_enqueued_with(job: PushNotificationJob) { PrivateMeetingScheduler.book!(student: @student, slot: slot) }
  end

  test "meeting changes notify the other participant but not the actor" do
    slot = publish_slot(@start_time)
    booking = PrivateMeetingScheduler.book!(student: @student, slot: slot)
    event = booking.private_meeting_booking_events.order(:id).last
    assert_equal [ @instructor.id ], Notification.where(notifiable: event).pluck(:user_id)
    PrivateMeetingScheduler.cancel!(booking: booking, actor: @instructor)
    canceled = booking.private_meeting_booking_events.order(:id).last
    assert_equal [ @student.id ], Notification.where(notifiable: canceled).pluck(:user_id)
  end

  test "learner slots identify the host clock and booking notices use the recipient clock" do
    @instructor.update!(time_zone: "America/Chicago", time_zone_source: "manual")
    @student.update!(time_zone: SchoolTime.configure.fetch(:time_zone), time_zone_source: "auto")
    slot = publish_slot(@start_time)
    as_user(@student) { get "/api/v1/private_meetings", headers: auth_headers }
    assert_response :success
    assert_equal "America/Chicago", response.parsed_body.dig("cohorts", 0, "slots", 0, "instructor_time_zone")

    booking = PrivateMeetingScheduler.book!(student: @student, slot: slot)
    notice = Notification.find_by!(user: @instructor, notifiable: booking.private_meeting_booking_events.last)
    assert_match(/your time · .*class time \(ChST\)\z/, notice.body)
  end

  test "hosts stay admin-assigned" do
    @cohort.cohort_instructor_assignments.create!(user: @other_instructor)
    unhosted = meeting_cohort("Unhosted", host: nil, teacher: @other_instructor)
    as_user(@other_instructor) do
      post "/api/v1/staff/private_meeting_configs", params: { cohort_id: unhosted.id, instructor_id: @other_instructor.id }, headers: auth_headers, as: :json
    end
    assert_response :forbidden
    as_user(@other_instructor) do
      post "/api/v1/staff/private_meeting_slots", params: { cohort_id: @cohort.id, starts_at: @start_time.iso8601 }, headers: auth_headers, as: :json
    end
    assert_response :forbidden
  end

  test "staff meetings query count stays flat as cohorts, slots and bookings grow" do
    slot = publish_slot(@start_time)
    as_user(@student) { post "/api/v1/private_meetings", params: { slot_id: slot.id }, headers: auth_headers, as: :json }
    meeting_cohort("Taught", host: nil, teacher: @instructor)
    small = as_user(@instructor) { count_queries { get "/api/v1/staff/private_meetings", headers: auth_headers } }
    assert_response :success

    2.times do |index|
      cohort = meeting_cohort("Hosted #{index}", host: @instructor, teacher: @instructor)
      learner = user("learner_#{index}", :student)
      Enrollment.create!(user: learner, cohort: cohort)
      start = Time.find_zone!("Pacific/Guam").local(cohort.start_date.year, cohort.start_date.month, cohort.start_date.day, 8 + (index * 3))
      as_user(@instructor) do
        post "/api/v1/staff/private_meeting_slots", params: { cohort_id: cohort.id, starts_at: start.iso8601, repeat_weeks: 2 }, headers: auth_headers, as: :json
      end
      assert_response :created
      as_user(learner) { post "/api/v1/private_meetings", params: { slot_id: response.parsed_body.dig("slots", 0, "id") }, headers: auth_headers, as: :json }
      assert_response :created
      meeting_cohort("Taught #{index}", host: nil, teacher: @instructor)
    end
    large = as_user(@instructor) { count_queries { get "/api/v1/staff/private_meetings", headers: auth_headers } }
    assert_response :success
    assert_equal 3, response.parsed_body["cohorts"].size
    assert_equal 3, response.parsed_body["other_cohorts"].size
    assert_equal small, large
  end

  test "disabled switch prevents booking without removing slots" do
    slot = publish_slot(@start_time)
    @cohort.update!(settings: { features: { private_meetings: false } })
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: slot.id }, headers: auth_headers, as: :json
    end
    assert_response :forbidden
    assert_equal "feature_disabled", response.parsed_body["code"]
    assert PrivateMeetingSlot.exists?(slot.id)
    assert_empty @student.student_private_meeting_bookings
  end

  test "learner meeting response includes the configured duration even without slots" do
    @cohort.private_meeting_config.update!(duration_minutes: 30, timezone: "America/New_York")
    as_user(@student) { get "/api/v1/private_meetings", headers: auth_headers }
    assert_response :success
    assert_equal 30, JSON.parse(response.body).dig("cohorts", 0, "duration_minutes")
    assert_equal @cohort.private_meeting_config.timezone, JSON.parse(response.body).dig("cohorts", 0, "timezone")
  end

  test "student can book one private meeting per week without seeing another learner's details" do
    slot = publish_slot(@start_time)

    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
    end
    assert_response :success
    cohort = JSON.parse(response.body).fetch("cohorts").first
    assert_equal @cohort.id, cohort.fetch("id")
    assert_equal 24, cohort.fetch("reschedule_cutoff_hours")
    assert_equal @instructor.id, cohort.fetch("instructor_id"), "the learner page links straight to the instructor conversation"
    assert_equal 1, cohort.fetch("max_student_changes")
    assert_equal true, cohort.fetch("slots").first.fetch("available")
    assert_equal [ 1, 2, 3 ], cohort.fetch("bookable_week_numbers")
    refute cohort.fetch("slots").first.key?("zoom_url")

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: slot.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    booking = JSON.parse(response.body).fetch("booking")
    assert_equal 1, booking.fetch("week_number")
    assert_nil booking.fetch("zoom_url")
    record = PrivateMeetingBooking.find(booking.fetch("id"))
    assert_equal @student.id, PrivateMeetingSerializer.booking(record, staff: true).fetch(:student_id)
    refute PrivateMeetingSerializer.booking(record).key?(:student_id)
    context = "?cohort_id=#{@cohort.id}&booking_id=#{record.id}&week=1"
    assert_nil Notification.where(user: @student, notification_type: :system).order(:id).last
    assert_equal "/admin/meetings#{context}", Notification.where(user: @instructor, notification_type: :system).order(:id).last.path
    notification = Notification.where(user: @instructor, notification_type: :system).order(:id).last
    assert_equal slot.starts_at.in_time_zone("Pacific/Guam").strftime("%b %-d at %-I:%M %p ChST"), notification.body
    assert_match(/ChST\z/, notification.body, "meeting notifications name Guam time ChST, not GMT+10 or 'Guam time'")

    as_user(@other_student) do
      get "/api/v1/private_meetings", headers: auth_headers
    end
    assert_response :success
    other_view = JSON.parse(response.body).fetch("cohorts").first
    assert_empty other_view.fetch("bookings")
    assert_equal false, other_view.fetch("slots").first.fetch("available")

    as_user(@other_student) do
      post "/api/v1/private_meetings", params: { slot_id: slot.id }, headers: auth_headers, as: :json
      patch "/api/v1/private_meetings/#{booking.fetch('id')}", params: { slot_id: slot.id }, headers: auth_headers, as: :json
    end
    assert_response :not_found
    assert_equal 1, PrivateMeetingBooking.confirmed.count
    as_user(@student) { get "/api/v1/private_meetings", headers: auth_headers }
    assert_equal [ 2, 3 ], JSON.parse(response.body).dig("cohorts", 0, "bookable_week_numbers")
  end

  test "booking conflicts, one weekly entitlement, and instructor ownership are enforced" do
    first = publish_slot(@start_time)
    second = publish_slot(@start_time + 2.hours)

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    booking_id = JSON.parse(response.body).dig("booking", "id")

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: second.id }, headers: auth_headers, as: :json
    end
    assert_response :conflict

    as_user(@other_instructor) do
      patch "/api/v1/staff/private_meetings/#{booking_id}", params: { zoom_url: "https://zoom.example.com/j/private" }, headers: auth_headers, as: :json
    end
    assert_response :forbidden

    as_user(@instructor) do
      patch "/api/v1/staff/private_meetings/#{booking_id}", params: { zoom_url: "https://zoom.example.com/j/private" }, headers: auth_headers, as: :json
    end
    assert_response :success

    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
    end
    assert_equal "https://zoom.example.com/j/private", JSON.parse(response.body).dig("cohorts", 0, "bookings", 0, "zoom_url")

    as_user(@other_student) do
      get "/api/v1/private_meetings", headers: auth_headers
    end
    refute_includes response.body, "zoom.example.com/j/private"

    as_user(@student) do
      patch "/api/v1/private_meetings/#{booking_id}", params: { slot_id: second.id }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert_equal 1, PrivateMeetingBooking.find(booking_id).student_change_count

    as_user(@student) do
      patch "/api/v1/private_meetings/#{booking_id}", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity

    as_user(@student) do
      delete "/api/v1/private_meetings/#{booking_id}", headers: auth_headers
    end
    assert_response :success
    assert PrivateMeetingBooking.find(booking_id).canceled?
  end

  test "overlapping published slots are rejected and booked slots cannot be removed" do
    first = publish_slot(@start_time)

    as_user(@instructor) do
      post "/api/v1/staff/private_meeting_slots", params: { cohort_id: @cohort.id, starts_at: (@start_time + 30.minutes).iso8601 }, headers: auth_headers, as: :json
    end
    assert_response :conflict
    assert_equal 1, PrivateMeetingSlot.active.count

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :created

    as_user(@instructor) do
      delete "/api/v1/staff/private_meeting_slots/#{first.id}", headers: auth_headers
    end
    assert_response :conflict
    assert first.reload.active?
  end

  test "a meeting must finish inside its course week" do
    last_half_hour = @start_time + 6.days + 5.hours + 30.minutes
    as_user(@instructor) do
      post "/api/v1/staff/private_meeting_slots", params: { cohort_id: @cohort.id, starts_at: last_half_hour.iso8601 }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
    assert_equal 0, PrivateMeetingSlot.count
  end

  test "unenrolled students cannot book a private slot" do
    slot = publish_slot(@start_time)
    stranger = user("stranger", :student)

    as_user(stranger) do
      post "/api/v1/private_meetings", params: { slot_id: slot.id }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
    assert_equal 0, PrivateMeetingBooking.count
  end

  test "weekly publishing, learner cancellation, and rebooking preserve the change limit" do
    as_user(@instructor) do
      post "/api/v1/staff/private_meeting_slots", params: { cohort_id: @cohort.id, starts_at: @start_time.iso8601, repeat_weeks: 3 }, headers: auth_headers, as: :json
    end
    assert_response :created
    slots = JSON.parse(response.body).fetch("slots")
    assert_equal 3, slots.length
    assert_equal [ 1, 2, 3 ], PrivateMeetingSlot.order(:starts_at).map { |slot| @cohort.private_meeting_config.week_for(slot.starts_at) }

    first = PrivateMeetingSlot.find(slots.first.fetch("id"))
    replacement = publish_slot(@start_time + 2.hours)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    booking_id = JSON.parse(response.body).dig("booking", "id")

    as_user(@student) do
      delete "/api/v1/private_meetings/#{booking_id}", headers: auth_headers
    end
    assert_response :success
    assert_equal 0, PrivateMeetingBooking.find(booking_id).student_change_count

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: replacement.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    new_booking_id = JSON.parse(response.body).dig("booking", "id")
    assert_equal 1, PrivateMeetingBooking.find(new_booking_id).student_change_count

    as_user(@student) do
      delete "/api/v1/private_meetings/#{new_booking_id}", headers: auth_headers
    end
    assert_response :success
    assert PrivateMeetingBooking.find(new_booking_id).canceled?

    as_user(@student) { get "/api/v1/private_meetings", headers: auth_headers }
    assert_equal [ 2, 3 ], JSON.parse(response.body).dig("cohorts", 0, "bookable_week_numbers")

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
  end

  test "staff updates reject mixed actions without moving the meeting" do
    first = publish_slot(@start_time)
    second = publish_slot(@start_time + 2.hours)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    booking_id = JSON.parse(response.body).dig("booking", "id")

    as_user(@instructor) do
      patch "/api/v1/staff/private_meetings/#{booking_id}", params: { slot_id: second.id, zoom_url: "invalid" }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
    assert_equal first.id, PrivateMeetingBooking.find(booking_id).private_meeting_slot_id
    assert_equal 1, PrivateMeetingBookingEvent.where(private_meeting_booking_id: booking_id).count
  end

  test "staff cancellation restores booking even after the learner used a change" do
    first = publish_slot(@start_time)
    second = publish_slot(@start_time + 2.hours)
    third = publish_slot(@start_time + 4.hours)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    first_booking_id = JSON.parse(response.body).dig("booking", "id")
    as_user(@student) do
      delete "/api/v1/private_meetings/#{first_booking_id}", headers: auth_headers
      post "/api/v1/private_meetings", params: { slot_id: second.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    second_booking_id = JSON.parse(response.body).dig("booking", "id")
    assert_equal 1, PrivateMeetingBooking.find(second_booking_id).student_change_count

    as_user(@instructor) do
      patch "/api/v1/staff/private_meetings/#{second_booking_id}", params: { status: "canceled" }, headers: auth_headers, as: :json
    end
    assert_response :success

    as_user(@student) { get "/api/v1/private_meetings", headers: auth_headers }
    assert_includes JSON.parse(response.body).dig("cohorts", 0, "bookable_week_numbers"), 1

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: third.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    assert_equal 1, PrivateMeetingBooking.find(JSON.parse(response.body).dig("booking", "id")).student_change_count
  end

  test "deletion reports a conflict when meeting history must be retained" do
    slot = publish_slot(@start_time)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: slot.id }, headers: auth_headers, as: :json
    end
    enrollment = @student.enrollments.find_by!(cohort: @cohort)

    as_user(@admin) do
      delete "/api/v1/enrollments/#{enrollment.id}", headers: auth_headers
    end
    assert_response :conflict
    assert enrollment.reload.persisted?

    as_user(@admin) do
      delete "/api/v1/cohorts/#{@cohort.id}", headers: auth_headers
    end
    assert_response :conflict
    assert @cohort.reload.persisted?
  end

  test "a paused enrollment cannot change or book meetings" do
    first = publish_slot(@start_time)
    second = publish_slot(@start_time + 2.hours)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    booking_id = JSON.parse(response.body).dig("booking", "id")
    @student.enrollments.find_by!(cohort: @cohort).paused!

    as_user(@student) do
      patch "/api/v1/private_meetings/#{booking_id}", params: { slot_id: second.id }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: second.id }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
  end

  test "a learner does not see a conflicting meeting in another course as available" do
    first = publish_slot(@start_time)
    other_cohort = Cohort.create!(
      curriculum: @cohort.curriculum,
      name: "Other pilot",
      cohort_type: :workshop,
      status: :upcoming,
      start_date: @cohort.start_date,
      end_date: @cohort.end_date
    )
    Enrollment.create!(user: @student, cohort: other_cohort)
    other_cohort.cohort_instructor_assignments.create!(user: @other_instructor)
    as_user(@admin) do
      post "/api/v1/staff/private_meeting_configs", params: { cohort_id: other_cohort.id, instructor_id: @other_instructor.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    as_user(@other_instructor) do
      post "/api/v1/staff/private_meeting_slots", params: { cohort_id: other_cohort.id, starts_at: @start_time.iso8601 }, headers: auth_headers, as: :json
    end
    assert_response :created
    other_slot_id = JSON.parse(response.body).dig("slots", 0, "id")

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
      get "/api/v1/private_meetings", headers: auth_headers
    end
    assert_response :success
    other_view = JSON.parse(response.body).fetch("cohorts").find { |cohort| cohort.fetch("id") == other_cohort.id }
    assert_equal false, other_view.fetch("slots").find { |slot| slot.fetch("id") == other_slot_id }.fetch("available")

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: other_slot_id }, headers: auth_headers, as: :json
    end
    assert_response :conflict
  end

  test "booking and learner changes close at the configured cutoff" do
    first = publish_slot(@start_time)
    second = publish_slot(@start_time + 2.hours)
    third = publish_slot(@start_time + 4.hours)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    booking_id = JSON.parse(response.body).dig("booking", "id")

    travel_to(first.starts_at - 25.hours) do
      as_user(@other_student) do
        post "/api/v1/private_meetings", params: { slot_id: third.id }, headers: auth_headers, as: :json
      end
      assert_response :created
    end

    travel_to(first.starts_at - 21.hours) do
      as_user(@student) do
        patch "/api/v1/private_meetings/#{booking_id}", params: { slot_id: second.id }, headers: auth_headers, as: :json
      end
      assert_response :unprocessable_entity

      as_user(@student) do
        delete "/api/v1/private_meetings/#{booking_id}", headers: auth_headers
      end
      assert_response :unprocessable_entity

      as_user(@other_student) do
        post "/api/v1/private_meetings", params: { slot_id: second.id }, headers: auth_headers, as: :json
      end
      assert_response :unprocessable_entity

      as_user(@instructor) do
        patch "/api/v1/staff/private_meetings/#{booking_id}", params: { slot_id: second.id }, headers: auth_headers, as: :json
      end
      assert_response :success
    end
  end

  test "a learner can reschedule before the cutoff" do
    first = publish_slot(@start_time)
    second = publish_slot(@start_time + 2.hours)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    booking_id = JSON.parse(response.body).dig("booking", "id")

    travel_to(first.starts_at - 25.hours) do
      as_user(@student) do
        patch "/api/v1/private_meetings/#{booking_id}", params: { slot_id: second.id }, headers: auth_headers, as: :json
      end
      assert_response :success
    end
    assert_equal second.id, PrivateMeetingBooking.find(booking_id).private_meeting_slot_id
  end

  test "accessible cohorts and dashboard report private_meetings_enabled consistently for live and self-paced cohorts" do
    unconfigured = Cohort.create!(curriculum: @cohort.curriculum, name: "Live without meetings", cohort_type: :workshop, status: :active, start_date: Date.current)
    Enrollment.create!(user: @student, cohort: unconfigured)

    self_paced = Cohort.create!(curriculum: @cohort.curriculum, name: "Self-paced with meetings", cohort_type: :workshop, status: :active, start_date: @cohort.start_date, end_date: @cohort.end_date, course_delivery: "self_paced")
    self_paced.cohort_instructor_assignments.create!(user: @instructor)
    PrivateMeetingConfig.create!(cohort: self_paced, instructor: @instructor, duration_minutes: 45, timezone: "America/Chicago", weeks: 3)
    Enrollment.create!(user: @student, cohort: self_paced)

    as_user(@student) { get "/api/v1/cohorts/accessible", headers: auth_headers }
    assert_response :success
    by_id = response.parsed_body.fetch("cohorts").index_by { |c| c.fetch("id") }
    assert_equal true, by_id.fetch(@cohort.id).fetch("private_meetings_enabled")
    assert_equal false, by_id.fetch(unconfigured.id).fetch("private_meetings_enabled")
    assert_equal true, by_id.fetch(self_paced.id).fetch("private_meetings_enabled")

    as_user(@student) { get "/api/v1/private_meetings", headers: auth_headers }
    assert_response :success
    assert_equal [ @cohort.id, self_paced.id ].sort, response.parsed_body.fetch("cohorts").map { |c| c.fetch("id") }.sort
  end

  test "existing bookings stay visible and cancelable when meetings are switched off while new bookings, reschedules, and withdrawn learners are denied" do
    first = publish_slot(@start_time)
    second = publish_slot(@start_time + 2.hours)
    third = publish_slot(@start_time + 1.week)
    enrollment = @student.enrollments.find_by!(cohort: @cohort)

    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    booking_id = response.parsed_body.dig("booking", "id")
    booking = PrivateMeetingBooking.find(booking_id)
    booking.update!(zoom_url: "https://zoom.example.com/j/existing")

    # Wrong-owner student cannot reschedule or cancel via API or scheduler.
    as_user(@other_student) do
      patch "/api/v1/private_meetings/#{booking_id}", params: { slot_id: second.id }, headers: auth_headers, as: :json
      assert_response :not_found
      delete "/api/v1/private_meetings/#{booking_id}", headers: auth_headers
      assert_response :not_found
    end
    assert_raises(PrivateMeetingScheduler::InvalidRequest) { PrivateMeetingScheduler.reschedule!(booking: booking, slot: second, actor: @other_student) }
    assert_raises(PrivateMeetingScheduler::InvalidRequest) { PrivateMeetingScheduler.cancel!(booking: booking, actor: @other_student) }
    as_user(@other_instructor) do
      patch "/api/v1/staff/private_meetings/#{booking_id}", params: { status: "canceled" }, headers: auth_headers, as: :json
      assert_response :forbidden
    end

    # 1. Feature switch disabled: existing booking stays visible (join link + cancel, no slots/bookable weeks),
    # new booking and reschedule are denied, and learner cancel works with event + staff notice.
    @cohort.update!(settings: { features: { private_meetings: false } })
    as_user(@student) do
      get "/api/v1/cohorts/accessible", headers: auth_headers
      assert_response :success
      accessible = response.parsed_body.fetch("cohorts").find { |c| c.fetch("id") == @cohort.id }
      assert_equal false, accessible.fetch("private_meetings_enabled")
      assert_equal true, accessible.fetch("has_upcoming_private_meeting")

      get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: auth_headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("dashboard", "private_meetings_enabled")
      assert_equal true, response.parsed_body.dig("dashboard", "has_upcoming_private_meeting")

      get "/api/v1/private_meetings", headers: auth_headers
      assert_response :success
      cohort_view = response.parsed_body.fetch("cohorts").sole
      assert_equal false, cohort_view.fetch("booking_enabled")
      assert_empty cohort_view.fetch("slots")
      assert_empty cohort_view.fetch("bookable_week_numbers")
      assert_equal "https://zoom.example.com/j/existing", cohort_view.dig("bookings", 0, "zoom_url")

      post "/api/v1/private_meetings", params: { slot_id: third.id }, headers: auth_headers, as: :json
      assert_response :forbidden
      assert_equal "feature_disabled", response.parsed_body["code"]

      patch "/api/v1/private_meetings/#{booking_id}", params: { slot_id: second.id }, headers: auth_headers, as: :json
      assert_response :forbidden
      assert_equal "feature_disabled", response.parsed_body["code"]
    end

    as_user(@instructor) do
      get "/api/v1/staff/private_meetings", headers: auth_headers
      assert_response :success
      assert_includes response.parsed_body.dig("cohorts", 0, "bookings").map { |b| b.fetch("id") }, booking_id
    end

    prior_notices = Notification.where(user: @instructor, notification_type: :system).count
    as_user(@student) do
      delete "/api/v1/private_meetings/#{booking_id}", headers: auth_headers
    end
    assert_response :success
    assert booking.reload.canceled?
    assert booking.private_meeting_booking_events.exists?(action: "canceled", actor: @student)
    assert_equal prior_notices + 1, Notification.where(user: @instructor, notification_type: :system).count

    # After cancellation with feature off, cohort no longer appears in learner index or entry flags.
    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
      assert_response :success
      assert_empty response.parsed_body.fetch("cohorts")

      get "/api/v1/cohorts/accessible", headers: auth_headers
      assert_response :success
      accessible = response.parsed_body.fetch("cohorts").find { |c| c.fetch("id") == @cohort.id }
      assert_not accessible.key?("has_upcoming_private_meeting"), "the flag is sent only when true"

      get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: auth_headers
      assert_response :success
      assert_not response.parsed_body.fetch("dashboard").key?("has_upcoming_private_meeting"), "the flag is sent only when true"
    end

    # 2. Config disabled: learner still sees and can cancel existing booking, but cannot reschedule.
    @cohort.update!(settings: { features: { private_meetings: true } })
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: third.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    week2_booking_id = response.parsed_body.dig("booking", "id")
    week2_alt = publish_slot(@start_time + 1.week + 2.hours)
    @cohort.private_meeting_config.update!(enabled: false)
    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("cohorts", 0, "booking_enabled")
      assert_empty response.parsed_body.dig("cohorts", 0, "slots")

      patch "/api/v1/private_meetings/#{week2_booking_id}", params: { slot_id: week2_alt.id }, headers: auth_headers, as: :json
      assert_response :unprocessable_entity

      delete "/api/v1/private_meetings/#{week2_booking_id}", headers: auth_headers
      assert_response :success
    end
    assert PrivateMeetingBooking.find(week2_booking_id).canceled?

    # 3. Enrollment paused: existing booking stays visible and cancelable; reschedule is denied.
    @cohort.private_meeting_config.update!(enabled: true)
    week3_slot = publish_slot(@start_time + 2.weeks)
    week3_alt = publish_slot(@start_time + 2.weeks + 2.hours)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: week3_slot.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    week3_booking_id = response.parsed_body.dig("booking", "id")
    enrollment.paused!
    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("cohorts", 0, "booking_enabled")

      patch "/api/v1/private_meetings/#{week3_booking_id}", params: { slot_id: week3_alt.id }, headers: auth_headers, as: :json
      assert_response :unprocessable_entity

      delete "/api/v1/private_meetings/#{week3_booking_id}", headers: auth_headers
      assert_response :success
    end
    assert PrivateMeetingBooking.find(week3_booking_id).canceled?

    # 4. Isolated withdrawn (dropped) case with feature AND config still ON:
    # learner cannot see, reschedule, or cancel; staff cancellation still works.
    enrollment.active!
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: week3_alt.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    dropped_booking_id = response.parsed_body.dig("booking", "id")
    enrollment.dropped!

    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
      assert_response :success
      assert_empty response.parsed_body.fetch("cohorts")

      patch "/api/v1/private_meetings/#{dropped_booking_id}", params: { slot_id: week3_slot.id }, headers: auth_headers, as: :json
      assert_response :unprocessable_entity

      delete "/api/v1/private_meetings/#{dropped_booking_id}", headers: auth_headers
      assert_response :unprocessable_entity
    end
    assert PrivateMeetingBooking.find(dropped_booking_id).confirmed?

    as_user(@instructor) do
      patch "/api/v1/staff/private_meetings/#{dropped_booking_id}", params: { status: "canceled" }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert PrivateMeetingBooking.find(dropped_booking_id).canceled?
  end

  test "completed and archived cohorts reject setup, slot publishing, and new bookings while keeping existing bookings cancelable" do
    first = publish_slot(@start_time)
    second = publish_slot(@start_time + 2.hours)
    as_user(@student) do
      post "/api/v1/private_meetings", params: { slot_id: first.id }, headers: auth_headers, as: :json
    end
    assert_response :created
    booking_id = response.parsed_body.dig("booking", "id")
    closed_admin = user("closed_admin", :admin)

    %i[completed archived].each do |closed_status|
      closed_cohort = Cohort.create!(
        curriculum: @cohort.curriculum,
        name: "Closed #{closed_status}",
        cohort_type: :workshop,
        course_delivery: "self_paced",
        status: closed_status,
        start_date: @cohort.start_date,
        end_date: @cohort.end_date
      )
      closed_cohort.cohort_instructor_assignments.create!(user: @instructor)
      as_user(closed_admin) do
        post "/api/v1/staff/private_meeting_configs", params: { cohort_id: closed_cohort.id, instructor_id: @instructor.id }, headers: auth_headers, as: :json
      end
      assert_response :unprocessable_entity
    end

    @cohort.update!(status: :completed)

    as_user(@instructor) do
      post "/api/v1/staff/private_meeting_slots", params: { cohort_id: @cohort.id, starts_at: (@start_time + 4.hours).iso8601 }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity

    as_user(@other_student) do
      post "/api/v1/private_meetings", params: { slot_id: second.id }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity

    # Existing booking stays visible to its owner (with no new slots) and can be canceled, not rescheduled.
    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
      assert_response :success
      cohort_view = response.parsed_body.fetch("cohorts").sole
      assert_equal false, cohort_view.fetch("booking_enabled")
      assert_empty cohort_view.fetch("slots")

      patch "/api/v1/private_meetings/#{booking_id}", params: { slot_id: second.id }, headers: auth_headers, as: :json
      assert_response :unprocessable_entity

      delete "/api/v1/private_meetings/#{booking_id}", headers: auth_headers
      assert_response :success
    end
    assert PrivateMeetingBooking.find(booking_id).canceled?
  end

  test "disabled meetings response returns only confirmed bookings whose ends_at is in the future" do
    enrollment = @student.enrollments.find_by!(cohort: @cohort)
    slot_current = publish_slot(@start_time)
    slot_past = publish_slot(@start_time + 2.hours)
    slot_canceled = publish_slot(@start_time + 1.week)

    current_booking = PrivateMeetingBooking.create!(
      private_meeting_slot: slot_current,
      enrollment: enrollment,
      cohort: @cohort,
      instructor: @instructor,
      student: @student,
      week_number: 1,
      starts_at: 10.minutes.ago,
      ends_at: 50.minutes.from_now,
      zoom_url: "https://zoom.example.com/j/in-progress",
      status: :confirmed
    )
    PrivateMeetingBooking.create!(
      private_meeting_slot: slot_past,
      enrollment: enrollment,
      cohort: @cohort,
      instructor: @instructor,
      student: @student,
      week_number: 2,
      starts_at: 2.days.ago,
      ends_at: 2.days.ago + 1.hour,
      status: :confirmed
    )
    PrivateMeetingBooking.create!(
      private_meeting_slot: slot_canceled,
      enrollment: enrollment,
      cohort: @cohort,
      instructor: @instructor,
      student: @student,
      week_number: 3,
      starts_at: 2.days.from_now,
      ends_at: 2.days.from_now + 1.hour,
      status: :canceled
    )

    @cohort.update!(settings: { features: { private_meetings: false } })

    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
      assert_response :success
      cohort_view = response.parsed_body.fetch("cohorts").sole
      assert_equal false, cohort_view.fetch("booking_enabled")
      assert_equal [ current_booking.id ], cohort_view.fetch("bookings").map { |b| b.fetch("id") }
      assert_equal "https://zoom.example.com/j/in-progress", cohort_view.dig("bookings", 0, "zoom_url")

      get "/api/v1/cohorts/accessible", headers: auth_headers
      assert_response :success
      accessible = response.parsed_body.fetch("cohorts").find { |c| c.fetch("id") == @cohort.id }
      assert_equal true, accessible.fetch("has_upcoming_private_meeting")

      get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: auth_headers
      assert_response :success
      assert_equal true, response.parsed_body.dig("dashboard", "has_upcoming_private_meeting")
    end

    # Once the in-progress meeting ends, neither past nor canceled rows keep the cohort visible.
    current_booking.update!(ends_at: 1.minute.ago)
    as_user(@student) do
      get "/api/v1/private_meetings", headers: auth_headers
      assert_response :success
      assert_empty response.parsed_body.fetch("cohorts")

      get "/api/v1/cohorts/accessible", headers: auth_headers
      assert_response :success
      accessible = response.parsed_body.fetch("cohorts").find { |c| c.fetch("id") == @cohort.id }
      assert_not accessible.key?("has_upcoming_private_meeting"), "the flag is sent only when true"

      get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: auth_headers
      assert_response :success
      assert_not response.parsed_body.fetch("dashboard").key?("has_upcoming_private_meeting"), "the flag is sent only when true"
    end
  end

  private

  def auth_headers
    { "Authorization" => "Bearer test_token" }
  end

  def as_user(user)
    payload = {
      "sub" => user.clerk_id,
      "email" => user.email,
      "first_name" => user.first_name,
      "last_name" => user.last_name
    }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end

  def user(name, role)
    User.create!(clerk_id: "clerk_private_#{name}", email: "#{name}@example.com", first_name: name.capitalize, role: role)
  end

  def meeting_cohort(name, host:, teacher:)
    cohort = Cohort.create!(curriculum: @cohort.curriculum, name: name, cohort_type: :workshop, status: :upcoming,
      start_date: @cohort.start_date, end_date: @cohort.end_date)
    cohort.cohort_instructor_assignments.create!(user: teacher)
    PrivateMeetingConfig.create!(cohort: cohort, instructor: host) if host
    cohort
  end

  def publish_slot(starts_at)
    as_user(@instructor) do
      post "/api/v1/staff/private_meeting_slots", params: { cohort_id: @cohort.id, starts_at: starts_at.iso8601 }, headers: auth_headers, as: :json
    end
    assert_response :created
    PrivateMeetingSlot.find(JSON.parse(response.body).dig("slots", 0, "id"))
  end
end
