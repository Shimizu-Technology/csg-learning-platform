require "test_helper"

# W4-B (LSN-01): lesson deadline truth across Lesson, Today, Course Outline, and submission enforcement.
class LessonDeadlinesTest < ActionDispatch::IntegrationTest
  setup do
    @admin = person("admin", :admin)
    @teacher = person("teacher", :instructor)
    @student = person("student", :student)
    @curriculum = Curriculum.create!(name: "Deadlines curriculum")
    @mod = @curriculum.modules.create!(name: "Foundations", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = @mod.lessons.create!(title: "Variables", position: 0, release_day: 0, lesson_type: :exercise)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Practice", submission_type: :text_submission)
    @open_lesson = @mod.lessons.create!(title: "Open week lesson", position: 1, release_day: 7, lesson_type: :exercise)
    @open_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Open practice", submission_type: :text_submission)
    @project = @mod.lessons.create!(title: "Final project", position: 2, release_day: 14, lesson_type: :project)
    @project.content_blocks.create!(block_type: :exercise, position: 0, title: "Submit project", submission_type: :text_submission)

    @cohort = Cohort.create!(
      curriculum: @curriculum,
      name: "Program cohort",
      start_date: Date.new(2027, 1, 4),
      end_date: Date.new(2027, 6, 30),
      status: :active,
      settings: { "features" => { "student_experience_v2" => true } }
    )
    @cohort.cohort_instructor_assignments.create!(user: @teacher)
    @enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
    @enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: true)
  end

  teardown { travel_back }

  test "cohort submission window shows the same persisted instant on Lesson, Today, Outline, and enforcement" do
    close_at = Time.find_zone!("Pacific/Guam").local(2027, 1, 15, 23, 59, 0)
    @cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: 1, submissions_close_at: close_at)

    travel_to close_at - 1.minute do
      lesson_payload = fetch_lesson(@lesson)
      today_payload = fetch_today
      outline_lesson = fetch_outline_lesson(@lesson)

      expected_iso = close_at.utc.iso8601(3)
      assert_equal expected_iso, Time.iso8601(lesson_payload.dig("submission_window", "submissions_close_at")).utc.iso8601(3)
      assert_equal expected_iso, Time.iso8601(today_payload.dig("next_lesson", "submission_window", "submissions_close_at")).utc.iso8601(3)
      assert_equal expected_iso, Time.iso8601(outline_lesson.dig("submission_window", "submissions_close_at")).utc.iso8601(3)
      assert_equal true, lesson_payload["show_personal_deadline"], "keeps old signed iOS builds displaying official cohort deadlines"
      assert_not lesson_payload.fetch("submission_window").key?("extended")
      assert_not today_payload.dig("next_lesson", "submission_window").key?("extended")

      post "/api/v1/submissions", params: { content_block_id: @block.id, cohort_id: @cohort.id, text: "Before close" }, headers: headers(@student), as: :json
      assert_response :created
    end

    travel_to close_at do
      lesson_payload = fetch_lesson(@lesson)
      assert_equal true, lesson_payload.dig("submission_window", "submissions_closed")
      assert_equal false, lesson_payload["show_personal_deadline"], "hides duplicate deadline line on old signed iOS builds once closed"
      post "/api/v1/submissions", params: { content_block_id: @block.id, cohort_id: @cohort.id, text: "At close" }, headers: headers(@student), as: :json
      assert_response :forbidden
    end
  end

  test "closed reading lesson stays next on Today without a passed deadline and sets show_personal_deadline false on Lesson" do
    reading = @mod.lessons.create!(title: "Intro reading", position: 1, release_day: 0, lesson_type: :reading, required: true)
    reading.content_blocks.create!(block_type: :text, position: 0, title: "Read", body: "Overview text")
    close_at = Time.find_zone!("Pacific/Guam").local(2027, 1, 15, 23, 59, 0)
    @cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: 1, submissions_close_at: close_at)

    travel_to close_at + 1.hour do
      today_payload = fetch_today
      assert_equal reading.id, today_payload.dig("next_lesson", "id"), "closed reading with no work blocks remains next"
      assert_not today_payload.fetch("next_lesson").key?("submission_window"), "Today must not send a closed deadline"

      reading_payload = fetch_lesson(reading)
      assert_equal true, reading_payload.dig("submission_window", "submissions_closed")
      assert_equal false, reading_payload["show_personal_deadline"]

      closed_exercise = fetch_lesson(@lesson)
      assert_equal true, closed_exercise.dig("submission_window", "submissions_closed")
      assert_equal false, closed_exercise["show_personal_deadline"]
    end
  end

  test "personal extension label clears when learner re-paces to a plan date equal to the extension" do
    zone = Time.find_zone!("Pacific/Guam")
    @cohort.update!(course_delivery: "guided", learner_pace_weeks: [ 3, 6 ])
    @enrollment.update!(first_opened_at: nil, starts_on: Date.new(2027, 2, 1))

    travel_to zone.local(2027, 2, 10, 12, 0, 0) do
      # 3-week pace ends 2027-02-21; 6-week pace ends 2027-03-14.
      LearnerPace.new(@enrollment.reload).choose!(weeks: 3, actor: @student)
      assert_equal Date.new(2027, 2, 21), @enrollment.learning_plan.reload.target_date

      six_week_end = zone.local(2027, 3, 14, 23, 59, 59)
      @enrollment.learner_extensions.new(
        scope: "final",
        submissions_close_at: six_week_end,
        reason: "Extra time"
      ).record_change!(actor: @teacher)

      extended_payload = fetch_lesson(@project)
      assert_equal true, extended_payload.dig("submission_window", "extended")
      assert_equal six_week_end.utc.iso8601, Time.iso8601(extended_payload.dig("submission_window", "submissions_close_at")).utc.iso8601

      # Re-pace to 6 weeks: nominal end is now 2027-03-14, equal to the extension.
      LearnerPace.new(@enrollment.reload).choose!(weeks: 6, actor: @student)
      assert_equal Date.new(2027, 3, 14), @enrollment.learning_plan.reload.target_date

      repaced_payload = fetch_lesson(@project)
      assert_equal six_week_end.utc.iso8601, Time.iso8601(repaced_payload.dig("submission_window", "submissions_close_at")).utc.iso8601
      assert_not repaced_payload.fetch("submission_window").key?("extended"),
        "extension equal to the re-paced plan date adds no extra time and must not show (personal extension)"
    end
  end

  test "self-paced cohort with no submission window omits deadlines on Lesson and Today" do
    @cohort.update!(course_delivery: "self_paced", end_date: nil)
    travel_to Time.utc(2027, 1, 10, 12, 0, 0) do
      lesson_payload = fetch_lesson(@lesson)
      today_payload = fetch_today

      assert_nil lesson_payload.dig("submission_window", "submissions_close_at")
      assert_equal "open", lesson_payload.dig("submission_window", "status")
      assert_not lesson_payload.key?("show_personal_deadline")
      assert_not lesson_payload.fetch("submission_window").key?("extended")
      assert_not today_payload.fetch("next_lesson").key?("submission_window")
    end
  end

  test "personal extension overrides cohort window, is labeled extended everywhere, and cohort postponement wins when later" do
    cohort_close = Time.find_zone!("Pacific/Guam").local(2027, 1, 15, 23, 59, 0)
    extended_close = Time.find_zone!("Pacific/Guam").local(2027, 1, 18, 23, 59, 0)
    window = @cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: 1, submissions_close_at: cohort_close)

    travel_to cohort_close + 1.hour do
      @enrollment.learner_extensions.new(
        scope: "lesson",
        lesson: @lesson,
        submissions_close_at: extended_close,
        reason: "Medical leave"
      ).record_change!(actor: @teacher)

      lesson_payload = fetch_lesson(@lesson)
      today_payload = fetch_today

      assert_equal extended_close.utc.iso8601(3), Time.iso8601(lesson_payload.dig("submission_window", "submissions_close_at")).utc.iso8601(3)
      assert_equal extended_close.utc.iso8601(3), Time.iso8601(today_payload.dig("next_lesson", "submission_window", "submissions_close_at")).utc.iso8601(3)
      assert_equal true, lesson_payload.dig("submission_window", "extended")
      assert_equal true, today_payload.dig("next_lesson", "submission_window", "extended")
      assert_equal false, lesson_payload.dig("submission_window", "submissions_closed")

      post "/api/v1/submissions", params: { content_block_id: @block.id, cohort_id: @cohort.id, text: "Submitted during extension" }, headers: headers(@student), as: :json
      assert_response :created
    end

    travel_to extended_close do
      post "/api/v1/submissions", params: { content_block_id: @block.id, cohort_id: @cohort.id, text: "After extension" }, headers: headers(@student), as: :json
      assert_response :forbidden
    end

    # When the cohort postpones past the extension, the cohort deadline wins and is no longer labeled an extension.
    postponed_close = Time.find_zone!("Pacific/Guam").local(2027, 1, 20, 23, 59, 0)
    window.update!(submissions_close_at: postponed_close)
    travel_to cohort_close + 2.hours do
      lesson_payload = fetch_lesson(@lesson)
      assert_equal postponed_close.utc.iso8601(3), Time.iso8601(lesson_payload.dig("submission_window", "submissions_close_at")).utc.iso8601(3)
      assert_not lesson_payload.fetch("submission_window").key?("extended")
    end
  end

  test "Guam deadlines stay unchanged in Pacific/Guam (ChST)" do
    with_school_time_zone("Pacific/Guam") do
      close_at = Time.find_zone!("Pacific/Guam").local(2027, 1, 15, 23, 59, 0)
      @cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: 1, submissions_close_at: close_at)

      travel_to close_at - 2.hours do
        lesson_payload = fetch_lesson(@lesson)
        today_payload = fetch_today
        assert_equal "2027-01-15T13:59:00Z", Time.iso8601(lesson_payload.dig("submission_window", "submissions_close_at")).utc.iso8601
        assert_equal "2027-01-15T13:59:00Z", Time.iso8601(today_payload.dig("next_lesson", "submission_window", "submissions_close_at")).utc.iso8601
        assert_equal "ChST", SchoolTime.label(TZInfo::Timezone.get("Pacific/Guam"), at: close_at)
      end
    end
  end

  test "Chicago deadlines preserve exact persisted instants and CST/CDT abbreviations across March and November DST" do
    with_school_time_zone("America/Chicago") do
      zone = Time.find_zone!("America/Chicago")
      tz = TZInfo::Timezone.get("America/Chicago")
      cases = [
        { name: "before March spring-forward (CST)", local: zone.local(2027, 3, 13, 23, 59, 0), expected_utc: "2027-03-14T05:59:00Z", expected_abbr: "CST" },
        { name: "after March spring-forward (CDT)", local: zone.local(2027, 3, 14, 23, 59, 0), expected_utc: "2027-03-15T04:59:00Z", expected_abbr: "CDT" },
        { name: "before November fall-back (CDT)", local: zone.local(2027, 11, 6, 23, 59, 0), expected_utc: "2027-11-07T04:59:00Z", expected_abbr: "CDT" },
        { name: "after November fall-back (CST)", local: zone.local(2027, 11, 7, 23, 59, 0), expected_utc: "2027-11-08T05:59:00Z", expected_abbr: "CST" }
      ]

      cases.each do |entry|
        @cohort.cohort_module_submission_windows.destroy_all
        @cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: 1, submissions_close_at: entry[:local])

        travel_to entry[:local] - 1.hour do
          lesson_payload = fetch_lesson(@lesson)
          today_payload = fetch_today
          assert_equal entry[:expected_utc], Time.iso8601(lesson_payload.dig("submission_window", "submissions_close_at")).utc.iso8601, entry[:name]
          assert_equal entry[:expected_utc], Time.iso8601(today_payload.dig("next_lesson", "submission_window", "submissions_close_at")).utc.iso8601, entry[:name]
          assert_equal entry[:expected_abbr], SchoolTime.label(tz, at: entry[:local]), entry[:name]
        end
      end

      # Personal-pace final project and final extension across March DST in Chicago
      @cohort.update!(course_delivery: "guided", learner_pace_weeks: [ 3, 6 ])
      @cohort.cohort_module_submission_windows.destroy_all
      @enrollment.update!(first_opened_at: nil, starts_on: Date.new(2027, 2, 1))
      travel_to zone.local(2027, 2, 20, 12, 0, 0) do
        LearnerPace.new(@enrollment.reload).choose!(weeks: 3, actor: @teacher)
        @enrollment.learning_plan.update!(target_date: Date.new(2027, 3, 13))

        # Weekly lesson stays open on personal pace
        weekly = fetch_lesson(@lesson)
        assert_nil weekly.dig("submission_window", "submissions_close_at")
        assert_not weekly.key?("show_personal_deadline")

        # Final project lands on 2027-03-13 23:59:59 CST
        final_before = fetch_lesson(@project)
        assert_equal "2027-03-14T05:59:59Z", Time.iso8601(final_before.dig("submission_window", "submissions_close_at")).utc.iso8601
        assert_not final_before.fetch("submission_window").key?("extended")

        # Grant a final extension to 2027-03-14 23:59:59 CDT (across spring-forward)
        extended_final = zone.local(2027, 3, 14, 23, 59, 59)
        @enrollment.learner_extensions.new(
          scope: "final",
          submissions_close_at: extended_final,
          reason: "DST final extension"
        ).record_change!(actor: @teacher)

        final_after = fetch_lesson(@project)
        assert_equal "2027-03-15T04:59:59Z", Time.iso8601(final_after.dig("submission_window", "submissions_close_at")).utc.iso8601
        assert_equal true, final_after.dig("submission_window", "extended")
      end
    end
  end

  private

  def fetch_lesson(lesson)
    get "/api/v1/lessons/#{lesson.id}", params: { cohort_id: @cohort.id }, headers: headers(@student)
    assert_response :success
    response.parsed_body.fetch("lesson")
  end

  def fetch_today
    get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: headers(@student)
    assert_response :success
    response.parsed_body.dig("dashboard", "student_today")
  end

  def fetch_outline_lesson(lesson)
    get "/api/v1/course_outline", params: { cohort_id: @cohort.id }, headers: headers(@student)
    assert_response :success
    response.parsed_body.dig("outline", "modules")
      .flat_map { |mod| mod["groups"] }
      .flat_map { |group| group["lessons"] }
      .find { |item| item["id"] == lesson.id }
  end

  def person(name, role)
    user = User.create!(clerk_id: "deadlines_#{name}", email: "deadlines_#{name}@example.com", role: role)
    user.clerk_identities.create!(issuer: ClerkEnvironment.primary&.issuer || "https://test.clerk.invalid", clerk_user_id: user.clerk_id)
    user
  end

  def headers(user) = { "Authorization" => "Bearer test_token_#{user.id}" }

  def with_school_time_zone(zone)
    config = Rails.application.config.x.school
    previous_zone = config.time_zone
    previous_label = config.time_zone_label
    configured = SchoolTime.configure(zone)
    config.time_zone = configured[:time_zone]
    config.time_zone_label = configured[:time_zone_label]
    yield
  ensure
    config.time_zone = previous_zone
    config.time_zone_label = previous_label
  end
end
