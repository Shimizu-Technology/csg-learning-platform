require "test_helper"
require_relative "../support/query_counter"

class ActivityHistoryTest < ActionDispatch::IntegrationTest
  include QueryCounter
  setup do
    @issuer = "https://activity.clerk.test"
    @curriculum = Curriculum.create!(name: "Activity curriculum")
    mod = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0)
    lesson = Lesson.create!(curriculum_module: mod, title: "Watch and submit", position: 0, release_day: 0)
    @video = lesson.content_blocks.create!(block_type: :video, position: 0, title: "Embedded lesson", video_url: "https://www.youtube.com/watch?v=abc123def45")
    @cohort = Cohort.create!(curriculum: @curriculum, name: "Alumni", start_date: Date.current, status: :active)
    @student = User.create!(clerk_id: "activity_student", email: "activity-student@example.com", role: :student)
    @other = User.create!(clerk_id: "activity_other", email: "activity-other@example.com", role: :student)
    @staff = User.create!(clerk_id: "activity_staff", email: "activity-staff@example.com", role: :instructor)
    @cohort.cohort_instructor_assignments.create!(user: @staff)
    @admin = User.create!(clerk_id: "activity_admin", email: "activity-admin@example.com", role: :admin)
    @student.clerk_identities.create!(issuer: @issuer, clerk_user_id: @student.clerk_id)
    @student_enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
    @student_enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
  end

  test "a Clerk session is logged once across refreshes and alternating sessions" do
    as_user(@student, sid: "session-one") { post "/api/v1/sessions", headers: auth_headers }
    assert_response :success
    assert_equal({ "features" => FeatureSwitches.for_client(FeatureSwitches.for), "public_catalog_mode" => "automatic", "name" => "Code School of Guam", "product_name" => "CSG Learn", "support_email" => "codeschoolofguam@gmail.com", "site_url" => "https://codeschoolofguam.com/", "time_zone" => "Pacific/Guam", "time_zone_label" => "ChST" }, response.parsed_body.fetch("school").except("brand"))
    # W3-A adds `school.brand` beside the unchanged flat fields; CSG resolves to the deployment brand.
    assert_equal "deployment", response.parsed_body.dig("school", "brand", "source")
    first_sign_in_at = @student.reload.last_sign_in_at
    as_user(@student, sid: "session-two") { post "/api/v1/sessions", headers: auth_headers }
    as_user(@student, sid: "session-one") { post "/api/v1/sessions", headers: auth_headers }
    as_user(@student) { post "/api/v1/sessions", headers: auth_headers }

    assert_equal 2, @student.auth_sessions.count
    assert_equal 2, ActivityEvent.where(subject_user: @student, event_type: "account_signed_in").count
    assert @student.reload.last_sign_in_at >= first_sign_in_at
    refute_includes @student.auth_sessions.pluck(:session_digest), "session-one"
  end

  test "students see only their own history and staff can inspect an enrolled student" do
    event = ActivityEvent.record!(event_type: "account_signed_in", actor: @student, cohort: @cohort)
    as_user(@other) { get "/api/v1/activity_events", params: { user_id: @student.id }, headers: auth_headers }
    assert_response :forbidden

    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @student.id }, headers: auth_headers }
    assert_response :success
    assert_equal event.id, JSON.parse(response.body).fetch("activity_events").first.fetch("id")

    unrelated = Cohort.create!(curriculum: @curriculum, name: "Unrelated", start_date: Date.current, status: :active)
    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @student.id, cohort_id: unrelated.id }, headers: auth_headers }
    assert_response :not_found
  end

  test "instructors cannot inspect administrator history, while administrators can" do
    event = ActivityEvent.record!(event_type: "account_signed_in", actor: @admin)
    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @admin.id }, headers: auth_headers }
    assert_response :forbidden

    as_user(@admin) { get "/api/v1/activity_events", params: { user_id: @admin.id }, headers: auth_headers }
    assert_response :success
    assert_equal event.id, JSON.parse(response.body).fetch("activity_events").first.fetch("id")
  end

  test "activity history filters and paginates without exposing authored text" do
    older = ActivityEvent.record!(event_type: "account_signed_in", actor: @student)
    newer = ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: @cohort, record: @video, evidence: "player_reported")

    as_user(@student) { get "/api/v1/activity_events", params: { limit: 1 }, headers: auth_headers }
    assert_response :success
    first = JSON.parse(response.body)
    assert_equal newer.id, first.fetch("activity_events").first.fetch("id")
    assert_equal newer.id, first.fetch("next_before_id")
    refute first.fetch("activity_events").first.key?("video_url")

    as_user(@student) { get "/api/v1/activity_events", params: { before_id: newer.id, category: "account" }, headers: auth_headers }
    assert_response :success
    assert_equal older.id, JSON.parse(response.body).fetch("activity_events").first.fetch("id")
  end

  test "embedded player progress saves and creates bounded player reported history" do
    Progress.create!(user: @student, content_block: @video, status: :not_started)
    as_user(@student) do
      patch "/api/v1/content_blocks/#{@video.id}/video_progress", params: { last_position_seconds: 12, total_watched_seconds: 12, duration_seconds: 100 }, headers: auth_headers, as: :json
    end
    assert_response :success
    as_user(@student) do
      travel 25.seconds
      patch "/api/v1/content_blocks/#{@video.id}/video_progress", params: { last_position_seconds: 50, total_watched_seconds: 50, duration_seconds: 100 }, headers: auth_headers, as: :json
      travel 25.seconds
      patch "/api/v1/content_blocks/#{@video.id}/video_progress", params: { last_position_seconds: 95, total_watched_seconds: 95, duration_seconds: 100 }, headers: auth_headers, as: :json
    end
    assert_response :success
    events = ActivityEvent.where(subject_user: @student, record_type: "ContentBlock", record_id: @video.id).order(:id)
    assert_equal %w[video_started video_completed], events.pluck(:event_type)
    assert_equal [ "player_reported" ], events.pluck(:evidence).uniq
    assert_nil @video.reload.s3_video_duration_seconds
  end

  test "cohort scoped activity paginates only the requested enrollment sharing a curriculum" do
    other_cohort = Cohort.create!(curriculum: @curriculum, name: "Second enrollment", start_date: Date.current, status: :active)
    Enrollment.create!(user: @student, cohort: other_cohort)
    first = ActivityEvent.record!(event_type: "checkpoint_completed", actor: @student, cohort: @cohort, record: @video)
    ActivityEvent.record!(event_type: "checkpoint_completed", actor: @student, cohort: other_cohort, record: @video)
    second = ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: @cohort, record: @video)
    ActivityEvent.record!(event_type: "account_signed_in", actor: @student)
    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @student.id, cohort_id: @cohort.id, category: "learning", limit: 1 }, headers: auth_headers }
    assert_response :success
    body = JSON.parse(response.body)
    assert_equal [ second.id ], body.fetch("activity_events").map { |row| row.fetch("id") }
    assert_equal second.id, body.fetch("next_before_id")
    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @student.id, cohort_id: @cohort.id, before_id: second.id }, headers: auth_headers }
    assert_equal [ first.id ], JSON.parse(response.body).fetch("activity_events").map { |row| row.fetch("id") }
    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @student.id, cohort_id: other_cohort.id }, headers: auth_headers }
    assert_response :forbidden
  end

  test "destinations resolve exact authorized records and never invent a sign in or deleted target" do
    submission = Submission.create!(user: @student, enrollment: @student_enrollment, content_block: @video, text: "work")
    recording = Recording.create!(cohort: @cohort, title: "Class", source_kind: "youtube", source_url: "https://youtu.be/abc123def45", status: :published)
    events = [
      ActivityEvent.record!(event_type: "submission_created", actor: @student, cohort: @cohort, record: submission),
      ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: @cohort, record: @video),
      ActivityEvent.record!(event_type: "recording_started", actor: @student, cohort: @cohort, record: recording),
      ActivityEvent.record!(event_type: "account_signed_in", actor: @student)
    ]
    as_user(@admin) { get "/api/v1/activity_events", params: { user_id: @student.id }, headers: auth_headers }
    rows = JSON.parse(response.body).fetch("activity_events").index_by { |row| row.fetch("id") }
    assert_equal({ "kind" => "submission", "id" => submission.id, "context" => { "cohort_id" => @cohort.id, "student_id" => @student.id }, "anchor" => {}, "submission_id" => submission.id, "cohort_id" => @cohort.id, "student_id" => @student.id }, rows.fetch(events[0].id).fetch("destination"))
    assert_equal @video.lesson_id, rows.fetch(events[1].id).fetch("destination").fetch("lesson_id")
    assert_equal @video.id, rows.fetch(events[1].id).fetch("destination").fetch("content_block_id")
    assert_equal recording.id, rows.fetch(events[2].id).fetch("destination").fetch("recording_id")
    assert_equal LearningDestination.lesson(lesson_id: @video.lesson_id, cohort_id: @cohort.id, block_id: @video.id), rows.fetch(events[1].id).fetch("destination").fetch("destination_path")
    assert_equal LearningDestination.recording(recording_id: recording.id, cohort_id: @cohort.id), rows.fetch(events[2].id).fetch("destination").fetch("destination_path")
    assert_nil rows.fetch(events[3].id).fetch("destination")

    as_user(@student) { get "/api/v1/activity_events", headers: auth_headers }
    own_rows = JSON.parse(response.body).fetch("activity_events").index_by { |row| row.fetch("id") }
    assert_equal "lesson", own_rows.fetch(events[0].id).fetch("destination").fetch("kind")
    assert_equal @video.id, own_rows.fetch(events[0].id).fetch("destination").fetch("content_block_id")
    @student_enrollment.update!(access_expires_at: 1.second.ago)
    as_user(@student) { get "/api/v1/activity_events", headers: auth_headers }
    assert JSON.parse(response.body).fetch("activity_events").all? { |row| row["destination"].nil? }
    assert_equal 4, JSON.parse(response.body).fetch("activity_events").length, "personal history must remain readable"

    recording.destroy!
    as_user(@admin) { get "/api/v1/activity_events", params: { user_id: @student.id }, headers: auth_headers }
    assert_nil JSON.parse(response.body).fetch("activity_events").find { |row| row["id"] == events[2].id }.fetch("destination")
  end

  test "mismatched submission cohorts and unavailable learning content have no destination" do
    other_cohort = Cohort.create!(curriculum: @curriculum, name: "Second enrollment", start_date: Date.current, status: :active)
    other_enrollment = Enrollment.create!(user: @student, cohort: other_cohort)
    submission = Submission.create!(user: @student, enrollment: other_enrollment, content_block: @video, text: "other work")
    ActivityEvent.record!(event_type: "submission_created", actor: @student, cohort: @cohort, record: submission)
    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @student.id }, headers: auth_headers }
    assert_nil JSON.parse(response.body).fetch("activity_events").sole.fetch("destination")
    ActivityEvent.record!(event_type: "checkpoint_completed", actor: @student, cohort: @cohort, record: @video)
    @video.lesson.update!(archived_at: Time.current)
    as_user(@student) { get "/api/v1/activity_events", headers: auth_headers }
    assert JSON.parse(response.body).fetch("activity_events").all? { |row| row["destination"].nil? }
  end

  test "staff can follow recording activity into an assigned completed cohort library" do
    @cohort.update!(status: :completed)
    recording = Recording.create!(cohort: @cohort, title: "Past class", source_kind: "youtube", source_url: "https://youtu.be/abc123def45", status: :published)
    ActivityEvent.record!(event_type: "recording_started", actor: @student, cohort: @cohort, record: recording)
    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @student.id, cohort_id: @cohort.id }, headers: auth_headers }
    assert_response :success
    destination = JSON.parse(response.body).fetch("activity_events").sole.fetch("destination")
    as_user(@staff) { get "/api/v1/recordings", params: { cohort_id: destination.fetch("cohort_id") }, headers: auth_headers }
    assert_response :success
    assert_equal recording.id, JSON.parse(response.body).fetch("items").sole.fetch("id")
    @cohort.cohort_instructor_assignments.destroy_all
    as_user(@staff) { get "/api/v1/recordings", params: { cohort_id: @cohort.id }, headers: auth_headers }
    assert_response :forbidden
  end

  test "legacy lesson recording activity opens its exact lesson block" do
    @video.update!(block_type: :recording)
    ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: @cohort, record: @video)
    as_user(@staff) { get "/api/v1/activity_events", params: { user_id: @student.id, cohort_id: @cohort.id }, headers: auth_headers }
    assert_response :success
    assert_equal({ "kind" => "lesson", "id" => @video.lesson_id, "context" => { "cohort_id" => @cohort.id }, "anchor" => { "block_id" => @video.id }, "cohort_id" => @cohort.id, "student_id" => @student.id,
      "lesson_id" => @video.lesson_id, "content_block_id" => @video.id,
      "destination_path" => LearningDestination.lesson(lesson_id: @video.lesson_id, cohort_id: @cohort.id, block_id: @video.id) }, JSON.parse(response.body).fetch("activity_events").sole.fetch("destination"))
  end

  test "assignment query count stays bounded as distinct activity records grow across enrollments" do
    other_cohort = Cohort.create!(curriculum: @curriculum, name: "Second course", start_date: Date.current, status: :active)
    other_enrollment = Enrollment.create!(user: @student, cohort: other_cohort)
    @student_enrollment.module_assignments.update_all(unlocked: false)
    [ [ @cohort, @student_enrollment ], [ other_cohort, other_enrollment ] ].each do |cohort, enrollment|
      enrollment.lesson_assignments.create!(lesson: @video.lesson, unlocked: true)
      ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: cohort, record: @video)
    end
    baseline = assignment_query_count
    8.times do |index|
      lesson = Lesson.create!(curriculum_module: @video.lesson.curriculum_module, title: "Extra lesson #{index}", position: index + 1, release_day: 0)
      block = lesson.content_blocks.create!(block_type: :text, position: 0, title: "Step #{index}")
      other_enrollment.lesson_assignments.create!(lesson: lesson, unlocked: true)
      [ @cohort, other_cohort ].each do |cohort|
        ActivityEvent.record!(event_type: "checkpoint_completed", actor: @student, cohort: cohort, record: block)
      end
    end
    expanded = assignment_query_count
    assert_equal 18, JSON.parse(response.body).fetch("activity_events").length
    assert JSON.parse(response.body).fetch("activity_events").all? { |row| row["destination"].present? }
    assert_operator expanded, :<=, baseline, "assignment SELECTs grew from #{baseline} to #{expanded}"
    assert_operator expanded, :<=, 3, "load enrollment assignments once, not per event"
  end

  test "collection feeds require explicit cohort teaching access or school administration" do
    Enrollment.create!(user: @other, cohort: @cohort)
    first = ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: @cohort, record: @video)
    second = ActivityEvent.record!(event_type: "video_completed", actor: @other, cohort: @cohort, record: @video)
    unrelated = User.create!(clerk_id: "unrelated_teacher", email: "unrelated-teacher@example.com", role: :instructor)

    get "/api/v1/activity_events", params: { feed: "cohort", cohort_id: @cohort.id }
    assert_response :unauthorized
    [ @student, @other, unrelated ].each do |user|
      activity_feed(user, feed: "cohort", cohort_id: @cohort.id, user_id: @student.id)
      assert_response :forbidden
    end
    [ @staff, @admin ].each do |user|
      body = activity_feed(user, feed: "cohort", cohort_id: @cohort.id)
      assert_response :success
      assert_equal [ second.id, first.id ], body.fetch("activity_events").pluck("id")
    end
    [ @student, @staff, unrelated ].each do |user|
      activity_feed(user, feed: "school", cohort_id: @cohort.id)
      assert_response :forbidden
    end
    @cohort.cohort_instructor_assignments.destroy_all
    activity_feed(@staff, feed: "cohort", cohort_id: @cohort.id)
    assert_response :forbidden
  end

  test "school feed distinguishes actors from learners and keeps account events unassigned" do
    sign_in = ActivityEvent.record!(event_type: "account_signed_in", actor: @other)
    review = ActivityEvent.record!(event_type: "submission_graded", actor: @staff, subject_user: @student, cohort: @cohort)
    body = activity_feed(@admin, feed: "school")
    assert_response :success
    rows = body.fetch("activity_events").index_by { |row| row.fetch("id") }
    assert_equal [ review.id, sign_in.id ], body.fetch("activity_events").pluck("id")
    assert_equal({ "id" => @staff.id, "name" => @staff.full_name, "role" => "instructor" }, rows.fetch(review.id).fetch("actor"))
    assert_equal({ "id" => @student.id, "name" => @student.full_name, "role" => "student" }, rows.fetch(review.id).fetch("subject_user"))
    assert_equal @student.id, rows.fetch(review.id).fetch("subject_user_id")
    assert_nil rows.fetch(sign_in.id).fetch("cohort_id")
    assert_nil rows.fetch(sign_in.id).fetch("destination")

    [ @staff, @admin ].each do |user|
      own = ActivityEvent.record!(event_type: "account_signed_in", actor: user)
      body = activity_feed(user)
      assert_response :success
      assert_equal [ own.id ], body.fetch("activity_events").pluck("id"), "no feed still means personal history"
    end
  end

  test "feed filters intersect without widening authorization or inferring cohort membership" do
    Enrollment.create!(user: @other, cohort: @cohort)
    other_cohort = Cohort.create!(curriculum: @curriculum, name: "Other class", start_date: Date.current)
    Enrollment.create!(user: @student, cohort: other_cohort)
    match = ActivityEvent.record!(event_type: "submission_graded", actor: @staff, subject_user: @student, cohort: @cohort)
    ActivityEvent.record!(event_type: "submission_created", actor: @student, cohort: @cohort)
    ActivityEvent.record!(event_type: "submission_graded", actor: @admin, subject_user: @student, cohort: @cohort)
    ActivityEvent.record!(event_type: "submission_graded", actor: @staff, subject_user: @other, cohort: @cohort)
    ActivityEvent.record!(event_type: "checkpoint_reopened", actor: @staff, subject_user: @student, cohort: @cohort)
    ActivityEvent.record!(event_type: "submission_graded", actor: @staff, subject_user: @student, cohort: other_cohort)
    ActivityEvent.record!(event_type: "account_signed_in", actor: @student)

    [ [ @staff, "cohort" ], [ @admin, "school" ] ].each do |user, feed|
      body = activity_feed(user, feed: feed, cohort_id: @cohort.id, user_id: @student.id, actor_id: @staff.id, category: "work", event_type: "submission_graded")
      assert_response :success
      assert_equal [ match.id ], body.fetch("activity_events").pluck("id")
    end
    body = activity_feed(@staff, feed: "cohort", cohort_id: @cohort.id, category: "account")
    assert_response :success
    assert_empty body.fetch("activity_events"), "sign ins must not be joined to today's enrollments"
    activity_feed(@staff, feed: "cohort", cohort_id: other_cohort.id, actor_id: @staff.id)
    assert_response :forbidden
  end

  test "feed dates cover inclusive Guam calendar days" do
    times = [ "2026-10-19T13:59:59Z", "2026-10-19T14:00:00Z", "2026-10-20T13:59:59.999999Z", "2026-10-20T14:00:00Z" ]
    events = times.map do |time|
      ActivityEvent.create!(event_type: "video_started", actor: @student, subject_user: @student, cohort: @cohort, evidence: "player_reported", created_at: Time.iso8601(time))
    end
    [ [ @staff, "cohort" ], [ @admin, "school" ] ].each do |user, feed|
      body = activity_feed(user, feed: feed, cohort_id: @cohort.id, since: "2026-10-20", until: "2026-10-20")
      assert_response :success
      assert_equal [ events[2].id, events[1].id ], body.fetch("activity_events").pluck("id")
      body = activity_feed(user, feed: feed, cohort_id: @cohort.id, since: "2026-10-21")
      assert_equal [ events[3].id ], body.fetch("activity_events").pluck("id")
      body = activity_feed(user, feed: feed, cohort_id: @cohort.id, until: "2026-10-19")
      assert_equal [ events[0].id ], body.fetch("activity_events").pluck("id")
    end
  end

  test "feed pagination and recorded since use authorized scope before all filters and cursor" do
    school_first = ActivityEvent.create!(event_type: "account_signed_in", actor: @other, subject_user: @other, evidence: "server_record", created_at: 10.days.ago)
    cohort_first = ActivityEvent.create!(event_type: "video_started", actor: @other, subject_user: @other, cohort: @cohort, evidence: "player_reported", created_at: 8.days.ago)
    older = ActivityEvent.record!(event_type: "submission_created", actor: @student, cohort: @cohort)
    newer = ActivityEvent.record!(event_type: "submission_updated", actor: @student, cohort: @cohort)
    ActivityEvent.record!(event_type: "account_signed_in", actor: @admin)

    [ [ @staff, "cohort", cohort_first ], [ @admin, "school", school_first ] ].each do |user, feed, first|
      filters = { feed: feed, cohort_id: @cohort.id, category: "work", user_id: @student.id, actor_id: @student.id, since: LearningCalendar.today.to_s, until: LearningCalendar.today.to_s, limit: 1 }
      body = activity_feed(user, **filters)
      assert_response :success
      assert_equal first.created_at, Time.iso8601(body.fetch("recorded_since"))
      assert_equal [ newer.id ], body.fetch("activity_events").pluck("id")
      assert_equal newer.id, body.fetch("next_before_id")
      body = activity_feed(user, **filters, before_id: body.fetch("next_before_id"))
      assert_response :success
      assert_equal first.created_at, Time.iso8601(body.fetch("recorded_since"))
      assert_equal [ older.id ], body.fetch("activity_events").pluck("id")
      assert_nil body.fetch("next_before_id")
      body = activity_feed(user, **filters, before_id: older.id)
      assert_empty body.fetch("activity_events")
      assert_equal first.created_at, Time.iso8601(body.fetch("recorded_since"))
    end
    empty_cohort = Cohort.create!(curriculum: @curriculum, name: "No history", start_date: Date.current)
    body = activity_feed(@admin, feed: "cohort", cohort_id: empty_cohort.id)
    assert_response :success
    assert_empty body.fetch("activity_events")
    assert_nil body.fetch("recorded_since")
  end

  test "invalid feed and filter values return validation errors instead of widening or coercing" do
    invalid = [
      { feed: "all" }, { feed: "" }, { feed: [ "school" ] }, { feed: "cohort" },
      { cohort_id: "1oops" }, { user_id: "0" }, { actor_id: "-1" },
      { before_id: "abc" }, { before_id: "9223372036854775808" },
      { limit: "0" }, { limit: "101" }, { category: "private" }, { event_type: "unknown" },
      { actor_id: [ @staff.id ] }, { category: { name: "work" } },
      { since: "0000-01-01" }, { since: "2026-02-30" }, { until: "10/22/2026" }, { since: "2026-10-22T00:00:00Z" },
      { since: "2026-10-23", until: "2026-10-22" }, { until: "" }
    ]
    invalid.each do |filters|
      activity_feed(@admin, **{ feed: "school" }.merge(filters))
      assert_response :unprocessable_entity, filters.inspect
      assert JSON.parse(response.body).fetch("error").present?
    end
    activity_feed(@admin, feed: "school", user_id: @staff.id)
    assert_response :unprocessable_entity
  end

  test "empty filters and personal recording boundaries never expose an unrelated cohort" do
    other_cohort = Cohort.create!(curriculum: @curriculum, name: "Unassigned class", start_date: Date.current)
    Enrollment.create!(user: @student, cohort: other_cohort)
    ActivityEvent.create!(event_type: "video_started", actor: @student, subject_user: @student, cohort: other_cohort, evidence: "player_reported", created_at: 10.days.ago)
    first = ActivityEvent.create!(event_type: "video_completed", actor: @student, subject_user: @student, cohort: @cohort, evidence: "player_reported", created_at: 2.days.ago)

    body = activity_feed(@staff, user_id: @student.id, category: "work")
    assert_response :success
    assert_empty body.fetch("activity_events")
    assert_equal first.created_at, Time.iso8601(body.fetch("recorded_since"))
    body = activity_feed(@staff, feed: "cohort", cohort_id: @cohort.id, user_id: @other.id, actor_id: @admin.id)
    assert_response :success
    assert_empty body.fetch("activity_events")
    assert_equal first.created_at, Time.iso8601(body.fetch("recorded_since"))

    activity_feed(@admin, feed: "cohort", cohort_id: Cohort.maximum(:id) + 1)
    assert_response :not_found
    activity_feed(@admin, feed: "school", user_id: User.maximum(:id) + 1)
    assert_response :not_found
    activity_feed(@admin, feed: "school", cohort_id: Cohort.maximum(:id) + 1)
    assert_response :not_found
  end

  test "feed destinations reuse exact authorized targets and omit deleted or mismatched records" do
    submission = Submission.create!(user: @student, enrollment: @student_enrollment, content_block: @video, text: "work")
    recording = Recording.create!(cohort: @cohort, title: "Class", source_kind: "youtube", source_url: "https://youtu.be/abc123def45", status: :published)
    review = ActivityEvent.record!(event_type: "submission_graded", actor: @staff, subject_user: @student, cohort: @cohort, record: submission)
    video = ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: @cohort, record: @video)
    playback = ActivityEvent.record!(event_type: "recording_started", actor: @student, cohort: @cohort, record: recording)
    other_cohort = Cohort.create!(curriculum: @curriculum, name: "Other class", start_date: Date.current)
    inaccessible = ActivityEvent.record!(event_type: "recording_started", actor: @student, cohort: other_cohort, record: recording)

    [ [ @staff, "cohort" ], [ @admin, "school" ] ].each do |user, feed|
      body = activity_feed(user, feed: feed, cohort_id: @cohort.id)
      assert_response :success
      rows = body.fetch("activity_events").index_by { |row| row.fetch("id") }
      assert_equal({ "kind" => "submission", "id" => submission.id, "context" => { "cohort_id" => @cohort.id, "student_id" => @student.id }, "anchor" => {}, "submission_id" => submission.id, "cohort_id" => @cohort.id, "student_id" => @student.id }, rows.fetch(review.id).fetch("destination"))
      assert_equal LearningDestination.lesson(lesson_id: @video.lesson_id, cohort_id: @cohort.id, block_id: @video.id), rows.fetch(video.id).fetch("destination").fetch("destination_path")
      assert_equal LearningDestination.recording(recording_id: recording.id, cohort_id: @cohort.id), rows.fetch(playback.id).fetch("destination").fetch("destination_path")
      as_user(user) { get "/api/v1/submissions/#{submission.id}", headers: auth_headers }
      assert_response :success
      as_user(user) { get "/api/v1/lessons/#{@video.lesson_id}", params: { cohort_id: @cohort.id }, headers: auth_headers }
      assert_response :success
    end
    body = activity_feed(@admin, feed: "school")
    assert_nil body.fetch("activity_events").find { |row| row["id"] == inaccessible.id }.fetch("destination")
    submission.destroy!
    recording.destroy!
    @video.destroy!
    body = activity_feed(@admin, feed: "school")
    assert_equal 4, body.fetch("activity_events").length
    assert body.fetch("activity_events").all? { |row| row["destination"].nil? }
  end

  test "personal history retains blank filters and clamped page sizes" do
    2.times { ActivityEvent.record!(event_type: "account_signed_in", actor: @student) }
    as_user(@student) { get "/api/v1/activity_events", params: { user_id: "", cohort_id: "", category: "", before_id: "invalid", limit: "0" }, headers: auth_headers }
    assert_response :success
    assert_equal 1, JSON.parse(response.body).fetch("activity_events").size
  end

  test "staff labels and ids follow the shared subject boundary while learner history stays unchanged" do
    other_curriculum = Curriculum.create!(name: "Private curriculum")
    mod = CurriculumModule.create!(curriculum: other_curriculum, name: "Private module", position: 0)
    lesson = Lesson.create!(curriculum_module: mod, title: "Private lesson", position: 0)
    block = lesson.content_blocks.create!(block_type: :text, title: "Private exercise", position: 0)
    submission = Submission.create!(user: @student, enrollment: @student_enrollment, content_block: block, text: "work")
    other_cohort = Cohort.create!(curriculum: other_curriculum, name: "Private cohort", start_date: Date.current)
    recording = Recording.create!(cohort: other_cohort, title: "Private recording", source_kind: "youtube", source_url: "https://youtu.be/abc123def45", status: :published)
    hidden = [ block, submission, recording ].map do |record|
      ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: @cohort, record: record)
    end
    allowed = ActivityEvent.record!(event_type: "video_started", actor: @student, cohort: @cohort, record: @video)
    outsider = ActivityEvent.record!(event_type: "video_started", actor: @other, cohort: @cohort, record: @video)
    [ [ @staff, { feed: "cohort", cohort_id: @cohort.id } ], [ @staff, { user_id: @student.id } ], [ @admin, { feed: "school" } ] ].each do |viewer, filters|
      rows = activity_feed(viewer, **filters).fetch("activity_events").index_by { |row| row.fetch("id") }
      assert_response :success
      (hidden + (filters[:user_id] ? [] : [ outsider ])).each do |event|
        assert_equal [ nil, nil, nil ], rows.fetch(event.id).values_at("record_label", "record_id", "destination")
      end
      assert_equal @video.title, rows.fetch(allowed.id).fetch("record_label")
      assert_equal @video.id, rows.fetch(allowed.id).fetch("record_id")
      assert_equal @video.id, rows.fetch(allowed.id).dig("destination", "content_block_id")
    end
    Enrollment.create!(user: @student, cohort: other_cohort)
    visible_to_admin = ActivityEvent.record!(event_type: "recording_started", actor: @student, cohort: other_cohort, record: recording)
    row = activity_feed(@admin, feed: "school").fetch("activity_events").find { |event| event["id"] == visible_to_admin.id }
    assert_equal recording.title, row.fetch("record_label")
    assert_equal recording.id, row.dig("destination", "recording_id")

    @student_enrollment.update!(access_expires_at: 1.second.ago)
    rows = activity_feed(@student).fetch("activity_events").index_by { |row| row.fetch("id") }
    assert_equal block.title, rows.fetch(hidden.first.id).fetch("record_label")
    assert_equal block.id, rows.fetch(hidden.first.id).fetch("record_id")
    assert_nil rows.fetch(hidden.first.id).fetch("destination")
    assert_equal @video.title, rows.fetch(allowed.id).fetch("record_label")
    assert_nil rows.fetch(allowed.id).fetch("destination")
  end

  test "staff subject checks stay flat as distinct cohorts learners and records grow" do
    grow = lambda do |i|
      cohort = Cohort.create!(curriculum: @curriculum, name: "Feed cohort #{i}", start_date: Date.current)
      cohort.cohort_instructor_assignments.create!(user: @staff)
      learner = User.create!(clerk_id: "feed_learner_#{i}", email: "feed-learner-#{i}@example.com")
      lesson = Lesson.create!(curriculum_module: @video.lesson.curriculum_module, title: "Lesson #{i}", position: i + 1)
      block = lesson.content_blocks.create!(block_type: :text, title: "Exercise #{i}", position: 0)
      [ cohort, @cohort ].each do |event_cohort|
        enrollment = Enrollment.create!(cohort: event_cohort, user: learner)
        submission = Submission.create!(user: learner, enrollment: enrollment, content_block: block, text: "work")
        recording = Recording.create!(cohort: event_cohort, title: "Replay #{i}", source_kind: "youtube", source_url: "https://youtu.be/abc123def45", status: :published)
        [ block, submission, recording ].each do |record|
          ActivityEvent.record!(event_type: "video_started", actor: learner, cohort: event_cohort, record: record)
        end
      end
    end
    measure = lambda do |viewer|
      count_queries { activity_feed(viewer, **(viewer.admin? ? { feed: "school" } : { feed: "cohort", cohort_id: @cohort.id })) }
    end
    grow.call(0)
    [ @staff, @admin ].each { |viewer| measure.call(viewer) } # warm framework paths
    small = [ @staff, @admin ].map { |viewer| measure.call(viewer) }
    5.times { |i| grow.call(i + 1) }
    [ @staff, @admin ].each_with_index do |viewer, i|
      expanded = measure.call(viewer)
      assert_equal viewer.admin? ? 36 : 18, response.parsed_body.fetch("activity_events").size
      assert response.parsed_body.fetch("activity_events").all? { |row| row["destination"].present? }
      assert_operator expanded, :<=, small[i]
    end
  end

  private

  def activity_feed(user, **params)
    as_user(user) { get "/api/v1/activity_events", params: params, headers: auth_headers }
    JSON.parse(response.body) if response.media_type == "application/json"
  end

  def assignment_query_count
    count = 0
    subscriber = lambda do |*args|
      payload = args.last
      count += 1 if payload[:sql].match?(/SELECT.*FROM "(?:module_assignments|lesson_assignments|cohort_module_schedules)"/m)
    end
    ActiveRecord::Base.uncached do
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        as_user(@student) { get "/api/v1/activity_events", headers: auth_headers }
      end
    end
    assert_response :success
    count
  end

  def auth_headers = { "Authorization" => "Bearer test_token" }

  def as_user(user, sid: nil)
    payload = { "sub" => user.clerk_id, "iss" => @issuer, "email" => user.email }
    payload["sid"] = sid if sid
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
