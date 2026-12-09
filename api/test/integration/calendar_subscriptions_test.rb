require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class CalendarSubscriptionsTest < ActionDispatch::IntegrationTest
  include QueryCounter

  MANAGEMENT = CalendarFeedIngress::MANAGEMENT_PATH
  FEED = CalendarFeedIngress::FEED_PATH

  setup do
    @environment = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "CALENDAR_FEED_ORIGIN", "PUBLIC_FRONTEND_URL", "PLATFORM_OWNER_USER_ID")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |token| { "sub" => token, "iss" => "https://test.clerk.invalid" } }

    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @legacy = School.csg
    @school = School.create!(slug: "calendar-school", name: "Calendar School", time_zone: "America/Chicago")
    @other = School.create!(slug: "calendar-other", name: "Other Calendar School", time_zone: "Asia/Tokyo")
    ENV.update("ACTIVE_SCHOOL_SLUGS" => [ @legacy, @school, @other ].map(&:slug).join(","),
      "CALENDAR_FEED_ORIGIN" => "https://calendar-api.example.test", "PUBLIC_FRONTEND_URL" => "https://class.example.test")
    @settings = SchoolSetting.create!(school_id: @school.id, features: { "calendar_subscriptions" => true })
    SchoolSetting.create!(school_id: @other.id, features: { "calendar_subscriptions" => true })
    @learner = person("calendar-learner", :admin)
    @admin = person("calendar-admin", :admin)
    @membership = membership(@learner, @school)
    membership(@learner, @other, role: :admin)
    membership(@learner, @legacy)
    membership(@admin, @school, role: :admin)
    @cohort, @enrollment, @window, @lesson = cohort_deadline(@school, "Foundations", user: @learner)
  end

  teardown do
    %w[ACTIVE_SCHOOL_SLUGS CALENDAR_FEED_ORIGIN PUBLIC_FRONTEND_URL PLATFORM_OWNER_USER_ID].each { |key| ENV[key] = @environment[key] }
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "an eligible learner can subscribe only when the feed origin is configured" do
    configured_origin = ENV.delete("CALENDAR_FEED_ORIGIN")
    assert_equal({ "available" => false, "active" => false, "generation" => nil }, status)

    ENV["CALENDAR_FEED_ORIGIN"] = configured_origin
    available = status
    assert_equal true, available.fetch("available")
    assert_equal false, available.fetch("active")
    assert_predicate available.fetch("generation"), :present?
  end

  test "only a successful current-generation issue or rotation reveals a URL" do
    get MANAGEMENT
    assert_response :unauthorized
    assert_private
    initial = status.fetch("generation")
    issued = mutate(:post, generation: initial)
    assert_response :created
    assert_private
    assert_match(%r{\Ahttps://calendar-api\.example\.test/api/v1/calendar/feed\.ics\?token=[\w-]{43}\z}, issued.fetch("url"))
    token = URI.decode_www_form(URI(issued.fetch("url")).query).to_h.fetch("token")
    assert_equal Digest::SHA256.hexdigest(token), CalendarSubscription.last.token_digest

    refute status.key?("url")
    assert_equal({ "error" => "Calendar subscription changed" }, mutate(:post, generation: initial))
    assert_response :conflict
    mutate(:post, path: "#{MANAGEMENT}/rotate", generation: initial)
    assert_response :conflict

    rotated = mutate(:post, path: "#{MANAGEMENT}/rotate", generation: issued.fetch("generation"))
    assert_response :created
    feed(rotated.fetch("url"))
    assert_response :ok
    replacement_body = response.body
    feed(issued.fetch("url"))
    assert_denial

    mutate(:delete, generation: issued.fetch("generation"))
    assert_response :conflict
    feed(rotated.fetch("url"))
    assert_equal replacement_body, response.body

    2.times do
      assert_equal false, mutate(:delete, generation: rotated.fetch("generation")).fetch("active")
      assert_response :ok
    end
    mutate(:post, generation: rotated.fetch("generation"))
    assert_response :conflict
    feed(rotated.fetch("url"))
    assert_denial
    head URI(rotated.fetch("url")).request_uri
    assert_response :not_found
    assert_private
    assert_empty response.body
  end

  test "management uses the selected membership role and never trusts a supplied holder or school" do
    assert_equal false, status(slug: @other.slug).fetch("available")
    get MANAGEMENT, headers: auth(slug: "foreign-school")
    assert_response :forbidden
    initial = status.fetch("generation")
    post MANAGEMENT, params: { generation: initial, school_id: @other.id, user_id: @admin.id }, headers: auth, as: :json
    assert_response :created
    assert_equal [ [ @school.id, @learner.id ] ], CalendarSubscription.pluck(:school_id, :user_id)

    observer = person("calendar-observer", :student)
    membership(observer, @school, role: :observer)
    get MANAGEMENT, headers: auth(user: observer)
    assert_response :forbidden
  end

  test "calendar route variants reject format suffixes with private headers" do
    generation = status.fetch("generation")
    headers = auth.merge("If-None-Match" => "*", "If-Modified-Since" => 1.day.from_now.httpdate)

    assert_no_difference "CalendarSubscription.count" do
      [ [ :get, MANAGEMENT ], [ :post, MANAGEMENT ], [ :delete, MANAGEMENT ],
        [ :post, "#{MANAGEMENT}/rotate" ] ].each do |method, path|
        public_send(method, "#{path}.json", params: { generation: generation }, headers: headers, as: :json)
        assert_equal 404, response.status
        assert_private
      end
    end

    [ "#{FEED}.json", FEED.sub(".ics", ".json") ].each do |path|
      feed("#{path}?token=#{SecureRandom.urlsafe_base64(32)}", headers: headers)
      assert_response :not_found
      assert_private
    end
  end

  test "failed rotation leaves the existing link valid" do
    existing = issue
    configured_origin = ENV["CALENDAR_FEED_ORIGIN"]
    ENV["CALENDAR_FEED_ORIGIN"] = "http://calendar-api.example.test"
    mutate(:post, path: "#{MANAGEMENT}/rotate", generation: existing.fetch("generation"))
    assert_response :not_found
    assert_equal({ "available" => false, "active" => false, "generation" => nil }, status)

    ENV["CALENDAR_FEED_ORIGIN"] = configured_origin
    assert_equal existing.fetch("generation"), status.fetch("generation")
    feed(existing.fetch("url"))
    assert_response :ok
    assert_equal 1, CalendarSubscription.active.where(user: @learner).count
  end

  test "a known link can still be revoked while the feed origin is unconfigured" do
    existing = issue
    ENV.delete("CALENDAR_FEED_ORIGIN")

    assert_equal({ "available" => false, "active" => false, "generation" => nil },
      mutate(:delete, generation: existing.fetch("generation")))
    assert_response :ok
    assert_empty CalendarSubscription.active.where(user: @learner)
  end

  test "the feed projects assigned work with stable IDs across date edits and rotation" do
    _other_cohort, _other_enrollment, foreign, = cohort_deadline(@other, "Foreign private", user: @learner)
    _unrelated, _other_student, unrelated, = cohort_deadline(@school, "Unrelated private", user: @admin)
    _distant_cohort, _distant_enrollment, distant, = cohort_deadline(@school, "Out of window", user: @learner, at: 370.days.from_now)
    _unassigned_cohort, _unassigned_enrollment, unassigned, = cohort_deadline(@school, "Unassigned private", user: @learner, assigned: false)
    issued = issue
    feed(issued.fetch("url"), headers: auth(slug: @other.slug).merge("If-None-Match" => "*", "If-Modified-Since" => 1.day.from_now.httpdate))
    assert_response :ok
    assert_private
    assert_equal "text/calendar; charset=utf-8", response.headers["Content-Type"]

    body = response.body
    assert_equal 1, body.scan("BEGIN:VEVENT").size
    assert_includes body, "Foundations · Week 1 submissions due"
    assert_includes body, "URL:https://class.example.test/cohorts/#{@cohort.id}?school_slug=#{@school.slug}"
    [ foreign, unrelated, distant, unassigned ].each do |window|
      refute_includes body, window.curriculum_module.name
    end
    refute_match(/(?<!\r)\n/, body)
    uid = event_uid(body)

    original = calendar_events(body).sole
    @window.update!(submissions_close_at: 3.days.from_now, updated_at: 2.seconds.from_now)
    feed(issued.fetch("url"))
    assert_response :ok
    moved = calendar_events.sole
    assert_equal original.fetch("UID"), moved.fetch("UID")
    assert_operator moved.fetch("SEQUENCE").to_i, :>, original.fetch("SEQUENCE").to_i
    assert_equal calendar_time(@window.updated_at), moved.fetch("LAST-MODIFIED")
    refute moved.key?("DTEND")

    rotated = mutate(:post, path: "#{MANAGEMENT}/rotate", generation: issued.fetch("generation"))
    feed(rotated.fetch("url"))
    assert_response :ok
    assert_equal uid, event_uid(response.body)
    assert_includes response.body, "DTSTART:#{@window.submissions_close_at.utc.strftime('%Y%m%dT%H%M%SZ')}"
    head URI(rotated.fetch("url")).request_uri
    assert_response :ok
    assert_private
    assert_empty response.body
  end

  test "hostile text is escaped and folded without splitting UTF-8" do
    @window.curriculum_module.update!(name: "学" * 36 + "\r\nATTENDEE:intruder,here;now\\later")
    feed(issue.fetch("url"))
    assert_response :ok
    assert response.body.valid_encoding?
    assert response.body.split("\r\n").all? { |line| line.bytesize <= 75 }
    unfolded = response.body.gsub("\r\n ", "")
    assert_includes unfolded, "学" * 36 + '\nATTENDEE:intruder\,here\;now\\\\later'
    refute_includes unfolded, "\r\nATTENDEE:"
  end

  test "the feed includes both window endpoints and omits events just outside them" do
    travel_to(Time.current) do
      first = 30.days.ago
      last = 366.days.from_now
      @window.update!(submissions_close_at: first)
      cohort_deadline(@school, "Last day", user: @learner, at: last)
      cohort_deadline(@school, "Too old", user: @learner, at: first - 1.second)
      cohort_deadline(@school, "Too far ahead", user: @learner, at: last + 1.second)

      feed(issue.fetch("url"))
      assert_response :ok
      assert_equal [ last, first ].map { |at| at.utc.strftime("%Y%m%dT%H%M%SZ") },
        response.body.scan(/^DTSTART:(.*)\r$/).flatten
    end
  end

  test "each learner receives their own meeting and the active teaching sessions for their school and cohort" do
    travel_to(Time.utc(2027, 3, 3, 18)) do
      reset_cohort_deadline_dates

      @admin.update!(first_name: "Synthetic", last_name: "Host")
      other_learner = person("calendar-classmate", :student)
      membership(other_learner, @school)
      other_enrollment = @cohort.enrollments.create!(user: other_learner, curriculum_id: @cohort.curriculum_id)
      config = @cohort.create_private_meeting_config!(instructor: @admin)
      first_slot = next_meeting_day_at_noon(config)
      own = book_meeting(config, @enrollment, at: first_slot)
      other = book_meeting(config, other_enrollment, at: first_slot + 2.hours)
      add_session(@cohort, "Live class https://join.example.test/session", kind: :live_class, at: 6.hours.from_now)
      add_session(@cohort, "Office hours", at: 7.hours.from_now)
      add_session(@cohort, "Inactive", at: 8.hours.from_now, active: false)
      add_session(@cohort, "Out of range", at: 367.days.from_now)
      unrelated, = cohort_deadline(@school, "Other cohort", user: @admin)
      add_session(unrelated, "Unrelated session", at: 9.hours.from_now)
      foreign, = cohort_deadline(@other, "Foreign cohort", user: @learner)
      add_session(foreign, "Foreign session", at: 10.hours.from_now)

      own_url = issue.fetch("url")
      other_url = issue(user: other_learner).fetch("url")
      [ [ own_url, own ], [ other_url, other ] ].each do |url, booking|
        feed(url)
        assert_response :ok
        assert_private
        rows = calendar_events.index_by { |event| event.fetch("SUMMARY") }
        expected = [ "1:1 Meeting", "Live class", "Office hours" ]
        expected << "Foundations · Week 1 submissions due" if booking == own
        assert_equal expected.sort, rows.keys.sort
        assert_equal expected.size, calendar_events.size

        meeting = rows.fetch("1:1 Meeting")
        assert_equal calendar_time(booking.starts_at), meeting.fetch("DTSTART")
        assert_equal calendar_time(booking.ends_at), meeting.fetch("DTEND")
        assert_equal "https://class.example.test/meetings?cohort_id=#{@cohort.id}&booking_id=#{booking.id}&school_slug=#{@school.slug}", meeting.fetch("URL")
        assert_equal %w[DTEND DTSTAMP DTSTART LAST-MODIFIED SEQUENCE SUMMARY UID URL], meeting.keys.sort
        [ "Live class", "Office hours" ].each do |title|
          assert_equal "https://class.example.test/dashboard?cohort_id=#{@cohort.id}&school_slug=#{@school.slug}", rows.fetch(title).fetch("URL")
        end
        refute_match(/join\.example\.test|Synthetic Host|Private description|ATTENDEE|DESCRIPTION|LOCATION/, response.body)
      end
    end
  end

  test "rescheduling keeps a meeting UID and cancellation or lost visibility removes events" do
    travel_to(Time.utc(2027, 3, 3, 18)) do
      reset_cohort_deadline_dates

      config = @cohort.create_private_meeting_config!(instructor: @admin)
      meeting = book_meeting(config, @enrollment, at: next_meeting_day_at_noon(config))
      session = add_session(@cohort, "Open office hours", at: 8.hours.from_now)
      url = issue.fetch("url")
      feed(url)
      assert_response :ok
      original = calendar_events.find { |event| event["SUMMARY"] == "1:1 Meeting" }
      moved_at = meeting.starts_at + 2.hours
      meeting.update!(starts_at: moved_at, ends_at: moved_at + config.duration_minutes.minutes, updated_at: 2.seconds.from_now)
      feed(url)
      assert_response :ok
      moved = calendar_events.find { |event| event["SUMMARY"] == "1:1 Meeting" }
      assert_equal original.fetch("UID"), moved.fetch("UID")
      assert_operator moved.fetch("SEQUENCE").to_i, :>, original.fetch("SEQUENCE").to_i
      assert_equal calendar_time(moved_at), moved.fetch("DTSTART")

      @admin.school_memberships.find_by!(school: @school).update!(state: :revoked)
      @cohort.update!(settings: { features: { office_hours: false } })
      feed(url)
      assert_response :ok
      assert_equal [ "Foundations · Week 1 submissions due" ], calendar_events.pluck("SUMMARY")

      @admin.school_memberships.find_by!(school: @school).update!(state: :active)
      @cohort.update!(settings: { features: { private_meetings: false } })
      feed(url)
      assert_response :ok
      assert_equal [ "Foundations · Week 1 submissions due", "Open office hours" ], calendar_events.pluck("SUMMARY").sort

      @cohort.update!(settings: {})
      meeting.update!(status: :canceled)
      session.update!(active: false)
      feed(url)
      assert_response :ok
      assert_equal [ "Foundations · Week 1 submissions due" ], calendar_events.pluck("SUMMARY")
    end
  end

  test "a session that loses visibility during refresh is withheld from that response" do
    session = add_session(@cohort, "Scheduled class", kind: :live_class, at: 2.hours.from_now)
    url = issue.fetch("url")
    serialize = CalendarIcalendar.method(:serialize)
    change_visibility = lambda do |events|
      assert_includes events.map(&:title), session.title
      @settings.update!(features: @settings.features.merge("office_hours" => false))
      serialize.call(events)
    end

    CalendarIcalendar.stub(:serialize, change_visibility) { feed(url) }
    assert_denial
    feed(url)
    assert_response :ok
    assert_equal [ "Foundations · Week 1 submissions due" ], calendar_events.pluck("SUMMARY")
  end

  test "a Chicago class keeps each weekly UID when moved and its wall time across both clock changes" do
    travel_to(Time.utc(2027, 3, 1, 12)) do
      reset_cohort_deadline_dates
      zone = Time.find_zone!("America/Chicago")
      start = zone.local(2027, 3, 7, 18)
      series = add_session(@cohort, "Weekly class", at: start, kind: :live_class, recurrence: :weekly)
      assert_equal "America/Chicago", series.timezone
      url = issue.fetch("url")
      feed(url)
      assert_response :ok
      original = calendar_events.select { |event| event["SUMMARY"] == "Weekly class" }
      assert_equal %w[20270308T000000Z 20270314T230000Z], original.first(2).pluck("DTSTART")
      assert_includes original.pluck("DTSTART"), "20271031T230000Z"
      assert_includes original.pluck("DTSTART"), "20271108T000000Z"
      assert original.all? { |event| Time.strptime(event.fetch("DTSTART"), "%Y%m%dT%H%M%S%z").in_time_zone(zone).hour == 18 }

      series.update!(starts_at: start + 1.hour, ends_at: start + 2.hours, updated_at: 2.seconds.from_now)
      feed(url)
      assert_response :ok
      moved = calendar_events.select { |event| event["SUMMARY"] == "Weekly class" }
      assert_equal original.pluck("UID"), moved.pluck("UID")
      assert_equal moved.size, moved.pluck("UID").uniq.size
      assert_operator moved.first.fetch("SEQUENCE").to_i, :>, original.first.fetch("SEQUENCE").to_i
      assert_equal [ calendar_time(series.updated_at) ], moved.pluck("LAST-MODIFIED").uniq
      assert_equal %w[20270308T010000Z 20270315T000000Z], moved.first(2).pluck("DTSTART")
      assert_includes moved.pluck("DTSTART"), "20271108T010000Z"
      assert_equal "20270308T020000Z", moved.first.fetch("DTEND")
    end
  end

  test "the paused enrollment feed only includes lessons in the frozen library" do
    mod = @window.curriculum_module
    mod.update!(total_days: 14)
    later_lesson = mod.lessons.create!(title: "Later work", release_day: 8)
    later_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)
    @cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 2, submissions_close_at: 4.days.from_now)
    url = issue.fetch("url")

    @enrollment.update!(status: :paused)
    assert_equal [ @lesson.id ], @enrollment.reload.paused_lesson_ids
    assert_equal @enrollment.paused_at, @enrollment.paused_library_cutoff_at
    later_lesson.update!(published: true)

    feed(url)
    assert_response :ok
    assert_equal [ "Foundations · Week 1 submissions due" ], response.body.scan(/^SUMMARY:(.*)\r$/).flatten

    @enrollment.update!(status: :active)
    feed(url)
    assert_response :ok
    assert_includes response.body, "SUMMARY:Foundations · Week 2 submissions due"
  end

  test "effective personal lesson extensions do not disclose another learner's dates" do
    second_lesson = @window.curriculum_module.lessons.create!(title: "Other work", release_day: 1, published: true)
    second_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)
    exception = LearnerExtension.create!(enrollment: @enrollment, scope: :lesson, lesson: @lesson,
      granted_by: @admin, granted_at: Time.current, reason: "Test extension", submissions_close_at: 4.days.from_now)
    second_learner = person("calendar-classmate", :student)
    membership(second_learner, @school)
    second_enrollment = @cohort.enrollments.create!(user: second_learner, school_id: @school.id, curriculum_id: @cohort.curriculum_id)
    ModuleAssignment.find_or_create_by!(enrollment: second_enrollment, curriculum_module: @window.curriculum_module)
    LearnerExtension.create!(enrollment: second_enrollment, scope: :lesson, lesson: @lesson,
      granted_by: @admin, granted_at: Time.current, reason: "Test extension", submissions_close_at: 12.days.from_now)

    url = issue.fetch("url")
    feed(url)
    assert_response :ok
    assert_equal 2, response.body.scan("BEGIN:VEVENT").size
    assert_includes response.body, "SUMMARY:Practice due"
    assert_includes response.body, "DTSTART:#{exception.submissions_close_at.utc.strftime('%Y%m%dT%H%M%SZ')}"
    refute_includes response.body, 12.days.from_now.utc.strftime("%Y%m%dT%H%M")

    exception.update!(removed_at: Time.current)
    feed(url)
    assert_response :ok
    assert_equal 1, response.body.scan("BEGIN:VEVENT").size
  end

  test "eligibility loss removes only affected cohorts and an entitled empty feed succeeds" do
    _cohort, second, = cohort_deadline(@school, "Second cohort", user: @learner, assigned: false)
    url = issue.fetch("url")
    @enrollment.update!(status: :dropped)
    feed(url)
    assert_response :ok
    refute_includes response.body, "BEGIN:VEVENT"
    second.update!(access_expires_at: 1.minute.ago)
    feed(url)
    assert_denial
  end

  test "a lesson extension updates the firm personal-plan deadline in place" do
    @cohort.update!(course_delivery: "guided", learner_pace_weeks: [ 3, 6 ])
    @lesson.update!(lesson_type: :project)
    plan = @enrollment.create_learning_plan!(title: "Personal plan", active: true, source: "learner_pace",
      pace_weeks: 3, target_date: 10.days.from_now.to_date)
    url = issue.fetch("url")
    feed(url)
    assert_response :ok
    uid = event_uid(response.body)
    assert uid
    previous_revision = response.body[/LAST-MODIFIED:(.*)\r$/, 1]

    travel 2.seconds do
      extension = LearnerExtension.create!(enrollment: @enrollment, scope: :lesson, lesson: @lesson,
        granted_by: @admin, granted_at: Time.current, reason: "Test extension",
        submissions_close_at: (plan.target_date + 2).in_time_zone(@school.time_zone).end_of_day)

      feed(url)
      assert_response :ok
      assert_equal uid, event_uid(response.body)
      assert_operator response.body[/LAST-MODIFIED:(.*)\r$/, 1], :>, previous_revision
      assert_includes response.body, "DTSTART:#{extension.submissions_close_at.utc.strftime('%Y%m%dT%H%M%SZ')}"
    end
  end

  test "refresh queries stay flat as the holder gains more authorized deadlines" do
    url = issue.fetch("url")
    baseline = count_queries { feed(url) }
    assert_response :ok
    4.times { |index| cohort_deadline(@school, "Added module #{index}", user: @learner) }

    assert_equal baseline, count_queries { feed(url) }
    assert_response :ok
    assert_equal 5, response.body.scan("BEGIN:VEVENT").size
  end

  test "partial uniqueness keeps one active learner link and one active staff link per cohort" do
    active = CalendarSubscription.create!(school: @school, user: @learner, token_digest: SecureRandom.hex(32))
    staff = CalendarSubscription.create!(school: @school, user: @learner, cohort: @cohort, token_digest: SecureRandom.hex(32))
    [ active, staff ].each do |link|
      assert_raises ActiveRecord::RecordNotUnique do
        CalendarSubscription.transaction(requires_new: true) do
          CalendarSubscription.create!(school: @school, user: @learner, cohort_id: link.cohort_id, token_digest: SecureRandom.hex(32))
        end
      end
      link.update!(revoked_at: Time.current)
      assert CalendarSubscription.create!(school: @school, user: @learner, cohort_id: link.cohort_id, token_digest: SecureRandom.hex(32))
    end
  end

  test "unknown, invalid, revoked, disabled and deletion-blocked credentials have identical responses" do
    unknown = "#{FEED}?token=#{SecureRandom.urlsafe_base64(32)}"
    feed(unknown)
    expected = denial_fingerprint
    issued = issue
    url = issued.fetch("url")
    @settings.update!(features: {})
    [ url, "#{FEED}?token=bad", "#{URI(url).request_uri}&token=duplicate" ].each do |candidate|
      feed(candidate)
      assert_equal expected, denial_fingerprint
    end

    @settings.update!(features: { "calendar_subscriptions" => true })
    mutate(:delete, generation: issued.fetch("generation"))
    feed(url)
    assert_equal expected, denial_fingerprint

    replacement = issue.fetch("url")
    DataDeletionRequest.insert!({ user_id: @learner.id, status: :completed }) # Historical exclusion check.
    feed(replacement)
    assert_equal expected, denial_fingerprint
  end

  test "the signed-in deletion request revokes every school and blocking states prevent issue or rotate" do
    other_cohort, = cohort_deadline(@other, "Other deadline", user: @learner)
    existing = issue
    staff = CalendarSubscription.create!(school: @other, cohort: other_cohort, user: @learner, token_digest: SecureRandom.hex(32))
    other = CalendarSubscription.create!(school: @other, user: @learner, token_digest: SecureRandom.hex(32))

    post "/api/v1/data_deletion_requests", headers: auth.except("X-School-Slug")
    assert_response :created
    request = @learner.data_deletion_requests.first!
    assert staff.reload.revoked_at
    assert other.reload.revoked_at

    %i[pending processing completed].each do |state|
      request.update!(status: state, retention_note: "Completed") unless request.status == state.to_s
      assert_equal false, status.fetch("available")
      mutate(:post, generation: existing.fetch("generation"))
      assert_response :not_found
      mutate(:post, path: "#{MANAGEMENT}/rotate", generation: existing.fetch("generation"))
      assert_response :not_found
      mutate(:delete, generation: existing.fetch("generation"))
      assert_response :not_found
      feed(existing.fetch("url"))
      assert_denial
      # Completion also cleans a historical or otherwise out-of-band link.
      other.update_column(:revoked_at, nil) if state == :processing
    end
    assert other.reload.revoked_at
  end

  test "a decline allows only a newly issued bearer and a rolled back request leaves the old one active" do
    existing = issue
    request = nil
    DataDeletionRequest.transaction(requires_new: true) do
      request = @learner.data_deletion_requests.create!
      assert_empty @learner.calendar_subscriptions.active
      raise ActiveRecord::Rollback
    end
    refute request.persisted?
    feed(existing.fetch("url"))
    assert_response :ok

    request = @learner.data_deletion_requests.create!(status: :processing)
    request.update!(status: :declined, retention_note: "Declined")
    fresh = issue
    feed(existing.fetch("url"))
    assert_denial
    feed(fresh.fetch("url"))
    assert_response :ok
  end

  test "school directory revocation is local to the school and stays revoked after access is restored" do
    @other.school_memberships.find_by!(user: @learner).update!(role: :student)
    cohort_deadline(@other, "Other deadline", user: @learner)
    old = issue.fetch("url")
    other = issue(slug: @other.slug).fetch("url")
    directory = SchoolDirectory.new(SchoolContext.resolve(user: @admin, selector: @school.slug))

    directory.revoke(@learner.id)
    assert @learner.calendar_subscriptions.find_by!(school: @school).revoked_at
    directory.restore(@learner.id)
    @membership.reload.update!(state: :active)
    feed(old)
    assert_denial
    feed(other)
    assert_response :ok
  end

  test "school directory role changes revoke the learner link only in that school" do
    @other.school_memberships.find_by!(user: @learner).update!(role: :student)
    cohort_deadline(@other, "Other deadline", user: @learner)
    old = issue.fetch("url")
    other = issue(slug: @other.slug).fetch("url")
    directory = SchoolDirectory.new(SchoolContext.resolve(user: @admin, selector: @school.slug))

    directory.update(@learner.id, role: "instructor")
    assert @membership.reload.instructor?
    assert @learner.calendar_subscriptions.find_by!(school: @school).revoked_at
    directory.update(@learner.id, role: "student")
    feed(old)
    assert_denial
    feed(other)
    assert_response :ok
  end

  test "archiving the account revokes subscriptions in every school" do
    @other.school_memberships.find_by!(user: @learner).update!(role: :student)
    cohort_deadline(@other, "Other deadline", user: @learner)
    urls = [ issue.fetch("url"), issue(slug: @other.slug).fetch("url") ]

    @learner.archive!
    assert_empty @learner.calendar_subscriptions.active
    @learner.unarchive!
    urls.each do |url|
      feed(url)
      assert_denial
    end
  end

  test "unrelated school settings retain calendar subscriptions and explicit values can turn them off" do
    headers = auth(user: @admin)
    url = issue.fetch("url")
    patch "/api/v1/feature_settings", params: { features: { recordings: false } }, headers: headers, as: :json
    assert_response :ok
    assert_equal true, @settings.reload.features.fetch("calendar_subscriptions")
    assert_equal false, @settings.features.fetch("recordings")
    feed(url)
    assert_response :ok

    [ false, nil ].each do |value|
      @settings.update!(features: @settings.features.merge("calendar_subscriptions" => true))
      patch "/api/v1/feature_settings", params: { features: { calendar_subscriptions: value } }, headers: headers, as: :json
      assert_response :ok
      assert_equal false, response.parsed_body.dig("features", "calendar_subscriptions")
      expected = value.nil? ? {} : { "calendar_subscriptions" => value }
      assert_equal expected, @settings.reload.features.slice("calendar_subscriptions")
    end
  end

  test "disabled and legacy school contexts preserve ordinary feature payloads and have no feed" do
    cohort_deadline(@legacy, "Legacy work", user: @learner)
    @settings.update!(features: {})
    assert_equal({ "available" => false, "active" => false, "generation" => nil }, status(slug: @legacy.slug))
    assert_equal false, status.fetch("available")
    refute FeatureSwitches.for_client(FeatureSwitches::DEFAULTS).key?("calendar_subscriptions")

    patch "/api/v1/cohorts/#{@cohort.id}/feature_settings", params: { features: { calendar_subscriptions: true } }, headers: auth(user: @admin), as: :json
    assert_response :unprocessable_entity
    @cohort.update!(settings: { features: { calendar_subscriptions: true } })
    assert_equal false, status.fetch("available")
    assert_equal false, FeatureSwitches.for(cohort: @cohort, school: FeatureSwitches::DEFAULTS).fetch("calendar_subscriptions")

    legacy_token = SecureRandom.urlsafe_base64(32)
    CalendarSubscription.create!(school: @legacy, user: @learner, token_digest: Digest::SHA256.hexdigest(legacy_token))
    feed("#{FEED}?token=#{legacy_token}")
    assert_denial

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    assert_equal false, status(slug: nil).fetch("available")
    feed("#{FEED}?token=#{legacy_token}")
    assert_denial
  end

  test "IP and digest limits apply before database reads without disclosing validity" do
    url = issue.fetch("url")
    unknown = "#{FEED}?token=#{SecureRandom.urlsafe_base64(32)}"
    3.times do |index|
      feed(url, headers: provider_ip(index))
      assert_response :ok
    end
    miss_queries = capture_queries { feed(unknown) }
    assert_denial
    assert_equal 1, miss_queries.size
    assert_includes miss_queries.first, "calendar_subscriptions"
    assert_empty capture_queries { feed("#{FEED}?token=invalid") }
    assert_denial

    9.times { feed(url) }
    11.times { feed(unknown) }
    throttles = [ url, unknown ].map do |candidate|
      assert_empty capture_queries { feed(candidate, headers: provider_ip(9)) }
      assert_response :too_many_requests
      assert_private
      [ response.body, response.headers["Retry-After"] ]
    end
    assert_equal throttles.first, throttles.last
    head URI(url).request_uri
    assert_response :too_many_requests
    assert_private
    assert_empty response.body

    ApiRateLimits::STORE.clear
    120.times { feed("#{FEED}?malformed", headers: provider_ip(1)) }
    assert_empty capture_queries { feed(url, headers: provider_ip(1)) }
    assert_response :too_many_requests
    feed(url, headers: provider_ip(2))
    assert_response :ok

    120.times { ApiRateLimits.rate_limit_exceeded?(:calendar_feed_ip, key: "203.0.113.9") }
    feed(url, headers: provider_ip(3).merge("REMOTE_ADDR" => "203.0.113.9"))
    assert_response :too_many_requests
  end

  test "the bearer is scrubbed before request logging and cache instrumentation" do
    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    details = []
    capture = lambda do |*args|
      request = args.last[:request]
      details << [ request.original_fullpath, request.query_string, request.env["REQUEST_URI"] ] if request
    end
    cache_keys = []
    cache_capture = ->(*args) { cache_keys << args.last[:key] }
    Rails.logger.broadcast_to(logger)
    ActiveSupport::Notifications.subscribed(capture, "start_processing.action_controller") do
      ActiveSupport::Notifications.subscribed(cache_capture, "cache_increment.active_support") do
        url = issue.fetch("url")
        token = URI.decode_www_form(URI(url).query).to_h.fetch("token")
        feed(url)
        assert_response :ok
        feed("#{URI(url).request_uri}&token=invalid")
        assert_denial
        refute_includes log.string, token
        refute_includes details.flatten.join(" "), token
        refute_includes cache_keys.join(" "), token
        assert_includes cache_keys.join(" "), Digest::SHA256.hexdigest(token)
        assert_includes log.string, FEED
      end
    end
  ensure
    Rails.logger.stop_broadcasting_to(logger) if logger
  end

  test "teaching subscriptions require selected-school admin access or a teaching assignment" do
    instructor = teaching_instructor
    unassigned = person("calendar-unassigned", :admin)
    membership(unassigned, @school, role: :instructor)
    membership(instructor, @other, role: :admin)
    observer = person("calendar-observer", :admin)
    membership(observer, @school, role: :observer)
    path = teaching_path

    [ unassigned, @learner ].each do |denied|
      assert_equal false, status(user: denied, path: path).fetch("available")
      mutate(:post, generation: nil, user: denied, path: path)
      assert_response :not_found
      assert_private
    end
    mutate(:post, generation: nil, user: observer, path: path)
    assert_response :forbidden
    assert_private

    assert_equal false, status(user: instructor, slug: @other.slug, path: path).fetch("available")
    foreign, = cohort_deadline(@other, "Foreign cohort", user: @learner)
    assert_equal false, status(user: instructor, path: teaching_path(foreign)).fetch("available")

    assert_no_difference "CalendarSubscription.count" do
      get path, headers: auth(user: instructor)
      assert_private
      refute response.parsed_body.key?("url")
      get path + ".json", headers: auth(user: instructor)
      assert_response :not_found
      assert_private
    end

    issue(user: instructor, path: path)
    issue(user: @admin, path: path)
    assert_equal [ instructor.id, @admin.id ].sort, CalendarSubscription.active.where(cohort: @cohort).pluck(:user_id).sort
  end

  test "a learner cannot revoke a teaching calendar subscription" do
    travel_to(Time.utc(2027, 3, 3, 18)) do
      @cohort.update!(start_date: LearningCalendar.today(school_id: @school.id) - 7)
      generation = status.fetch("generation")

      assert_equal({ "error" => "Calendar subscription unavailable" },
        mutate(:delete, generation: generation, path: teaching_path))
      assert_response :not_found
      assert_private
    end
  end

  test "a stale generation cannot rotate a teaching calendar subscription" do
    travel_to(Time.utc(2027, 3, 3, 18)) do
      @cohort.update!(start_date: LearningCalendar.today(school_id: @school.id) - 7)
      instructor = teaching_instructor
      path = teaching_path
      stale_generation = status(user: instructor, path: path).fetch("generation")
      issued = mutate(:post, generation: stale_generation, user: instructor, path: path)
      assert_response :created

      assert_equal({ "error" => "Calendar subscription changed" },
        mutate(:post, generation: stale_generation, user: instructor, path: "#{path}/rotate"))
      assert_response :conflict
      assert_private
      assert_equal issued.fetch("generation"), status(user: instructor, path: path).fetch("generation")
    end
  end

  test "teaching link generations are scoped to their cohort and support rotation and revocation" do
    instructor = teaching_instructor
    path = teaching_path
    another, = cohort_deadline(@school, "Second class", user: @learner)
    another_path = teaching_path(another)
    another.cohort_instructor_assignments.create!(user: instructor)

    generation = status(user: instructor, path: path).fetch("generation")
    mutate(:post, generation: generation, user: instructor, path: another_path)
    assert_response :conflict
    first = issue(user: instructor, path: path)
    second = issue(user: instructor, path: another_path)
    rotated = mutate(:post, generation: first.fetch("generation"), user: instructor, path: path + "/rotate")
    assert_response :created
    feed(first.fetch("url"))
    assert_denial

    mutate(:delete, generation: first.fetch("generation"), user: instructor, path: path)
    assert_response :conflict
    feed(rotated.fetch("url"))
    assert_response :ok
    mutate(:delete, generation: rotated.fetch("generation"), user: instructor, path: path)
    assert_response :ok
    feed(rotated.fetch("url"))
    assert_denial
    feed(second.fetch("url"))
    assert_response :ok
  end

  test "assignment removal revokes the teaching link and reassigning does not restore it" do
    instructor = teaching_instructor
    url = issue(user: instructor, path: teaching_path).fetch("url")
    delete "/api/v1/cohorts/#{@cohort.id}/instructor_assignments/#{instructor.id}", headers: auth(user: @admin)
    assert_response :no_content
    assert_predicate CalendarSubscription.find_by!(user: instructor, cohort: @cohort).revoked_at, :present?
    assert_equal false, status(user: instructor, path: teaching_path).fetch("available")
    feed(url)
    assert_denial

    @cohort.cohort_instructor_assignments.create!(user: instructor)
    assert_equal false, status(user: instructor, path: teaching_path).fetch("active")
    feed(url)
    assert_denial
  end

  [
    [ :admin, :instructor ],
    [ :admin, :student ],
    [ :instructor, :student ],
    [ :instructor, :observer ],
    [ :instructor, :revoked ]
  ].each do |original_role, new_role|
    test "teaching links are revoked only in the affected school when #{original_role} becomes #{new_role}" do
      travel_to(Time.utc(2027, 3, 3, 18)) do
        staff = person("calendar-staff-role-change", original_role)
        local_membership = membership(staff, @school, role: original_role)
        membership(staff, @other, role: :admin)
        local, = cohort_deadline(@school, "Local class", user: @learner,
          start_date: LearningCalendar.today(school_id: @school.id))
        foreign, = cohort_deadline(@other, "Other class", user: @learner,
          start_date: LearningCalendar.today(school_id: @other.id))
        assignment = local.cohort_instructor_assignments.create!(user: staff) if original_role == :instructor
        local_url = issue(user: staff, path: teaching_path(local)).fetch("url")
        foreign_url = issue(user: staff, path: teaching_path(foreign), slug: @other.slug).fetch("url")
        feed(local_url)
        assert_response :ok
        local_link = staff.calendar_subscriptions.find_by!(cohort: local)
        foreign_link = staff.calendar_subscriptions.find_by!(cohort: foreign)

        # Observer conversion requires removing the assignment. Bypass its revoke callback
        # so this case checks the directory's own revocation write.
        assignment.delete if new_role == :observer
        assert_nil local_link.reload.revoked_at

        directory = SchoolDirectory.new(SchoolContext.resolve(user: @admin, selector: @school.slug))
        if new_role == :revoked
          directory.revoke(staff.id)
          assert_predicate local_membership.reload, :revoked?
        else
          directory.update(staff.id, role: new_role.to_s)
          assert_equal new_role.to_s, local_membership.reload.role
        end

        assert_predicate local_link.reload.revoked_at, :present?
        assert_nil foreign_link.reload.revoked_at
        feed(local_url)
        assert_denial
        feed(foreign_url)
        assert_response :ok
      end
    end
  end

  test "staff feed refresh checks assignment loss and the school switch independently of revocation writes" do
    instructor = teaching_instructor
    url = issue(user: instructor, path: teaching_path).fetch("url")
    @settings.update!(features: { "calendar_subscriptions" => false })
    feed(url)
    assert_denial

    @settings.update!(features: { "calendar_subscriptions" => true })
    @cohort.cohort_instructor_assignments.where(user: instructor).delete_all
    feed(url)
    assert_denial
  end

  test "a deletion request blocks staff links across schools through completion" do
    instructor = teaching_instructor
    membership(instructor, @other, role: :admin)
    foreign, = cohort_deadline(@other, "Different class", user: @learner)
    first = issue(user: instructor, path: teaching_path)
    second = issue(user: instructor, path: teaching_path(foreign), slug: @other.slug)

    request = instructor.data_deletion_requests.create!
    %i[pending processing completed].each do |state|
      request.update!(status: state, retention_note: "Test retention note") unless request.status == state.to_s
      [ first, second ].each do |link|
        feed(link.fetch("url"))
        assert_denial
      end
      assert_empty CalendarSubscription.active.where(user: instructor)
      assert_equal false, status(user: instructor, path: teaching_path).fetch("available")
      mutate(:post, path: teaching_path + "/rotate", generation: first.fetch("generation"), user: instructor)
      assert_response :not_found
    end
  end

  test "a declined staff deletion request allows a fresh link and keeps the prior link revoked" do
    instructor = teaching_instructor
    url = issue(user: instructor, path: teaching_path).fetch("url")
    request = instructor.data_deletion_requests.create!(status: :processing)
    request.update!(status: :declined, retention_note: "Declined")
    fresh = issue(user: instructor, path: teaching_path)
    feed(url)
    assert_denial
    feed(fresh.fetch("url"))
    assert_response :ok
  end

  test "staff status is unavailable without a feed origin" do
    instructor = teaching_instructor
    generation = status(user: instructor, path: teaching_path).fetch("generation")
    ENV.delete("CALENDAR_FEED_ORIGIN")
    assert_equal({ "available" => false, "active" => false, "generation" => nil },
      status(user: instructor, path: teaching_path))
    mutate(:post, generation: generation, user: instructor, path: teaching_path)
    assert_response :not_found
  end

  test "teaching feeds show shared dates and only authorized neutral meetings" do
    travel_to(Time.utc(2027, 3, 3, 18)) do
      @cohort.update!(start_date: 7.days.ago.to_date)
      @window.update!(submissions_close_at: 2.days.from_now)
      instructor = teaching_instructor
      @enrollment.learner_extensions.create!(scope: "lesson", lesson: @lesson, granted_by: @admin,
        granted_at: Time.current, reason: "Private extra time", submissions_close_at: 5.days.from_now)
      classmate = person("calendar-teaching-classmate", :student)
      membership(classmate, @school)
      other_enrollment = @cohort.enrollments.create!(user: classmate, curriculum_id: @cohort.curriculum_id)
      config = @cohort.create_private_meeting_config!(instructor: @admin)
      canceled = book_meeting(config, other_enrollment, at: 6.hours.from_now)
      canceled.update!(status: :canceled)
      unrelated_booking = book_meeting(config, other_enrollment, at: 4.hours.from_now)
      config.update!(instructor: instructor)
      hosted = book_meeting(config, @enrollment, at: 2.hours.from_now)

      add_session(@cohort, "Weekly live class", kind: :live_class, at: Time.utc(2027, 3, 7, 19),
        recurrence: :weekly, timezone: "America/Chicago")
      add_session(@cohort, "Office hours", at: 7.hours.from_now)
      add_session(@cohort, "Inactive", at: 8.hours.from_now, active: false)
      foreign, = cohort_deadline(@other, "Foreign cohort", user: @learner)
      add_session(foreign, "Foreign session", at: 10.hours.from_now)
      unrelated, = cohort_deadline(@school, "Other cohort", user: @learner)
      add_session(unrelated, "Unrelated session", at: 10.hours.from_now)

      { instructor => [ hosted ], @admin => [ hosted, unrelated_booking ] }.each do |holder, bookings|
        feed(issue(user: holder, path: teaching_path).fetch("url"), headers: auth(slug: @other.slug))
        assert_response :ok
        assert_private
        events = calendar_events.group_by { |event| event.fetch("SUMMARY") }
        assert_equal [ "1:1 Meeting", "Foundations · Week 1 submissions due", "Office hours", "Weekly live class" ], events.keys.sort
        assert_equal bookings.map { |booking| calendar_time(booking.starts_at) }, events.fetch("1:1 Meeting").pluck("DTSTART")
        assert_equal calendar_time(@window.submissions_close_at), events.fetch("Foundations · Week 1 submissions due").sole.fetch("DTSTART")
        assert_equal %w[20270307T190000Z 20270314T180000Z], events.fetch("Weekly live class").first(2).pluck("DTSTART")
        assert_equal [ "https://class.example.test/admin/cohorts/#{@cohort.id}?tab=schedule&school_slug=#{@school.slug}" ],
          calendar_events.pluck("URL").uniq
        refute_match(/join\.example\.test|calendar-teaching-classmate|Private extra time|Private description|ATTENDEE|DESCRIPTION|LOCATION/, response.body)
      end
    end
  end

  test "teaching feed refresh queries stay flat as all event sources grow" do
    travel_to(Time.utc(2027, 3, 3, 18)) do
      cohort, enrollment = cohort_deadline(@school, "Query count class", user: @learner,
        start_date: LearningCalendar.today(school_id: @school.id))
      instructor = teaching_instructor(cohort)
      config = cohort.create_private_meeting_config!(instructor: instructor, weeks: 4)
      book_meeting(config, enrollment, at: 1.day.from_now)
      add_session(cohort, "Office hours", at: 2.days.from_now)
      add_session(cohort, "Weekly class", at: 3.days.from_now, kind: :live_class, recurrence: :weekly)

      url = issue(user: instructor, path: teaching_path(cohort)).fetch("url")
      baseline = count_queries { feed(url) }
      assert_response :ok
      titles = calendar_events.pluck("SUMMARY").tally
      assert_equal 1, titles.fetch("Query count class · Week 1 submissions due")
      assert_equal 1, titles.fetch("1:1 Meeting")
      assert_equal 1, titles.fetch("Office hours")
      assert_operator titles.fetch("Weekly class"), :>, 1

      (1..3).each do |index|
        name = "Added module #{index}"
        mod = cohort.curriculum.modules.create!(name: name, school_id: @school.id, total_days: 7)
        cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1,
          submissions_close_at: (index + 2).days.from_now)
        add_session(cohort, "Office hours", at: (index + 2).days.from_now)
        add_session(cohort, "Weekly class #{index}", at: (index + 3).days.from_now, kind: :live_class, recurrence: :weekly)
        book_meeting(config, enrollment, at: (index.weeks + 1.day).from_now)
      end

      assert_equal baseline, count_queries { feed(url) }
      assert_response :ok
      titles = calendar_events.pluck("SUMMARY").tally
      assert_equal 4, titles.fetch("1:1 Meeting")
      assert_equal 4, titles.fetch("Office hours")
      (1..3).each do |index|
        assert_equal 1, titles.fetch("Added module #{index} · Week 1 submissions due")
        assert_operator titles.fetch("Weekly class #{index}"), :>, 1
      end
    end
  end

  test "holiday shifts update learner and staff feeds in place, keep personal extensions personal, and persist when holiday editing turns off" do
    @settings.update!(features: { "calendar_subscriptions" => true, "learning_skip_dates" => true })
    mod = @window.curriculum_module
    nominal_close = Time.utc(2027, 3, 16, 22, 0, 0)
    personal_lesson_close = Time.utc(2027, 3, 20, 22, 0, 0)
    personal_week_close = Time.utc(2027, 3, 19, 22, 0, 0)
    week_title = "Foundations · Week 1 submissions due"
    urls = nil
    before = nil
    after_first = nil
    after_second = nil

    travel_to(Time.utc(2027, 3, 10, 12, 0, 0)) do
      @cohort.update!(start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30))
      CohortModuleSchedule.create!(cohort: @cohort, curriculum_module: mod, start_date: Date.new(2027, 3, 15),
        school_id: @school.id, curriculum_id: @cohort.curriculum_id)
      @window.update!(submissions_close_at: nominal_close)
      second_lesson = mod.lessons.create!(title: "Checkpoint", release_day: 1, published: true)
      second_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)

      @enrollment.learner_extensions.create!(scope: "lesson", lesson: @lesson, granted_by: @admin,
        granted_at: Time.current, reason: "Personal lesson extension", submissions_close_at: personal_lesson_close)

      classmate = person("calendar-holiday-classmate", :student)
      membership(classmate, @school)
      classmate_enrollment = @cohort.enrollments.create!(user: classmate, school_id: @school.id, curriculum_id: @cohort.curriculum_id)
      ModuleAssignment.find_or_create_by!(enrollment: classmate_enrollment, curriculum_module: mod)

      week_extended = person("calendar-holiday-week-extended", :student)
      membership(week_extended, @school)
      week_extended_enrollment = @cohort.enrollments.create!(user: week_extended, school_id: @school.id, curriculum_id: @cohort.curriculum_id)
      ModuleAssignment.find_or_create_by!(enrollment: week_extended_enrollment, curriculum_module: mod)
      week_extended_enrollment.learner_extensions.create!(scope: "module", curriculum_module: mod, week_number: 1,
        granted_by: @admin, granted_at: Time.current, reason: "Personal week extension", submissions_close_at: personal_week_close)

      instructor = teaching_instructor
      urls = {
        learner: issue(user: @learner).fetch("url"),
        classmate: issue(user: classmate).fetch("url"),
        week_extended: issue(user: week_extended).fetch("url"),
        instructor: issue(user: instructor, path: teaching_path).fetch("url"),
        admin: issue(user: @admin, path: teaching_path).fetch("url")
      }

      before = urls.transform_values do |url|
        feed(url)
        assert_response :ok
        calendar_events.index_by { |event| event.fetch("SUMMARY") }
      end

      assert_equal [ week_title, "Practice due" ].sort, before.fetch(:learner).keys.sort
      assert_equal [ week_title ], before.fetch(:classmate).keys
      assert_equal [ week_title ], before.fetch(:week_extended).keys
      assert_equal [ week_title ], before.fetch(:instructor).keys
      assert_equal [ week_title ], before.fetch(:admin).keys
      assert_equal calendar_time(personal_lesson_close), before.fetch(:learner).fetch("Practice due").fetch("DTSTART")
      assert_equal calendar_time(personal_week_close), before.fetch(:week_extended).fetch(week_title).fetch("DTSTART")
      %i[learner classmate instructor admin].each do |holder|
        assert_equal calendar_time(nominal_close), before.fetch(holder).fetch(week_title).fetch("DTSTART")
      end
    end

    # First holiday shift: Monday 2027-03-15 moves Week 1 close from Mar 16 to Mar 17.
    travel_to(Time.utc(2027, 3, 10, 13, 0, 0)) do
      apply_skip_dates!(add: [ { skip_on: "2027-03-15", label: "School Holiday" } ])

      first_shifted_close = Time.utc(2027, 3, 17, 22, 0, 0)
      after_first = urls.transform_values do |url|
        feed(url)
        assert_response :ok
        calendar_events.index_by { |event| event.fetch("SUMMARY") }
      end

      %i[learner classmate instructor admin].each do |holder|
        orig = before.fetch(holder).fetch(week_title)
        moved = after_first.fetch(holder).fetch(week_title)
        assert_equal orig.fetch("UID"), moved.fetch("UID")
        assert_equal calendar_time(first_shifted_close), moved.fetch("DTSTART")
        refute moved.key?("DTEND")
        assert_operator moved.fetch("SEQUENCE").to_i, :>, orig.fetch("SEQUENCE").to_i
        assert_operator moved.fetch("LAST-MODIFIED"), :>, orig.fetch("LAST-MODIFIED")
      end
      assert_equal 2, after_first.fetch(:learner).size
      assert_equal before.fetch(:learner).fetch("Practice due").fetch("UID"), after_first.fetch(:learner).fetch("Practice due").fetch("UID")
      assert_equal calendar_time(personal_lesson_close), after_first.fetch(:learner).fetch("Practice due").fetch("DTSTART")
      assert_equal 1, after_first.fetch(:classmate).size
      assert_equal 1, after_first.fetch(:instructor).size
      assert_equal 1, after_first.fetch(:admin).size
      assert_equal calendar_time(personal_week_close), after_first.fetch(:week_extended).fetch(week_title).fetch("DTSTART")
      assert_equal before.fetch(:week_extended).fetch(week_title).fetch("UID"), after_first.fetch(:week_extended).fetch(week_title).fetch("UID")
    end

    # Second holiday shift updates the existing adjustment row and must strictly advance SEQUENCE.
    travel_to(Time.utc(2027, 3, 10, 14, 0, 0)) do
      apply_skip_dates!(cohort_id: @cohort.id, add: [ { skip_on: "2027-03-16", label: "Cohort Closure" } ])

      second_shifted_close = Time.utc(2027, 3, 18, 22, 0, 0)
      after_second = urls.transform_values do |url|
        feed(url)
        assert_response :ok
        calendar_events.index_by { |event| event.fetch("SUMMARY") }
      end

      %i[learner classmate instructor admin].each do |holder|
        prev = after_first.fetch(holder).fetch(week_title)
        moved = after_second.fetch(holder).fetch(week_title)
        assert_equal prev.fetch("UID"), moved.fetch("UID")
        assert_equal calendar_time(second_shifted_close), moved.fetch("DTSTART")
        assert_operator moved.fetch("SEQUENCE").to_i, :>, prev.fetch("SEQUENCE").to_i
        assert_operator moved.fetch("LAST-MODIFIED"), :>, prev.fetch("LAST-MODIFIED")
      end

      # Turning holiday editing off preserves the published shifted deadlines across all feeds.
      @settings.update!(features: { "calendar_subscriptions" => true, "learning_skip_dates" => false })
      %i[learner classmate instructor admin].each do |holder|
        feed(urls.fetch(holder))
        assert_response :ok
        events = calendar_events.index_by { |event| event.fetch("SUMMARY") }
        assert_equal after_second.fetch(holder).fetch(week_title), events.fetch(week_title)
      end
    end
  end

  test "an equivalent private curriculum copy preserves adjusted and frozen deadline entries and subsequent edits update them in place" do
    @settings.update!(features: { "calendar_subscriptions" => true, "learning_skip_dates" => true })
    mod = @window.curriculum_module
    source_curriculum = @cohort.curriculum
    week1_nominal = Time.utc(2027, 3, 16, 22, 0, 0)
    week2_nominal = Time.utc(2027, 3, 23, 22, 0, 0)
    personal_close = Time.utc(2027, 3, 28, 22, 0, 0)
    week1_title = "Foundations · Week 1 submissions due"
    week2_title = "Foundations · Week 2 submissions due"
    ext_title = "Week 2 Exercise due"
    learner_url = nil
    staff_url = nil
    peer_staff_url = nil
    before_copy = nil

    travel_to(Time.utc(2027, 3, 10, 12, 0, 0)) do
      mod.update!(total_days: 14)
      @cohort.update!(start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 5, 30))
      CohortModuleSchedule.create!(cohort: @cohort, curriculum_module: mod, start_date: Date.new(2027, 3, 15),
        school_id: @school.id, curriculum_id: source_curriculum.id)
      @window.update!(submissions_close_at: week1_nominal)

      week2_lesson_a = mod.lessons.create!(title: "Week 2 Exercise", release_day: 7, published: true)
      week2_lesson_a.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)
      week2_lesson_b = mod.lessons.create!(title: "Week 2 Lab", release_day: 8, published: true)
      week2_lesson_b.content_blocks.create!(block_type: :exercise, position: 0, title: "Lab", submission_type: :text_submission)
      @cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 2, submissions_close_at: week2_nominal)

      unadjusted_mod = source_curriculum.modules.create!(name: "Projects", school_id: @school.id, total_days: 7, position: 1)
      unadjusted_lesson = unadjusted_mod.lessons.create!(title: "Capstone", release_day: 0, published: true)
      unadjusted_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Capstone", submission_type: :text_submission)
      ModuleAssignment.find_or_create_by!(enrollment: @enrollment, curriculum_module: unadjusted_mod)
      CohortModuleSchedule.create!(cohort: @cohort, curriculum_module: unadjusted_mod, start_date: Date.new(2027, 4, 5),
        school_id: @school.id, curriculum_id: source_curriculum.id)
      @cohort.cohort_module_submission_windows.create!(curriculum_module: unadjusted_mod, week_number: 1,
        submissions_close_at: Time.utc(2027, 4, 9, 22, 0, 0))

      @enrollment.learner_extensions.create!(scope: "lesson", lesson: week2_lesson_a, granted_by: @admin,
        granted_at: Time.current, reason: "Personal extension", submissions_close_at: personal_close)

      # Second cohort sharing the curriculum so CurriculumCopyForCohort can fork a private copy.
      peer_cohort = Cohort.create!(name: "Peer Cohort", school_id: @school.id, curriculum: source_curriculum,
        start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 5, 30), status: :active)
      CohortModuleSchedule.create!(cohort: peer_cohort, curriculum_module: mod, start_date: Date.new(2027, 3, 15),
        school_id: @school.id, curriculum_id: source_curriculum.id)
      peer_cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1, submissions_close_at: week1_nominal)
      peer_cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 2, submissions_close_at: week2_nominal)

      instructor = teaching_instructor
      learner_url = issue(user: @learner).fetch("url")
      staff_url = issue(user: instructor, path: teaching_path).fetch("url")
      peer_staff_url = issue(user: @admin, path: teaching_path(peer_cohort)).fetch("url")
    end

    # Shift both Week 1 (to Mar 17) and Week 2 (to Mar 24) via school holidays.
    travel_to(Time.utc(2027, 3, 10, 13, 0, 0)) do
      apply_skip_dates!(add: [
        { skip_on: "2027-03-15", label: "Week 1 Holiday" },
        { skip_on: "2027-03-22", label: "Week 2 Holiday" }
      ])
    end

    # Advance past Week 1's shifted close (Mar 17) and publish an unrelated future holiday
    # so Week 1's adjustment is materialized with frozen_at while Week 2 remains movable.
    travel_to(Time.utc(2027, 3, 18, 12, 0, 0)) do
      apply_skip_dates!(add: [ { skip_on: "2027-05-01", label: "May Holiday" } ])
    end

    week1_adj = @cohort.cohort_learning_date_adjustments.find_by!(
      schedule_item_key: CohortLearningDateAdjustment.week_close_key(mod.id, 1)
    )
    week2_adj = @cohort.cohort_learning_date_adjustments.find_by!(
      schedule_item_key: CohortLearningDateAdjustment.week_close_key(mod.id, 2)
    )
    assert_predicate week1_adj.frozen_at, :present?
    assert_nil week2_adj.frozen_at

    projects_title = "Projects · Week 1 submissions due"

    travel_to(Time.utc(2027, 3, 18, 12, 30, 0)) do
      feed(learner_url)
      assert_response :ok
      learner_before = calendar_events
      feed(staff_url)
      assert_response :ok
      staff_before = calendar_events
      before_copy = {
        learner: learner_before.index_by { |event| event.fetch("SUMMARY") },
        staff: staff_before.index_by { |event| event.fetch("SUMMARY") }
      }
      assert_equal 4, learner_before.size
      assert_equal 3, staff_before.size
      assert_equal "20270317T220000Z", before_copy[:learner].fetch(week1_title).fetch("DTSTART")
      assert_equal "20270324T220000Z", before_copy[:learner].fetch(week2_title).fetch("DTSTART")
      assert_equal "20270409T220000Z", before_copy[:learner].fetch(projects_title).fetch("DTSTART")
      assert_equal "20270317T220000Z", before_copy[:staff].fetch(week1_title).fetch("DTSTART")
      assert_equal "20270324T220000Z", before_copy[:staff].fetch(week2_title).fetch("DTSTART")
      assert_equal "20270409T220000Z", before_copy[:staff].fetch(projects_title).fetch("DTSTART")
    end

    # Make an equivalent private curriculum copy for @cohort.
    travel_to(Time.utc(2027, 3, 18, 13, 0, 0)) do
      context = SchoolContext.resolve(user: @admin, selector: @school.slug)
      result = CurriculumCopyForCohort.new(
        cohort: @cohort,
        user: @admin,
        source_curriculum_id: source_curriculum.id,
        context: context
      ).copy!
      refute result.already_copied
      assert_not_equal source_curriculum.id, @cohort.reload.curriculum_id

      feed(learner_url)
      assert_response :ok
      learner_after = calendar_events
      assert_equal 4, learner_after.size
      learner_by_title = learner_after.index_by { |event| event.fetch("SUMMARY") }
      [ week1_title, week2_title, projects_title, ext_title ].each do |title|
        assert_equal before_copy[:learner].fetch(title), learner_by_title.fetch(title)
      end

      feed(staff_url)
      assert_response :ok
      staff_after = calendar_events
      assert_equal 3, staff_after.size
      staff_by_title = staff_after.index_by { |event| event.fetch("SUMMARY") }
      [ week1_title, week2_title, projects_title ].each do |title|
        assert_equal before_copy[:staff].fetch(title), staff_by_title.fetch(title)
      end
    end

    # Subsequent holiday shift and direct window edit on the copied cohort update
    # both entries in place without creating second events.
    travel_to(Time.utc(2027, 3, 18, 14, 0, 0)) do
      apply_skip_dates!(cohort_id: @cohort.id, add: [ { skip_on: "2027-03-24", label: "Copied Cohort Shift" } ])
      copied_projects_mod = @cohort.reload.curriculum.modules.find_by!(name: "Projects")
      patch "/api/v1/cohorts/#{@cohort.id}/modules/#{copied_projects_mod.id}/submission_windows",
        params: { submission_windows: [ { week_number: 1, submissions_close_at: "2027-04-12T22:00:00Z" } ] },
        headers: auth(user: @admin), as: :json
      assert_response :ok

      feed(learner_url)
      assert_response :ok
      learner_edited = calendar_events
      assert_equal 4, learner_edited.size
      learner_by_title = learner_edited.index_by { |event| event.fetch("SUMMARY") }
      assert_equal before_copy[:learner].fetch(week1_title), learner_by_title.fetch(week1_title)
      assert_equal before_copy[:learner].fetch(week2_title).fetch("UID"), learner_by_title.fetch(week2_title).fetch("UID")
      assert_equal "20270325T220000Z", learner_by_title.fetch(week2_title).fetch("DTSTART")
      assert_operator learner_by_title.fetch(week2_title).fetch("SEQUENCE").to_i, :>, before_copy[:learner].fetch(week2_title).fetch("SEQUENCE").to_i
      assert_equal before_copy[:learner].fetch(projects_title).fetch("UID"), learner_by_title.fetch(projects_title).fetch("UID")
      assert_equal "20270412T220000Z", learner_by_title.fetch(projects_title).fetch("DTSTART")
      assert_operator learner_by_title.fetch(projects_title).fetch("SEQUENCE").to_i, :>, before_copy[:learner].fetch(projects_title).fetch("SEQUENCE").to_i

      feed(staff_url)
      assert_response :ok
      staff_edited = calendar_events
      assert_equal 3, staff_edited.size
      staff_by_title = staff_edited.index_by { |event| event.fetch("SUMMARY") }
      assert_equal before_copy[:staff].fetch(week1_title), staff_by_title.fetch(week1_title)
      assert_equal before_copy[:staff].fetch(week2_title).fetch("UID"), staff_by_title.fetch(week2_title).fetch("UID")
      assert_equal "20270325T220000Z", staff_by_title.fetch(week2_title).fetch("DTSTART")
      assert_operator staff_by_title.fetch(week2_title).fetch("SEQUENCE").to_i, :>, before_copy[:staff].fetch(week2_title).fetch("SEQUENCE").to_i
      assert_equal before_copy[:staff].fetch(projects_title).fetch("UID"), staff_by_title.fetch(projects_title).fetch("UID")
      assert_equal "20270412T220000Z", staff_by_title.fetch(projects_title).fetch("DTSTART")
      assert_operator staff_by_title.fetch(projects_title).fetch("SEQUENCE").to_i, :>, before_copy[:staff].fetch(projects_title).fetch("SEQUENCE").to_i

      # Peer cohort still on the shared curriculum is untouched by the copied cohort's holiday.
      feed(peer_staff_url)
      assert_response :ok
      peer_events = calendar_events.index_by { |event| event.fetch("SUMMARY") }
      assert_equal "20270324T220000Z", peer_events.fetch(week2_title).fetch("DTSTART")
    end
  end

  test "shifted learner and staff feeds enforce rotation, revocation, calendar switch-off, and account deletion" do
    @settings.update!(features: { "calendar_subscriptions" => true, "learning_skip_dates" => true })
    mod = @window.curriculum_module
    nominal_close = Time.utc(2027, 3, 16, 22, 0, 0)
    instructor = nil
    learner_sub = nil
    staff_sub = nil

    travel_to(Time.utc(2027, 3, 10, 12, 0, 0)) do
      @cohort.update!(start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30))
      CohortModuleSchedule.create!(cohort: @cohort, curriculum_module: mod, start_date: Date.new(2027, 3, 15),
        school_id: @school.id, curriculum_id: @cohort.curriculum_id)
      @window.update!(submissions_close_at: nominal_close)

      instructor = teaching_instructor
      learner_sub = issue(user: @learner)
      staff_sub = issue(user: instructor, path: teaching_path)
    end

    travel_to(Time.utc(2027, 3, 10, 13, 0, 0)) do
      apply_skip_dates!(add: [ { skip_on: "2027-03-15", label: "Holiday" } ])

      feed(learner_sub.fetch("url"))
      assert_response :ok
      learner_uid = calendar_events.sole.fetch("UID")
      assert_equal "20270317T220000Z", calendar_events.sole.fetch("DTSTART")

      feed(staff_sub.fetch("url"))
      assert_response :ok
      staff_uid = calendar_events.sole.fetch("UID")
      assert_equal "20270317T220000Z", calendar_events.sole.fetch("DTSTART")

      # Rotation invalidates the previous bearer and keeps the shifted deadline UID on the new bearer.
      rotated_learner = mutate(:post, path: "#{MANAGEMENT}/rotate", generation: learner_sub.fetch("generation"))
      assert_response :created
      feed(learner_sub.fetch("url"))
      assert_denial
      feed(rotated_learner.fetch("url"))
      assert_response :ok
      assert_equal learner_uid, calendar_events.sole.fetch("UID")
      assert_equal "20270317T220000Z", calendar_events.sole.fetch("DTSTART")

      rotated_staff = mutate(:post, path: "#{teaching_path}/rotate", generation: staff_sub.fetch("generation"), user: instructor)
      assert_response :created
      feed(staff_sub.fetch("url"))
      assert_denial
      feed(rotated_staff.fetch("url"))
      assert_response :ok
      assert_equal staff_uid, calendar_events.sole.fetch("UID")
      assert_equal "20270317T220000Z", calendar_events.sole.fetch("DTSTART")

      # Turning calendar_subscriptions off denies both feeds.
      @settings.update!(features: { "calendar_subscriptions" => false, "learning_skip_dates" => true })
      feed(rotated_learner.fetch("url"))
      assert_denial
      feed(rotated_staff.fetch("url"))
      assert_denial

      # Turning it back on with paused links needs the owner to choose; restoring brings them back.
      ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
      turn_calendars_on
      assert_response :conflict
      feed(rotated_staff.fetch("url"))
      assert_denial
      turn_calendars_on(choice: "restore")
      assert_response :ok
      feed(rotated_staff.fetch("url"))
      assert_response :ok

      # Explicit revocation denies the staff feed.
      mutate(:delete, path: teaching_path, generation: rotated_staff.fetch("generation"), user: instructor)
      assert_response :ok
      feed(rotated_staff.fetch("url"))
      assert_denial

      # Account deletion exclusion denies the learner feed.
      @learner.data_deletion_requests.create!
      feed(rotated_learner.fetch("url"))
      assert_denial
    end
  end

  test "learner and staff feeds include holiday-shifted deadlines entering the window and exclude those shifted past it" do
    travel_to(Time.utc(2027, 3, 10, 12, 0, 0)) do
      entering_mod = @window.curriculum_module
      @window.update!(submissions_close_at: 30.days.ago - 12.hours)
      leaving_mod = @cohort.curriculum.modules.create!(name: "Leaving", school_id: @school.id, total_days: 7)
      leaving_lesson = leaving_mod.lessons.create!(title: "Leaving exercise", release_day: 0, published: true)
      leaving_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)
      ModuleAssignment.find_or_create_by!(enrollment: @enrollment, curriculum_module: leaving_mod)
      leaving_window = @cohort.cohort_module_submission_windows.create!(curriculum_module: leaving_mod, week_number: 1,
        submissions_close_at: 366.days.from_now - 12.hours)

      instructor = teaching_instructor
      urls = [ issue(user: @learner).fetch("url"), issue(user: instructor, path: teaching_path).fetch("url") ]
      urls.each do |url|
        feed(url)
        assert_response :ok
        assert_equal [ "Leaving · Week 1 submissions due" ], calendar_events.pluck("SUMMARY")
      end

      @cohort.cohort_learning_date_adjustments.create!(
        school: @school,
        schedule_item_key: CohortLearningDateAdjustment.week_close_key(entering_mod.id, 1),
        nominal_value: @window.submissions_close_at.iso8601,
        effective_value: 29.days.ago.iso8601
      )
      @cohort.cohort_learning_date_adjustments.create!(
        school: @school,
        schedule_item_key: CohortLearningDateAdjustment.week_close_key(leaving_mod.id, leaving_window.week_number),
        nominal_value: leaving_window.submissions_close_at.iso8601,
        effective_value: 367.days.from_now.iso8601
      )

      urls.each do |url|
        feed(url)
        assert_response :ok
        assert_equal [ "Foundations · Week 1 submissions due" ], calendar_events.pluck("SUMMARY")
        assert_equal calendar_time(29.days.ago), calendar_events.sole.fetch("DTSTART")
      end
    end
  end

  test "identical skip-date re-apply keeps updated_at unchanged, revert-then-reapply strictly advances ICS SEQUENCE, and CSG-shaped cohort applies cleanly" do
    @settings.update!(features: { "calendar_subscriptions" => true, "learning_skip_dates" => true })
    mod = @window.curriculum_module
    nominal_close = Time.utc(2027, 3, 16, 22, 0, 0)
    shifted_close = Time.utc(2027, 3, 17, 22, 0, 0)
    week_key = CohortLearningDateAdjustment.week_close_key(mod.id, 1)

    t0 = Time.utc(2027, 3, 10, 12, 0, 0)
    learner_url = nil
    staff_url = nil
    learner_uid = nil
    staff_uid = nil
    seq_after_apply = {}
    adj_updated_at_after_apply = nil

    travel_to(t0) do
      @cohort.update!(start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30))
      CohortModuleSchedule.create!(cohort: @cohort, curriculum_module: mod, start_date: Date.new(2027, 3, 15),
        school_id: @school.id, curriculum_id: @cohort.curriculum_id)
      @window.update!(submissions_close_at: nominal_close)
      second_lesson = mod.lessons.create!(title: "Checkpoint", release_day: 1, published: true)
      second_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)

      instructor = teaching_instructor
      learner_url = issue(user: @learner).fetch("url")
      staff_url = issue(user: instructor, path: teaching_path).fetch("url")

      apply_skip_dates!(cohort_id: @cohort.id, add: [ { skip_on: "2027-03-16", label: "Midweek Holiday" } ])
      adjustment = @cohort.cohort_learning_date_adjustments.find_by!(schedule_item_key: week_key)
      adj_updated_at_after_apply = adjustment.updated_at

      { learner: learner_url, staff: staff_url }.each do |role, url|
        feed(url)
        assert_response :ok
        event = calendar_events.find { |e| e.fetch("SUMMARY") == "Foundations · Week 1 submissions due" }
        assert_equal calendar_time(shifted_close), event.fetch("DTSTART")
        seq_after_apply[role] = event.fetch("SEQUENCE").to_i
        role == :learner ? (learner_uid = event.fetch("UID")) : (staff_uid = event.fetch("UID"))
      end
    end

    # 1. Re-applying an identical effective schedule (adding a non-overlapping later holiday so upsert_all
    #    re-runs on the unchanged week-close row) leaves updated_at and ICS SEQUENCE unchanged.
    travel_to(t0 + 10.minutes) do
      apply_skip_dates!(cohort_id: @cohort.id, add: [ { skip_on: "2027-04-20", label: "Later Holiday" } ])
      adjustment = @cohort.cohort_learning_date_adjustments.find_by!(schedule_item_key: week_key)
      assert_equal adj_updated_at_after_apply, adjustment.updated_at

      { learner: learner_url, staff: staff_url }.each do |role, url|
        feed(url)
        assert_response :ok
        event = calendar_events.find { |e| e.fetch("SUMMARY") == "Foundations · Week 1 submissions due" }
        assert_equal seq_after_apply.fetch(role), event.fetch("SEQUENCE").to_i
      end
    end

    # 2. Revert (remove holiday -> back to nominal) then re-apply within the SAME frozen second:
    #    UID stays stable and ICS SEQUENCE strictly increases on both revert and reapply.
    travel_to(t0 + 10.minutes) do
      holiday = LearningSkipDate.find_by!(school_id: @school.id, cohort_id: @cohort.id, skip_on: Date.new(2027, 3, 16))
      apply_skip_dates!(cohort_id: @cohort.id, remove_ids: [ holiday.id ])

      seq_after_revert = {}
      { learner: [ learner_url, learner_uid ], staff: [ staff_url, staff_uid ] }.each do |role, (url, uid)|
        feed(url)
        assert_response :ok
        event = calendar_events.find { |e| e.fetch("SUMMARY") == "Foundations · Week 1 submissions due" }
        assert_equal uid, event.fetch("UID")
        assert_equal calendar_time(nominal_close), event.fetch("DTSTART")
        seq_after_revert[role] = event.fetch("SEQUENCE").to_i
        assert_operator seq_after_revert[role], :>, seq_after_apply.fetch(role)
      end

      apply_skip_dates!(cohort_id: @cohort.id, add: [ { skip_on: "2027-03-16", label: "Midweek Holiday Restored" } ])

      { learner: [ learner_url, learner_uid ], staff: [ staff_url, staff_uid ] }.each do |role, (url, uid)|
        feed(url)
        assert_response :ok
        event = calendar_events.find { |e| e.fetch("SUMMARY") == "Foundations · Week 1 submissions due" }
        assert_equal uid, event.fetch("UID")
        assert_equal calendar_time(shifted_close), event.fetch("DTSTART")
        assert_operator event.fetch("SEQUENCE").to_i, :>, seq_after_revert.fetch(role)
      end
    end

    # 3. CSG-shaped cohort (calendar_subscriptions & cohort_emails off, no email configuration) applies cleanly.
    travel_to(t0 + 20.minutes) do
      @settings.update!(features: { "calendar_subscriptions" => false, "cohort_emails" => false, "learning_skip_dates" => true })
      assert_equal 0, CohortEmailConfiguration.where(cohort: @cohort).count
      assert_nothing_raised do
        apply_skip_dates!(cohort_id: @cohort.id, add: [ { skip_on: "2027-03-18", label: "CSG Holiday" } ])
      end
    end
  end

  test "a learner and a staff member can revoke a paused link, but not issue or replace one" do
    instructor = teaching_instructor
    learner_link = issue
    staff_link = issue(user: instructor, path: teaching_path)
    @settings.update!(features: { "calendar_subscriptions" => false })

    paused = status
    assert_equal({ "available" => false, "active" => true, "paused" => true }, paused.except("generation"))
    assert_equal learner_link.fetch("generation"), paused.fetch("generation")
    staff_paused = status(user: instructor, path: teaching_path)
    assert_equal true, staff_paused.fetch("paused")

    [ [ @learner, MANAGEMENT, paused ], [ instructor, teaching_path, staff_paused ] ].each do |user, path, current|
      assert_no_difference "CalendarSubscription.count" do
        mutate(:post, path: "#{path}/rotate", generation: current.fetch("generation"), user: user)
        assert_response :not_found
        mutate(:post, generation: current.fetch("generation"), path: path, user: user)
        assert_response :not_found
      end
    end
    [ learner_link, staff_link ].each do |link|
      feed(link.fetch("url"))
      assert_denial
    end

    assert_equal({ "available" => false, "active" => false, "generation" => nil },
      mutate(:delete, generation: paused.fetch("generation")))
    assert_response :ok
    assert_private
    mutate(:delete, path: teaching_path, generation: staff_paused.fetch("generation"), user: instructor)
    assert_response :ok
    assert_equal 0, CalendarSubscription.active.where(school_id: @school.id).count
    assert_equal({ "available" => false, "active" => false, "generation" => nil }, status)
    # A retried revoke with the same generation is still accepted.
    mutate(:delete, generation: paused.fetch("generation"))
    assert_response :ok

    @settings.update!(features: { "calendar_subscriptions" => true })
    [ learner_link, staff_link ].each do |link|
      feed(link.fetch("url"))
      assert_denial
    end
    assert_equal false, status.fetch("active")
    refute status.key?("paused")
  end

  test "a paused link can only be revoked by its holder with the current generation" do
    learner_link = issue
    @settings.update!(features: { "calendar_subscriptions" => false })
    other_learner = person("calendar-other-learner", :student)
    membership(other_learner, @school)
    cohort_deadline(@school, "Other class", user: other_learner)

    assert_equal({ "available" => false, "active" => false, "generation" => nil }, status(user: other_learner))
    mutate(:delete, generation: learner_link.fetch("generation"), user: other_learner)
    assert_response :conflict
    mutate(:delete, generation: "0" * 64)
    assert_response :conflict
    assert_equal 1, CalendarSubscription.active.where(user: @learner).count

    # Without school access the holder cannot reach the endpoint at all.
    @membership.update!(state: :paused)
    mutate(:delete, generation: learner_link.fetch("generation"))
    assert_response :forbidden
  end

  test "turning calendars back on with no paused links needs no choice" do
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    other_link = other_school_link
    @settings.update!(features: { "calendar_subscriptions" => false })
    get "/api/v1/feature_settings", headers: auth(user: @admin)
    assert_response :ok
    refute response.parsed_body.key?("paused_calendar_links")

    assert_no_difference "SchoolAuditEvent.where(action: 'calendar_subscriptions.paused_links_revoked').count" do
      turn_calendars_on
    end
    assert_response :ok
    assert_equal true, @settings.reload.features.fetch("calendar_subscriptions")
    feed(other_link.fetch("url"))
    assert_response :ok
  end

  test "turning calendars back on with paused links requires a choice the server enforces" do
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    instructor = teaching_instructor
    learner_link = issue
    issue(user: instructor, path: teaching_path)
    @settings.update!(features: { "calendar_subscriptions" => false })

    get "/api/v1/feature_settings", headers: auth(user: @admin)
    assert_response :ok
    assert_equal 2, response.parsed_body.fetch("paused_calendar_links")

    [ nil, "", "keep", "revoke_all" ].each do |choice|
      assert_no_difference [ "FeatureSwitchChange.count", "SchoolAuditEvent.count" ] do
        turn_calendars_on(choice: choice)
      end
      assert_response :conflict
      assert_equal({ "error" => "2 private calendar links were paused. Choose whether to restore them or revoke them all.",
        "code" => "paused_calendar_links_choice_required", "paused_calendar_links" => 2 }, response.parsed_body)
      assert_equal false, @settings.reload.features.fetch("calendar_subscriptions")
      assert_equal 2, CalendarSubscription.active.where(school_id: @school.id).count
    end
    feed(learner_link.fetch("url"))
    assert_denial

    # Saving other switches while calendars stay off needs no choice.
    patch "/api/v1/feature_settings", params: { features: { recordings: false } }, headers: auth(user: @admin), as: :json
    assert_response :ok
    assert_equal 2, response.parsed_body.fetch("paused_calendar_links")
  end

  test "the paused link count and lookup only cover this school's active links" do
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    learner_link = issue
    other_school_link
    CalendarSubscription.create!(school: @school, user: @admin, token_digest: Digest::SHA256.hexdigest("y"), revoked_at: 1.day.ago)
    @settings.update!(features: { "calendar_subscriptions" => false })

    get "/api/v1/feature_settings", headers: auth(user: @admin)
    assert_response :ok
    assert_equal 1, response.parsed_body.fetch("paused_calendar_links")

    context = SchoolContext.resolve(user: @admin, selector: @school.slug)
    assert_equal [ CalendarSubscription.active.find_by!(school_id: @school.id).id ],
      CalendarSubscription.active_for_school(context: context).pluck(:id)
    assert_empty CalendarSubscription.active_for_school(context: nil)

    turn_calendars_on(choice: nil)
    assert_response :conflict
    assert_equal 1, response.parsed_body.fetch("paused_calendar_links")
    feed(learner_link.fetch("url"))
    assert_denial
  end

  test "turning calendars back on and restoring paused links brings old links back" do
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    learner_link = issue
    @settings.update!(features: { "calendar_subscriptions" => false })

    assert_no_difference "SchoolAuditEvent.where(action: 'calendar_subscriptions.paused_links_revoked').count" do
      turn_calendars_on(choice: "restore")
    end
    assert_response :ok
    refute response.parsed_body.key?("paused_calendar_links")
    feed(learner_link.fetch("url"))
    assert_response :ok
    assert_equal({ "available" => true, "active" => true }, status.except("generation"))
  end

  test "turning calendars back on and revoking paused links revokes only this school's links and audits the count" do
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    instructor = teaching_instructor
    learner_link = issue
    staff_link = issue(user: instructor, path: teaching_path)
    other_link = other_school_link
    earlier = CalendarSubscription.create!(school: @school, user: @admin, token_digest: Digest::SHA256.hexdigest("x"), revoked_at: 1.day.ago)
    earlier_revoked_at = earlier.revoked_at
    @settings.update!(features: { "calendar_subscriptions" => false })

    assert_difference "FeatureSwitchChange.count" => 1, "SchoolAuditEvent.where(action: 'calendar_subscriptions.paused_links_revoked').count" => 1 do
      turn_calendars_on(choice: "revoke")
    end
    assert_response :ok
    assert_equal true, response.parsed_body.dig("features", "calendar_subscriptions")

    [ learner_link, staff_link ].each do |link|
      feed(link.fetch("url"))
      assert_denial
    end
    feed(other_link.fetch("url"))
    assert_response :ok
    assert_equal 0, CalendarSubscription.active.where(school_id: @school.id).count
    assert_equal 1, CalendarSubscription.active.where(school_id: @other.id).count
    assert_in_delta earlier_revoked_at, earlier.reload.revoked_at, 0.001
    revoked = CalendarSubscription.where(school_id: @school.id).where.not(id: earlier.id)
    assert revoked.all? { |row| row.revoked_at.present? && row.updated_at == row.revoked_at }

    event = SchoolAuditEvent.find_by!(action: "calendar_subscriptions.paused_links_revoked")
    assert_equal [ @school.id, @admin.id, "platform_owner", "School", @school.id, { "count" => 2 } ],
      [ event.school_id, event.actor_id, event.actor_kind, event.subject_type, event.subject_id, event.details ]
    assert_equal({}, event.changeset)
    refute_match(/token|https?:/i, event.attributes.to_json)

    # People re-subscribe with a new link.
    replacement = issue
    feed(replacement.fetch("url"))
    assert_response :ok
  end

  test "school admins cannot turn calendars back on even with a paused link choice" do
    issue
    @settings.update!(features: { "calendar_subscriptions" => false })
    turn_calendars_on(choice: "revoke")
    assert_response :forbidden
    assert_equal 1, CalendarSubscription.active.where(school_id: @school.id).count
  end

  private

  def apply_skip_dates!(cohort_id: nil, add: [], remove_ids: [], confirm_conflicts: true, confirm_shortening: true)
    context = SchoolContext.resolve(user: @admin, selector: @school.slug)
    service = LearningSkipDateBatchService.new(context: context, now: Time.current)
    preview = service.preview(cohort_id: cohort_id, add: add, remove_ids: remove_ids)
    service.apply!(
      cohort_id: cohort_id,
      add: add,
      remove_ids: remove_ids,
      fingerprint: preview.fetch(:fingerprint),
      cutoff_date: preview.fetch(:cutoff_date),
      confirm_conflicts: confirm_conflicts,
      confirm_shortening: confirm_shortening,
      actor: @admin
    )
  end

  def teaching_path(cohort = @cohort)
    "/api/v1/cohorts/#{cohort.id}/calendar_subscription"
  end

  def teaching_instructor(cohort = @cohort)
    instructor = person("calendar-teacher", :instructor)
    membership(instructor, @school, role: :instructor)
    cohort.cohort_instructor_assignments.create!(user: instructor)
    instructor
  end

  def person(name, role)
    User.create!(clerk_id: name, email: "#{name}@example.test", role: role).tap do |user|
      user.clerk_identities.create!(issuer: "https://test.clerk.invalid", clerk_user_id: user.clerk_id)
    end
  end

  def membership(user, school, role: :student)
    school.school_memberships.create!(user: user, role: role, state: :active)
  end

  def cohort_deadline(school, name, user:, at: 2.days.from_now, assigned: true, start_date: nil)
    curriculum = Curriculum.create!(school_id: school.id, name: name)
    mod = curriculum.modules.create!(name: name, school_id: school.id, total_days: 7)
    lesson = mod.lessons.create!(title: "Practice", release_day: 0, published: true)
    lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)
    # Start the second course week today in the same zone that meeting slots use.
    start_date ||= LearningCalendar.today(school_id: school.id) - 7
    cohort = Cohort.create!(name: name, school_id: school.id, curriculum: curriculum, start_date: start_date, status: :active)
    enrollment = cohort.enrollments.create!(user: user, school_id: school.id, curriculum_id: curriculum.id)
    if assigned
      ModuleAssignment.find_or_create_by!(enrollment: enrollment, curriculum_module: mod)
    else
      enrollment.module_assignments.delete_all
    end
    window = cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1, submissions_close_at: at)
    [ cohort, enrollment, window, lesson ]
  end

  def add_session(cohort, title, at:, kind: :office_hours, **options)
    cohort.office_hours.create!(title: title, description: "Private description", starts_at: at, ends_at: at + 1.hour,
      meeting_url: "https://join.example.test/session", event_kind: kind, **options)
  end

  def reset_cohort_deadline_dates
    @cohort.update!(start_date: LearningCalendar.today(school_id: @cohort.school_id) - 7)
    @window.update!(submissions_close_at: 2.days.from_now)
  end

  def next_meeting_day_at_noon(config)
    zone = Time.find_zone!(config.timezone)
    tomorrow = Time.current.in_time_zone(zone).to_date + 1
    zone.local(tomorrow.year, tomorrow.month, tomorrow.day, 12)
  end

  def book_meeting(config, enrollment, at:)
    slot = config.private_meeting_slots.create!(instructor: config.instructor, starts_at: at, ends_at: at + config.duration_minutes.minutes)
    PrivateMeetingBooking.create!(private_meeting_slot: slot, enrollment: enrollment, cohort: config.cohort,
      instructor: config.instructor, student: enrollment.user, starts_at: slot.starts_at, ends_at: slot.ends_at,
      week_number: config.week_for(at), zoom_url: "https://join.example.test/meeting")
  end

  def calendar_events(body = response.body)
    body.gsub("\r\n ", "").scan(/BEGIN:VEVENT\r\n(.*?)END:VEVENT\r\n/m).flatten.map do |event|
      event.split("\r\n").to_h { |line| line.split(":", 2) }
    end
  end

  def calendar_time(time)
    time.utc.strftime("%Y%m%dT%H%M%SZ")
  end

  def auth(user: @learner, slug: @school.slug)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => slug }.compact
  end

  def status(slug: @school.slug, user: @learner, path: MANAGEMENT)
    get path, headers: auth(slug: slug, user: user)
    assert_response :ok
    response.parsed_body
  end

  def issue(slug: @school.slug, user: @learner, path: MANAGEMENT)
    result = mutate(:post, generation: status(slug: slug, user: user, path: path).fetch("generation"), slug: slug, user: user, path: path)
    assert_response :created
    result
  end

  def mutate(method, generation:, path: MANAGEMENT, slug: @school.slug, user: @learner)
    public_send(method, path, params: { generation: generation }, headers: auth(slug: slug, user: user), as: :json)
    response.parsed_body
  end

  def other_school_link
    other_learner = person("calendar-other-school-learner", :student)
    membership(other_learner, @other)
    cohort_deadline(@other, "Other school class", user: other_learner)
    issue(slug: @other.slug, user: other_learner)
  end

  def turn_calendars_on(choice: nil, user: @admin)
    params = { features: { calendar_subscriptions: true } }
    params[:paused_calendar_links] = choice unless choice.nil?
    patch "/api/v1/feature_settings", params: params, headers: auth(user: user), as: :json
  end

  def feed(url, headers: {})
    get(url.start_with?("/") ? url : URI(url).request_uri, headers: headers)
  end

  def assert_private
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    %w[ETag Last-Modified Location].each { |header| assert_nil response.headers[header] }
  end

  def assert_denial
    assert_response :not_found
    assert_equal({ "error" => "Not found" }, response.parsed_body)
    assert_private
  end

  def denial_fingerprint
    assert_denial
    [ response.status, response.body, response.headers.slice("Content-Type", "Cache-Control", "Referrer-Policy", "X-Content-Type-Options") ]
  end

  def event_uid(body)
    body.gsub("\r\n ", "")[/^UID:(.*)\r$/, 1]
  end

  def provider_ip(index)
    { "X-Forwarded-For" => "198.51.100.#{index + 1}" }
  end
end
