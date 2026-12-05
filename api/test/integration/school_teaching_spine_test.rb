require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class SchoolTeachingSpineTest < ActionDispatch::IntegrationTest
  include QueryCounter

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    @admin = member(@csg, :admin)
    @other.school_memberships.create!(user: @admin, role: :student, state: :active)
    @teacher = member(@csg, :instructor)
    @student = member(@csg, :student, platform_role: :admin)
    @other_student = member(@other, :student)
    @other_teacher = member(@other, :instructor)
    @cohort, @mod, @lesson = course(@csg, "CSG")
    @foreign, @foreign_mod, @foreign_lesson = course(@other, "Foreign")
    @same_school, @different_mod, @different_lesson = course(@csg, "Another curriculum")
    @enrollment = enroll(@cohort, @student, @mod)
    @foreign_enrollment = enroll(@foreign, @other_student, @foreign_mod)
    @cohort.cohort_instructor_assignments.create!(user: @teacher)
    @foreign.cohort_instructor_assignments.create!(user: @other_teacher)
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify) if @verify
  end

  test "cohort lists, home, staff detail and preview are owned and retain within-school roles" do
    @cohort.enrollments.create!(user: member(@csg, :student, state: :revoked))
    get "/api/v1/cohorts", headers: auth(@teacher)
    assert_response :ok
    assert_equal [ @cohort.id ], response.parsed_body.fetch("cohorts").pluck("id")

    get "/api/v1/cohorts/accessible", headers: auth(@student)
    assert_response :ok
    assert_equal [ @cohort.id ], response.parsed_body.fetch("cohorts").pluck("id")
    assert_equal "active", response.parsed_body.dig("cohorts", 0, "enrollment_status")

    get "#{path(@cohort)}/home", headers: auth(@student)
    assert_response :ok
    assert_equal false, response.parsed_body.dig("home", "permissions", "can_manage_roster")
    refute_nil @enrollment.reload.joined_at

    get "#{path(@cohort)}/home", headers: auth(@admin)
    assert_response :ok
    assert_equal true, response.parsed_body.dig("home", "permissions", "can_manage_roster")
    assert_equal [ @student.id ], response.parsed_body.dig("home", "students").pluck("user_id")

    get path(@cohort), headers: auth(@teacher)
    assert_response :ok
    assert_equal [ @student.id ], response.parsed_body.dig("cohort", "students").pluck("user_id")
    get "#{path(@cohort)}/student_view", headers: auth(@teacher)
    assert_response :ok
    assert_equal [ @mod.id ], response.parsed_body.dig("student_view", "modules").pluck("id")
    assert_equal 1, response.parsed_body.dig("student_view", "cohort", "active_count")
    get path(@same_school), headers: auth(@teacher)
    assert_response :forbidden
    get path(@foreign), headers: auth(@admin, "actualize")
    assert_response :forbidden
  end

  test "all id-bearing cohort actions refuse foreign and unowned roots before providers or writes" do
    unowned = Cohort.create!(name: "Unowned", curriculum: Curriculum.create!(name: "Unowned"), start_date: Date.current)
    [ @foreign, unowned ].each do |cohort|
      [
        [ :get, "" ], [ :get, "/home" ], [ :get, "/student_view" ],
        [ :get, "/github_access" ], [ :get, "/github_sync_health" ], [ :post, "/setup_readiness" ],
        [ :post, "/verify_offering_price" ], [ :patch, "" ], [ :delete, "" ],
        [ :patch, "/module_access" ], [ :patch, "/announcements" ], [ :patch, "/class_resources" ]
      ].each do |method, suffix|
        public_send(method, "#{path(cohort)}#{suffix}", headers: auth(@admin), as: :json)
        assert_response :not_found, "#{method} #{suffix}"
      end
    end

    post "#{path(@cohort)}/verify_offering_price", headers: auth(@admin)
    assert_response :forbidden
    assert_equal "school_integration_unavailable", response.parsed_body["code"]
  end

  test "lesson access and released progress follow midnight in the cohort's school" do
    monday = Date.new(2026, 7, 6)
    @other.school_memberships.create!(user: @student, role: :student, state: :active)
    chicago_enrollment = enroll(@foreign, @student, @foreign_mod)
    cohorts = [
      [ @other, @foreign, @foreign_lesson, chicago_enrollment ],
      [ @csg, @cohort, @lesson, @enrollment ]
    ]
    cohorts.each do |_, cohort, lesson, _, _|
      cohort.update!(start_date: monday)
      lesson.update!(release_day: 1)
    end

    boundaries = [
      [ Time.utc(2026, 7, 6, 13, 59), [ false, false ] ],
      [ Time.utc(2026, 7, 6, 14), [ false, true ] ], # Monday 09:00 in Chicago, Tuesday 00:00 in Guam
      [ Time.utc(2026, 7, 7, 5, 5), [ true, true ] ]
    ]
    boundaries.each do |instant, expected|
      travel_to instant do
        progress = LearnerProgress.for_all(cohorts.map(&:last), now: instant)
        cohorts.zip(expected).each do |(school, cohort, lesson, enrollment), available|
          headers = auth(@student, school.slug)
          get "/api/v1/lessons/#{lesson.id}", params: { cohort_id: cohort.id }, headers: headers
          lesson_page_status = response.status
          get "/api/v1/course_outline", params: { cohort_id: cohort.id }, headers: headers
          assert_response :ok
          outline = response.parsed_body.fetch("outline")
          context = SchoolContext.for_school(@student, school.id)
          lookup = LessonReadAccess.lookup(@student, lesson.id, cohort_id: cohort.id, context: context)
          checks = LessonReadAccess.check_many(@student, [ @lesson, @foreign_lesson ], context: context)
          other_lesson = school == @other ? @lesson : @foreign_lesson
          refute checks.fetch(other_lesson.id).allowed?
          assignment = enrollment.module_assignments.sole

          assert_equal({
            lesson_status: available ? 200 : 403,
            model_available: available,
            lookup_allowed: available,
            batch_allowed: available,
            learn_available: available,
            learn_todo_count: available ? 1 : 0,
            released_count: available ? 1 : 0
          }, {
            lesson_status: lesson_page_status,
            model_available: lesson.available?(cohort, assignment),
            lookup_allowed: lookup.allowed?,
            batch_allowed: checks.fetch(lesson.id).allowed?,
            learn_available: outline.dig("modules", 0, "groups", 0, "lessons", 0, "available"),
            learn_todo_count: outline.dig("filters", "todo"),
            released_count: progress.fetch(enrollment.id).released.fetch(:total)
          }, "#{school.slug} at #{instant}")
        end
      end
    end
  end

  test "published releases drive Chicago access, Learn, progress and previews even after the switch is off" do
    nominal = Date.new(2027, 3, 16)
    effective = nominal + 1
    @foreign.update!(start_date: nominal, status: :active)
    @foreign_enrollment.module_assignments.sole.update!(unlocked: false)
    @cohort.update!(start_date: nominal, status: :active)
    @csg.school_memberships.create!(user: @other_student, role: :student, state: :active)
    guam_enrollment = enroll(@cohort, @other_student, @mod)
    setting = SchoolSetting.create!(school_id: @other.id, features: { "learning_skip_dates" => true })

    travel_to Time.utc(2027, 3, 15, 14) do # Tuesday in Guam, Monday in Chicago
      assert_release_readers(nominal, available: false)
      assert LearnerProgress.new(guam_enrollment).available?(@lesson)
      publish_release(@foreign, CohortLearningDateAdjustment.module_slot_key(@foreign_mod.id, @foreign_lesson.release_day), nominal, effective)
    end

    # Guam has already reached Wednesday, while Chicago is still on Tuesday.
    travel_to Time.utc(2027, 3, 16, 14) do
      assert_release_readers(effective, available: false)
      assert LearnerProgress.new(guam_enrollment).available?(@lesson)
      assert_equal nominal, @lesson.unlock_date(@cohort)

      setting.update!(features: { "learning_skip_dates" => false })
      assert_release_readers(effective, available: false)
    end

    travel_to Time.utc(2027, 3, 17, 5) do
      assert_release_readers(effective, available: true)
    end
  end

  test "a frozen lesson fact takes precedence over its slot and preserves prior access and overrides" do
    nominal = Date.new(2027, 3, 16)
    @foreign.update!(start_date: nominal + 2, status: :active)
    assignment = @foreign_enrollment.module_assignments.sole
    assignment.update!(unlocked: false)
    publish_release(@foreign, CohortLearningDateAdjustment.module_slot_key(@foreign_mod.id, @foreign_lesson.release_day), nominal, nominal + 1)
    publish_release(@foreign, CohortLearningDateAdjustment.lesson_key(@foreign_lesson.id), nominal, nominal, frozen_at: Time.utc(2027, 3, 16, 5))

    travel_to Time.utc(2027, 3, 16, 15) do
      assert_release_readers(nominal, available: true)
      assignment.update!(unlock_date_override: nominal + 3)
      refute LearnerProgress.new(@foreign_enrollment.reload).available?(@foreign_lesson)
      assert_equal nominal + 3, @foreign_lesson.unlock_date(@foreign, assignment)
      @foreign_enrollment.lesson_assignments.create!(lesson: @foreign_lesson, unlock_date_override: nominal)
      assert LearnerProgress.new(@foreign_enrollment.reload).available?(@foreign_lesson)
      assert_equal nominal, LearnerProgress.new(@foreign_enrollment).scheduled_on(@foreign_lesson)
      @foreign_enrollment.lesson_assignments.destroy_all
      @foreign.update!(course_delivery: "self_paced")
      assert LearnerProgress.new(@foreign_enrollment.reload).available?(@foreign_lesson)
      assert_nil @foreign_lesson.unlock_date(@foreign, assignment)
    end
  end

  test "a frozen lesson before nominal start allows learner writes, video, help and search" do
    today = Date.new(2027, 3, 16)
    freeze_before_nominal_start(today)
    headers = auth(@other_student, @other.slug)
    reading = @foreign_lesson.content_blocks.sole
    video = @foreign_lesson.content_blocks.create!(block_type: :video, title: "Video")
    video.update!(s3_video_key: "content_videos/block_#{video.id}/20270316150000_demo.mp4")
    exercise = @foreign_lesson.content_blocks.create!(block_type: :exercise, title: "Exercise",
      filename: "solution.rb", submission_type: :text_submission)
    checkpoint = @foreign_lesson.content_blocks.create!(block_type: :checkpoint, title: "Check")
    check = checkpoint.create_knowledge_check!(prompt: "What starts a Ruby method?", options: %w[def fn], correct_option: 0,
      explanation: "Ruby methods start with def.")

    travel_to Time.utc(2027, 3, 16, 15) do
      cohort = { cohort_id: @foreign.id }
      get "/api/v1/modules/#{@foreign_mod.id}", params: cohort, headers: headers
      assert_response :ok

      patch "/api/v1/progress", params: cohort.merge(content_block_id: reading.id, status: "completed"), headers: headers, as: :json
      assert_response :ok
      assert @foreign_enrollment.progresses.find_by!(content_block: reading).completed?

      post "/api/v1/submissions", params: cohort.merge(content_block_id: exercise.id, text: "def solution; end"), headers: headers, as: :json
      assert_response :created

      post "/api/v1/knowledge_checks/#{check.id}/attempts", params: cohort.merge(selected_option: 0), headers: headers, as: :json
      assert_response :created

      stream_url = "https://storage.example.test/video"
      S3Service.stub(:configured?, true) do
        S3Service.stub(:generate_presigned_url, stream_url) do
          get "/api/v1/content_blocks/#{video.id}/video_stream", params: cohort, headers: headers
          assert_response :ok
          assert_equal stream_url, response.parsed_body.fetch("stream_url")
        end
      end

      post "/api/v1/help_requests", headers: headers, as: :json, params: {
        help_request: cohort.merge(context_type: "lesson", context_id: @foreign_lesson.id, category: "concept", message: "How does this work?")
      }
      assert_response :created

      get "/api/v1/search", params: { q: @foreign_mod.name }, headers: headers
      assert_response :ok
      group = response.parsed_body.fetch("groups").find { |entry| entry["type"] == "module" }
      assert_equal [ @foreign_mod.id.to_s ], group.fetch("results").pluck("id")
    end
  end

  test "learner activity links to frozen lessons and batch loads their release facts" do
    today = Date.new(2027, 3, 16)
    frozen = freeze_before_nominal_start(today)
    headers = auth(@other_student, @other.slug)
    record_event = lambda do |lesson|
      ActivityEvent.record!(event_type: "video_started", actor: @other_student, cohort: @foreign, record: lesson.content_blocks.sole)
    end
    record_event.call(@foreign_lesson)
    measure = lambda do |expected_lessons|
      queries = capture_queries { get "/api/v1/activity_events", headers: headers }
      assert_response :ok
      assert_equal expected_lessons.map(&:id).sort, response.parsed_body.fetch("activity_events").map { |event| event.dig("destination", "lesson_id") }.sort
      queries.count { |sql| sql.include?('FROM "cohort_learning_date_adjustments"') }
    end

    travel_to Time.utc(2027, 3, 16, 15) do
      assert_equal 1, measure.call([ @foreign_lesson ])
      added = 4.times.map do |index|
        lesson = @foreign_mod.lessons.create!(title: "Frozen lesson #{index}")
        publish_release(@foreign, CohortLearningDateAdjustment.lesson_key(lesson.id), today + 2, today, frozen_at: frozen.frozen_at)
        lesson.content_blocks.create!(block_type: :video, title: "Video #{index}")
        record_event.call(lesson)
        lesson
      end
      assert_equal 1, measure.call([ @foreign_lesson, *added ])
    end
  end

  test "Student View opens a frozen lesson when the first lesson shares its release day and is locked" do
    today = Date.new(2027, 3, 16)
    @foreign.update!(start_date: today + 2, status: :active)
    @foreign_enrollment.module_assignments.sole.update!(unlocked: false)
    frozen_lesson = @foreign_mod.lessons.create!(title: "Previously open", position: @foreign_lesson.position + 1,
      release_day: @foreign_lesson.release_day)
    publish_release(@foreign, CohortLearningDateAdjustment.lesson_key(frozen_lesson.id), today + 2, today, frozen_at: Time.utc(2027, 3, 16, 5))

    travel_to Time.utc(2027, 3, 16, 15) do
      get "#{path(@foreign)}/student_view", headers: auth(@other_teacher, @other.slug)
      assert_response :ok
      mod = response.parsed_body.dig("student_view", "modules").sole
      assert_equal today.iso8601, mod.fetch("module_start_date")
      assert mod.fetch("available")
      assert_equal [ [ @foreign_lesson.id, false ], [ frozen_lesson.id, true ] ], mod.fetch("lessons").pluck("id", "available")
    end
  end

  test "daily tick claims and sends only on the effective school day while the switch is off" do
    nominal = Date.new(2027, 3, 16)
    @foreign.update!(start_date: nominal, status: :active)
    @cohort.update!(start_date: nominal + 7)
    publish_release(@foreign, CohortLearningDateAdjustment.lesson_key(@foreign_lesson.id), nominal, nominal + 1)
    sent = []
    delivery = ->(user:, cohort:, lessons:, **_options) { sent << [ user.id, cohort.id, lessons.map(&:id) ]; true }
    task = ScheduledTick::DAILY_UNLOCK_TASK
    claim_key = DailyUnlockNotifications.claim_key(@foreign_enrollment.id, @foreign_lesson.id)

    NotificationEmailService.stub(:configured?, true) do
      NotificationEmailService.stub(:deliver_daily_unlock, delivery) do
        travel_to Time.utc(2027, 3, 16, 12) do
          assert ScheduledTick.new(tasks: [ task ]).call
          assert_empty sent
          refute ScheduledNotificationAttempt.exists?(key: claim_key)
        end
        travel_to Time.utc(2027, 3, 17, 12) do
          2.times { assert ScheduledTick.new(tasks: [ task ]).call }
          assert_equal [ [ @other_student.id, @foreign.id, [ @foreign_lesson.id ] ] ], sent
          assert ScheduledNotificationAttempt.exists?(key: claim_key)
          assert ScheduledNotificationAttempt.exists?(key: DailyUnlockNotifications.digest_key(@foreign_enrollment.id, nominal + 1))
        end
      end
    end
  end

  test "release preview without recipients uses the published slot and nominal fallback" do
    nominal = Date.new(2027, 3, 16)
    @foreign.update!(start_date: nominal, status: :active)
    @foreign_enrollment.update!(status: :dropped)
    travel_to Time.utc(2027, 3, 15, 15) do
      assert_equal nominal.iso8601, release_preview.dig(0, "release_date")
      publish_release(@foreign, CohortLearningDateAdjustment.module_slot_key(@foreign_mod.id, @foreign_lesson.release_day), nominal, nominal + 1)
      assert_equal (nominal + 1).iso8601, release_preview.dig(0, "release_date")
      assert_equal 0, release_preview.dig(0, "eligible_recipient_count")
    end
  end

  test "staff preview, student progress, outline and Learn batch school and published dates as content grows" do
    start_date = Date.new(2026, 7, 6)
    @foreign.update!(start_date: start_date)
    @foreign_enrollment.module_assignments.sole.update!(unlocked: false)
    SchoolSetting.create!(school_id: @other.id, features: { "learning_skip_dates" => true })
    publish_release(@foreign, CohortLearningDateAdjustment.lesson_key(@foreign_lesson.id), start_date, start_date + 1)
    staff_headers = auth(@other_teacher, @other.slug)
    learner_headers = auth(@other_student, @other.slug)

    travel_to Time.utc(2026, 7, 7, 5, 5) do
      endpoints = [
        [ "#{path(@foreign)}/student_view", staff_headers, "student_view" ],
        [ "/api/v1/progress/student/#{@other_student.id}", staff_headers, nil ],
        [ "/api/v1/course_outline", learner_headers, "outline" ],
        [ "/api/v1/dashboard", learner_headers, "dashboard" ]
      ]
      measure = lambda do |expected_modules|
        endpoints.map do |url, headers, root|
          queries = capture_queries { get url, headers: headers, params: { cohort_id: @foreign.id } }
          assert_response :ok
          body = root ? response.parsed_body.fetch(root) : response.parsed_body
          assert_equal expected_modules, body.fetch("modules").size
          school_queries = queries.count { |sql| sql.include?('FROM "schools"') }
          adjustment_queries = queries.count { |sql| sql.include?('FROM "cohort_learning_date_adjustments"') }
          assert_operator adjustment_queries, :>, 0
          [ school_queries, adjustment_queries ]
        end
      end
      before = measure.call(1)
      3.times do |index|
        mod = @foreign.curriculum.modules.create!(name: "Extra module #{index}", position: index + 1)
        @foreign_enrollment.module_assignments.create!(curriculum_module: mod, unlocked: false)
        3.times do |lesson_index|
          lesson = mod.lessons.create!(title: "Extra lesson #{index}-#{lesson_index}", position: lesson_index)
          lesson.content_blocks.create!(block_type: :text, body: "Extra reading")
          publish_release(@foreign, CohortLearningDateAdjustment.lesson_key(lesson.id), start_date, start_date + 1)
        end
      end
      assert_equal before, measure.call(4)
    end
  end

  test "staff preview releases modules and lessons on the local school date" do
    monday = Date.new(2026, 7, 6)
    @foreign_lesson.update!(release_day: 1)
    @foreign_enrollment.module_assignments.sole.update!(unlocked: false)
    @foreign.cohort_module_schedules.create!(curriculum_module: @foreign_mod, start_date: monday)
    tuesday_module = @foreign.curriculum.modules.create!(name: "Tuesday module", position: 1, schedule_days: "tth")
    @foreign.cohort_module_schedules.create!(curriculum_module: tuesday_module, start_date: monday + 1)
    headers = auth(@other_teacher, @other.slug)

    travel_to Time.utc(2026, 7, 6, 14) do
      get "#{path(@foreign)}/student_view", headers: headers
      assert_response :ok
      mod = response.parsed_body.dig("student_view", "modules", 0)
      assert_equal false, mod["available"]
      assert_equal [ false, 0, 1 ], [ mod.dig("lessons", 0, "available"), mod["visible_lessons_count"], mod["locked_lessons_count"] ]
      assert_equal false, response.parsed_body.dig("student_view", "modules", 1, "available")
    end

    travel_to Time.utc(2026, 7, 7, 5, 5) do
      get "#{path(@foreign)}/student_view", headers: headers
      assert_response :ok
      mod = response.parsed_body.dig("student_view", "modules", 0)
      assert_equal [ true, 1, 0 ], [ mod.dig("lessons", 0, "available"), mod["visible_lessons_count"], mod["locked_lessons_count"] ]
      assert_equal true, response.parsed_body.dig("student_view", "modules", 1, "available")
    end
  end

  test "cohort cloning accepts Tuesday on Chicago Monday and rejects it once Tuesday starts" do
    admin = member(@other, :admin)
    headers = auth(admin, @other.slug)
    attributes = { name: "Tuesday class", start_date: "2026-07-07", clone_curriculum: false }
    copy = nil
    travel_to Time.utc(2026, 7, 6, 14) do
      post "#{path(@foreign)}/clone", params: attributes.merge(client_request_id: "local-date-first"), headers: headers, as: :json
      assert_response :created
      clone = response.parsed_body.fetch("clone")
      assert_equal [ "2026-07-07", "upcoming" ], clone.values_at("start_date", "status")
      copy = Cohort.find(clone.fetch("id"))
      refute copy.active?
      refute Cohort.active(school_id: @other.id).exists?(copy.id)
    end

    travel_to Time.utc(2026, 7, 7, 5, 5) do
      assert copy.active?
      assert Cohort.active(school_id: @other.id).exists?(copy.id)
      post "#{path(@foreign)}/clone", params: attributes.merge(client_request_id: "local-date-second"), headers: headers, as: :json
      assert_response :unprocessable_entity
      assert_equal [ "Choose a future start date" ], response.parsed_body.fetch("errors")
    end
  end

  test "a Chicago cohort defaults to upcoming and can still be held before its local start date" do
    attributes = { curriculum: @foreign.curriculum, school_id: @other.id, start_date: Date.new(2026, 7, 7) }
    cohort = travel_to Time.utc(2026, 7, 6, 14) do
      Cohort.create!(**attributes, name: "Chicago cohort").tap do |record|
        assert record.upcoming?
        assert record.update(status: :upcoming, name: "Still upcoming"), record.errors.full_messages.join(", ")
      end
    end

    travel_to Time.utc(2026, 7, 7, 5, 5) do
      assert Cohort.create!(**attributes, name: "Starts today").active?
      refute cohort.update(status: :upcoming, name: "Already started")
      assert cohort.errors[:status].any?
    end
  end

  test "Chicago personal pace shows the local date of the final project cutoff" do
    travel_to Time.utc(2027, 3, 1, 16) do
      @foreign.update!(course_delivery: "guided", learner_pace_weeks: [ 3 ], start_date: Date.new(2027, 2, 15))
      @foreign_lesson.update!(lesson_type: :project)

      put "/api/v1/enrollments/#{@foreign_enrollment.id}/pace", params: { weeks: 3 }, headers: auth(@other_student, @other.slug), as: :json
      assert_response :ok
      pace = response.parsed_body.fetch("personal_pace")
      assert_equal "2027-03-07", pace.fetch("ends_on")
      assert_equal "2027-03-07", pace.fetch("final_project").fetch("due_on")
    end
  end

  test "replanning a Chicago learner keeps a final extension on its local date" do
    travel_to Time.utc(2027, 3, 1, 16) do
      @foreign.update!(course_delivery: "guided", learner_pace_weeks: [ 3, 4 ], start_date: Date.new(2027, 2, 15))
      @foreign_lesson.update!(lesson_type: :project)
      LearnerPace.new(@foreign_enrollment).choose!(weeks: 3, actor: @other_student)
      post "/api/v1/enrollments/#{@foreign_enrollment.id}/extensions", params: {
        scope: "final", submissions_close_at: "2027-03-21T23:59:59-05:00", reason: "Approved extension"
      }, headers: auth(@other_teacher, @other.slug), as: :json
      assert_response :ok

      put "/api/v1/enrollments/#{@foreign_enrollment.id}/pace", params: { weeks: 4 }, headers: auth(@other_student, @other.slug), as: :json
      assert_response :ok
      plan = @foreign_enrollment.reload.learning_plan
      assert_equal Date.new(2027, 3, 21), plan.target_date
      assert_equal "2027-03-21", plan.milestones.last.fetch("due_on")
    end
  end

  test "GitHub gate allows CSG panels and denies the other school's panels" do
    other_admin = member(@other, :admin)
    @cohort.update!(github_organization_name: "csg-test-org")
    org_service = Object.new
    org_service.define_singleton_method(:status_for) { |users| users.map { |user| { user_id: user.id } } }
    provider_calls = 0
    provider = ->(organization:, token:) do
      assert_equal "csg-test-org", organization
      provider_calls += 1
      org_service
    end

    GithubOrganizationAccessService.stub(:new, provider) do
      get "#{path(@cohort)}/github_access", headers: auth(@admin)
      assert_response :ok
      assert_equal [ @student.id ], response.parsed_body.fetch("statuses").pluck("user_id")

      get "#{path(@cohort)}/github_sync_health", headers: auth(@admin)
      assert_response :ok
      assert_equal @cohort.id, response.parsed_body["cohort_id"]
      assert_equal [ @student.id ], response.parsed_body.fetch("learners").pluck("user_id")

      %w[github_access github_sync_health].each do |panel|
        get "#{path(@foreign)}/#{panel}", headers: auth(other_admin, "actualize")
        assert_response :forbidden
        assert_equal "school_integration_unavailable", response.parsed_body["code"]
      end
    end
    assert_equal 1, provider_calls
  end

  test "F6 creates a default messaging workspace visible only in the cohort's school" do
    other_admin = member(@other, :admin)
    schools = [ [ @csg, @cohort, @admin ], [ @other, @foreign, other_admin ] ]
    created = schools.map do |school, existing_cohort, admin|
      post "/api/v1/cohorts", headers: auth(admin, school.slug), as: :json,
        params: { name: "Messaging #{school.slug}", start_date: Date.current, curriculum_id: existing_cohort.curriculum_id }
      assert_response :created
      cohort = Cohort.find(response.parsed_body.dig("cohort", "id"))
      workspace = cohort.workspace
      assert_equal school.id, workspace.school_id
      channel = workspace.channels.sole
      assert_equal [ "Class Chat", school.id, cohort.id ], channel.values_at(:name, :school_id, :cohort_id)
      workspace
    end

    schools.zip(created).each do |(school, _existing_cohort, admin), workspace|
      get "/api/v1/workspaces", headers: auth(admin, school.slug)
      assert_response :ok
      listed_ids = response.parsed_body.fetch("workspaces").pluck("id")
      assert_equal [ workspace.id ], listed_ids & created.map(&:id)
    end
  end

  test "new cohorts and readiness refuse foreign body IDs and another school has no CSG alumni default" do
    input = { name: "New alumni", cohort_type: :alumni, start_date: Date.current, curriculum_id: @cohort.curriculum_id }
    post "/api/v1/cohorts", params: input.merge(curriculum_id: @foreign.curriculum_id), headers: auth(@admin), as: :json
    assert_response :not_found
    post "/api/v1/cohorts", params: input.merge(support_instructor_id: @other_teacher.id), headers: auth(@admin), as: :json
    assert_response :not_found

    %i[patch post].each do |method|
      suffix = method == :post ? "/setup_readiness" : ""
      [ { curriculum_id: @foreign.curriculum_id }, { support_instructor_id: @other_teacher.id } ].each do |params|
        public_send(method, "#{path(@cohort)}#{suffix}", params: params, headers: auth(@admin), as: :json)
        assert_response :not_found
      end
    end

    post "#{path(@cohort)}/setup_readiness", params: { support_instructor_id: @teacher.id }, headers: auth(@admin), as: :json
    assert_response :ok
    assert_equal true, response.parsed_body.dig("readiness", "support_instructor_set")

    post "/api/v1/cohorts", params: input, headers: auth(@admin), as: :json
    assert_response :created
    assert_equal Cohort::CSG_ALUMNI_GITHUB_ORGANIZATION, response.parsed_body.dig("cohort", "github_organization_name")
    assert_equal @csg.id, Cohort.find(response.parsed_body.dig("cohort", "id")).school_id

    other_admin = member(@other, :admin)
    post "/api/v1/cohorts", params: input.merge(curriculum_id: @foreign.curriculum_id), headers: auth(other_admin, "actualize"), as: :json
    assert_response :created
    assert_nil response.parsed_body.dig("cohort", "github_organization_name")
  end

  test "single and bulk enroll only same-school learners and reject mixed identifiers atomically" do
    a = member(@csg, :student)
    b = member(@csg, :student)
    paused = member(@csg, :student, state: :paused)
    [ @other_student, paused ].each do |user|
      post "#{path(@cohort)}/enrollments", params: { user_id: user.id }, headers: auth(@admin), as: :json
      assert_response :not_found
    end

    post "#{path(@cohort)}/enrollments", params: { user_id: a.id }, headers: auth(@admin), as: :json
    assert_response :created
    enrollment = @cohort.enrollments.find_by!(user: a)
    assert_equal [ @csg.id, @cohort.curriculum_id ], enrollment.teaching_assignment_keys.values
    assert_equal [ @csg.id ], enrollment.module_assignments.distinct.pluck(:school_id)

    url = "#{path(@cohort)}/enrollments/bulk"
    same = { email: b.email, user_id: b.id }
    [ { email: @other_student.email, user_id: @other_student.id }, { email: a.email, user_id: @other_student.id } ].each do |foreign|
      assert_no_difference [ "Enrollment.count", "ModuleAssignment.count", "Notification.count", "User.count" ] do
        post url, params: { rows: [ same, foreign ] }, headers: auth(@admin), as: :json
        assert_response :not_found
      end
    end
    assert_difference "Enrollment.count", 1 do
      post url, params: { rows: [ same, { email: a.email } ] }, headers: auth(@admin), as: :json
      assert_response :ok
      assert_equal %w[enrolled already_enrolled], response.parsed_body.fetch("results").pluck("status")
    end
    assert_equal [ @csg.id ], @cohort.enrollments.find_by!(user: b).module_assignments.distinct.pluck(:school_id)

    get "#{path(@cohort)}/enrollments", headers: auth(@admin)
    assert_response :ok
    assert_equal [ @student.id, a.id, b.id ].sort, response.parsed_body.fetch("enrollments").pluck("user_id").sort
    [ :get, :patch, :delete ].each do |method|
      public_send(method, "/api/v1/enrollments/#{@foreign_enrollment.id}", headers: auth(@admin), as: :json)
      assert_response :not_found
    end
    [ :get, :post ].each do |method|
      public_send(method, "#{path(@foreign)}/enrollments", headers: auth(@admin), as: :json)
      assert_response :not_found
    end
    post "#{path(@foreign)}/enrollments/bulk", headers: auth(@admin), as: :json
    assert_response :not_found
  end

  test "staff grants use active local roles for both the recipient and acting admin" do
    url = "#{path(@cohort)}/instructor_assignments"
    inactive = member(@csg, :instructor, state: :paused, platform_role: :instructor)
    [ inactive, @other_teacher, @student ].each do |user|
      post url, params: { user_id: user.id }, headers: auth(@admin), as: :json
      assert_response :not_found
    end

    teacher = member(@csg, :instructor)
    post url, params: { user_id: teacher.id }, headers: auth(@admin), as: :json
    assert_response :created
    patch "#{url}/#{teacher.id}/lesson_editing", params: { can_edit_lessons: true }, headers: auth(@admin), as: :json
    assert_response :ok
    assert_equal @admin.id, response.parsed_body.dig("instructor", "edit_granted_by", "id")
    patch "#{url}/#{@other_teacher.id}/lesson_editing", params: { can_edit_lessons: true }, headers: auth(@admin), as: :json
    assert_response :not_found
    delete "#{url}/#{@other_teacher.id}", headers: auth(@admin)
    assert_response :not_found
    delete "#{url}/#{teacher.id}", headers: auth(@admin)
    assert_response :no_content

    @csg.school_memberships.find_by!(user: @teacher).update!(state: :revoked)
    get url, headers: auth(@admin)
    assert_response :ok
    assert_empty response.parsed_body.fetch("instructors")
    patch "#{url}/#{@teacher.id}/lesson_editing", params: { can_edit_lessons: true }, headers: auth(@admin), as: :json
    assert_response :not_found
    get path(@cohort), headers: auth(@teacher)
    assert_response :forbidden
    foreign_url = "#{path(@foreign)}/instructor_assignments"
    get foreign_url, headers: auth(@admin)
    assert_response :not_found
    post foreign_url, params: { user_id: @teacher.id }, headers: auth(@admin), as: :json
    assert_response :not_found
    patch "#{foreign_url}/#{@other_teacher.id}/lesson_editing", params: { can_edit_lessons: true }, headers: auth(@admin), as: :json
    assert_response :not_found
    delete "#{foreign_url}/#{@other_teacher.id}", headers: auth(@admin)
    assert_response :not_found
  end

  test "module and lesson assignments reject foreign paths and foreign or wrong-curriculum bodies" do
    @foreign_enrollment.lesson_assignments.create!(lesson: @foreign_lesson, unlocked: true)
    [
      [ :module, @mod, @foreign_mod, @different_mod ],
      [ :lesson, @lesson, @foreign_lesson, @different_lesson ]
    ].each do |kind, target, foreign, different|
      collection = "#{kind}_assignments"
      parent = "/api/v1/enrollments/#{@enrollment.id}/#{collection}"
      foreign_parent = "/api/v1/enrollments/#{@foreign_enrollment.id}/#{collection}"
      foreign_assignment = @foreign_enrollment.public_send(collection).first
      key = :"#{kind}_id"

      get foreign_parent, headers: auth(@teacher)
      assert_response :not_found
      post foreign_parent, params: { key => foreign.id }, headers: auth(@teacher), as: :json
      assert_response :not_found
      [ :get, :patch, :delete ].each do |method|
        public_send(method, "/api/v1/#{collection}/#{foreign_assignment.id}", headers: auth(@teacher), as: :json)
        assert_response :not_found
      end

      post parent, params: { key => target.id, unlocked: true }, headers: auth(@teacher), as: :json
      assert_response :created
      assignment = @enrollment.public_send(collection).find_by!(key => target.id)
      record_url = "/api/v1/#{collection}/#{assignment.id}"
      [ foreign, different ].each do |record|
        post parent, params: { key => record.id }, headers: auth(@teacher), as: :json
        assert_response :not_found
        patch record_url, params: { key => record.id }, headers: auth(@teacher), as: :json
        assert_response :not_found
        assert_equal target.id, assignment.reload.public_send(key)
      end
      patch record_url, params: { unlocked: false }, headers: auth(@teacher), as: :json
      assert_response :ok
      get record_url, headers: auth(@teacher)
      assert_response :ok
      get parent, headers: auth(@teacher)
      assert_response :ok
      assert_equal [ assignment.id ], response.parsed_body.fetch(collection).pluck("id")
      delete record_url, headers: auth(@teacher)
      assert_response :no_content
    end
  end

  test "course outlines and windows join the exact cohort and curriculum" do
    get "/api/v1/course_outline", headers: auth(@student)
    assert_response :ok
    assert_equal @cohort.id, response.parsed_body.dig("outline", "cohort", "id")
    assert_equal [ @mod.id ], response.parsed_body.dig("outline", "modules").pluck("id")

    get "/api/v1/course_outline", params: { cohort_id: @cohort.id, student_id: @student.id }, headers: auth(@teacher)
    assert_response :ok
    get "/api/v1/course_outline", params: { cohort_id: @cohort.id, student_id: @other_student.id }, headers: auth(@teacher)
    assert_response :not_found
    get "/api/v1/course_outline", params: { cohort_id: @foreign.id, student_id: @other_student.id }, headers: auth(@admin)
    assert_response :not_found

    windows = { windows: [ { week_number: 1, submissions_close_at: "2026-12-04T15:00:00Z" } ] }
    [ [ @foreign, @foreign_mod ], [ @cohort, @foreign_mod ], [ @cohort, @different_mod ], [ @foreign, @mod ] ].each do |cohort, mod|
      patch "#{path(cohort)}/modules/#{mod.id}/submission_windows", params: windows, headers: auth(@admin), as: :json
      assert_response :not_found
    end
    patch "#{path(@cohort)}/modules/#{@mod.id}/submission_windows", params: windows, headers: auth(@admin), as: :json
    assert_response :ok
    window = @cohort.cohort_module_submission_windows.sole
    assert_equal [ @csg.id, @cohort.curriculum_id, @admin.id ], window.values_at(:school_id, :curriculum_id, :created_by_id)

    [ @foreign_mod, @different_mod ].each do |mod|
      patch "#{path(@cohort)}/module_access", params: { module_id: mod.id, assigned: true }, headers: auth(@admin), as: :json
      assert_response :not_found
    end
    patch "#{path(@cohort)}/module_access", params: { module_id: @mod.id, assigned: true }, headers: auth(@admin), as: :json
    assert_response :ok
    assert_equal @csg.id, @cohort.cohort_module_schedules.sole.school_id
  end

  test "partial ownership never treats untagged teaching rows as assigned or visible" do
    unowned_module = @cohort.curriculum.modules.create!(name: "Untagged module")
    CurriculumModule.where(id: unowned_module.id).update_all(school_id: nil)
    unowned_lesson = @mod.lessons.create!(title: "Untagged lesson")
    Lesson.where(id: unowned_lesson.id).update_all(school_id: nil, curriculum_id: nil)
    @cohort.update!(content_defaults: @cohort.content_defaults.merge(unowned_module.id.to_s => { assigned: true }))

    learner = member(@csg, :student)
    post "#{path(@cohort)}/enrollments/bulk", params: { rows: [ { email: learner.email } ] }, headers: auth(@admin), as: :json
    assert_response :ok
    assert_equal [ @mod.id ], @cohort.enrollments.find_by!(user: learner).module_assignments.pluck(:module_id)

    get "#{path(@cohort)}/student_view", headers: auth(@teacher)
    assert_response :ok
    assert_equal [ @lesson.id ], response.parsed_body.dig("student_view", "modules", 0, "lessons").pluck("id")
    refute_includes response.body, unowned_lesson.title

    patch "#{path(@cohort)}/modules/#{@mod.id}/submission_windows",
      params: { windows: [ { week_number: 1, submissions_close_at: "2026-12-04T15:00:00Z" } ] }, headers: auth(@admin), as: :json
    assert_response :ok
    assert_equal 1, response.parsed_body.dig("submission_windows", 0, "lessons_count")

    assignment = @enrollment.module_assignments.sole
    ModuleAssignment.where(id: assignment.id).update_all(school_id: nil, curriculum_id: nil, unlocked: false)
    previous = @cohort.reload.content_defaults
    patch "#{path(@cohort)}/module_access", params: { module_id: @mod.id, assigned: true, unlocked: true }, headers: auth(@admin), as: :json
    assert_response :not_found
    assert_equal previous, @cohort.reload.content_defaults
    assert_equal false, assignment.reload.unlocked
    assert_nil assignment.school_id
  end

  test "scoped alumni transition skips revoked learners and never adopts untagged assignments" do
    revoked = member(@csg, :student, state: :revoked)
    revoked_enrollment = @cohort.enrollments.create!(user: revoked)
    untagged = @enrollment.module_assignments.sole
    ModuleAssignment.where(id: untagged.id).update_all(school_id: nil, curriculum_id: nil, unlocked: false)
    learner = member(@csg, :student)
    owned_enrollment = @cohort.enrollments.create!(user: learner)
    owned = owned_enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: false)

    patch path(@cohort), params: { cohort_type: :alumni }, headers: auth(@admin), as: :json
    assert_response :ok
    assert owned.reload.unlocked?
    assert_empty revoked_enrollment.module_assignments
    refute untagged.reload.unlocked?
    assert_nil untagged.school_id

    patch "/api/v1/enrollments/#{owned_enrollment.id}", params: { status: :paused }, headers: auth(@admin), as: :json
    assert_response :ok
    ModuleAssignment.where(id: owned.id).update_all(school_id: nil, curriculum_id: nil, unlocked: false)
    patch "/api/v1/enrollments/#{owned_enrollment.id}", params: { status: :active }, headers: auth(@admin), as: :json
    assert_response :ok
    refute owned.reload.unlocked?
    assert_nil owned.school_id
  end

  test "scoped teaching helpers and staff history respect cohort ownership" do
    context = SchoolContext.resolve(user: @admin, selector: "csg")
    assert_empty @foreign.teaching_modules(context: context)
    assert_empty @foreign.teaching_lessons(context: context)
    assert_empty @foreign.published_teaching_lessons(@mod, context: context)
    assert_empty @cohort.published_teaching_lessons(@foreign_mod, context: context)

    @csg.school_memberships.find_by!(user: @student).update!(state: :revoked)
    assert_empty @cohort.roster(context: context)
    scope = StaffCohortScope.new(@admin, context: context)
    assert_equal [ @enrollment.id ], Enrollment.where(id: scope.enrollment_ids(@cohort.curriculum_id)).ids
  end

  test "scoped previews ignore untagged schedules windows and content" do
    @enrollment.module_assignments.destroy_all
    @lesson.content_blocks.update_all(school_id: nil, curriculum_id: nil)
    CohortModuleSchedule.insert_all!([ { cohort_id: @cohort.id, module_id: @mod.id, start_date: Date.current } ])
    CohortModuleSubmissionWindow.insert_all!([ {
      cohort_id: @cohort.id, module_id: @mod.id, week_number: 1, submissions_close_at: 1.day.ago
    } ])

    get "#{path(@cohort)}/student_view", headers: auth(@teacher)
    assert_response :ok
    mod = response.parsed_body.dig("student_view", "modules", 0)
    assert_equal false, mod.fetch("assigned")
    assert_equal 0, mod.dig("lessons", 0, "content_blocks_count")
    assert_equal "open", mod.dig("lessons", 0, "submission_window", "status")

    get path(@cohort), headers: auth(@admin)
    assert_response :ok
    assert_equal true, response.parsed_body.dig("cohort", "modules", 0, "uses_default_start_date")
    assert_equal false, response.parsed_body.dig("cohort", "offering_readiness", "published_content")
  end

  test "legacy bulk preserves valid results and refuses foreign-only learners" do
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    admin = User.create!(email: "legacy-admin@example.test", clerk_id: "legacy-admin", role: :admin)
    emails = [ @other_student.email, "new-legacy-learner@example.test" ]
    url = "#{path(@cohort)}/enrollments/bulk"

    assert_no_difference "Notification.count" do
      post url, params: { rows: emails.map { |email| { email: email } } }, headers: auth(admin), as: :json
      assert_response :ok
    end
    refused, enrolled = response.parsed_body.fetch("results")
    assert_equal({ "row" => 1, "email" => emails.first, "status" => "error", "error" => "Learner not found" }, refused)
    assert_equal "enrolled", enrolled.fetch("status")
    assert_equal enrolled.fetch("user_id"), @cohort.enrollments.find(enrolled.fetch("enrollment_id")).user_id
    assert_not @cohort.enrollments.exists?(user: @other_student)
  end

  test "tagged legacy writes without required staff memberships return a clear 422" do
    admin = User.create!(email: "rollback-admin@example.test", clerk_id: "rollback-admin", role: :admin)
    support = User.create!(email: "rollback-support@example.test", clerk_id: "rollback-support", role: :instructor)
    @teacher.update!(role: :instructor)
    window = @cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: 1,
      submissions_close_at: Time.iso8601("2026-12-03T15:00:00Z"), created_by: @admin, updated_by: @admin)
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @cohort.cohort_instructor_assignments.create!(user: support)
    base = path(@cohort)
    [
      [ "#{base}/modules/#{@mod.id}/submission_windows", { windows: [ { week_number: 1, submissions_close_at: "2026-12-04T15:00:00Z" } ] } ],
      [ "#{base}/instructor_assignments/#{@teacher.id}/lesson_editing", { can_edit_lessons: true } ],
      [ base, { support_instructor_id: support.id } ]
    ].each do |url, payload|
      patch url, params: payload, headers: auth(admin), as: :json
      assert_response :unprocessable_entity
      assert_equal [ "This change requires school membership for the staff involved." ], response.parsed_body["errors"]
    end
    assert_equal @admin.id, window.reload.updated_by_id
    refute @cohort.cohort_instructor_assignments.find_by!(user: @teacher).can_edit_lessons?
    assert_nil @cohort.reload.support_instructor_id
  end

  test "assignment writes recheck stale instructor membership under school lock" do
    context = SchoolContext.resolve(user: @teacher, selector: "csg")
    original = SchoolContext.method(:resolve)
    SchoolContext.define_singleton_method(:resolve) do |user:, **options|
      user.id == context.user_id ? context : original.call(user: user, **options)
    end
    @csg.school_memberships.find_by!(user: @teacher).update!(state: :revoked)
    %w[module lesson].each do |kind|
      id = kind == "module" ? @mod.id : @lesson.id
      post "/api/v1/enrollments/#{@enrollment.id}/#{kind}_assignments",
        params: { "#{kind}_id" => id, unlocked: false }, headers: auth(@teacher), as: :json
      assert_response :forbidden
    end
    assert @enrollment.module_assignments.sole.unlocked?
    assert_empty @enrollment.lesson_assignments
  ensure
    SchoolContext.define_singleton_method(:resolve, original) if original
  end

  test "lesson assignment writes refuse a learner who left the roster before the school lock" do
    membership = @csg.school_memberships.find_by!(user: @student)
    before_school_lock(Api::V1::LessonAssignmentsController, -> { membership.update!(state: :revoked) }) do
      post "/api/v1/enrollments/#{@enrollment.id}/lesson_assignments",
        params: { lesson_id: @lesson.id, unlocked: true }, headers: auth(@teacher), as: :json
      assert_response :not_found
    end
    assert_empty @enrollment.lesson_assignments
  end

  test "module assignment update re-fetches the row after taking the school lock" do
    assignment = @enrollment.module_assignments.sole
    before_school_lock(Api::V1::ModuleAssignmentsController, -> { assignment.delete }) do
      patch "/api/v1/module_assignments/#{assignment.id}", params: { unlocked: false }, headers: auth(@teacher), as: :json
      assert_response :not_found
    end
    assert_not ModuleAssignment.exists?(assignment.id)
  end

  test "module assignment delete refuses a cohort that became alumni before the school lock" do
    assignment = @enrollment.module_assignments.sole
    before_school_lock(Api::V1::ModuleAssignmentsController, -> { @cohort.update_columns(cohort_type: :alumni) }) do
      delete "/api/v1/module_assignments/#{assignment.id}", headers: auth(@teacher), as: :json
      assert_response :unprocessable_entity
    end
    assert_equal assignment.id, @enrollment.module_assignments.sole.id
  end

  test "admins manage same-school enrollment history for paused and revoked learners" do
    %i[paused revoked].each do |state|
      learner = member(@csg, :student, state: state)
      enrollment = @cohort.enrollments.create!(user: learner)
      url = "/api/v1/enrollments/#{enrollment.id}"

      get url, headers: auth(@admin)
      assert_response :ok
      assert_equal enrollment.id, response.parsed_body.dig("enrollment", "id")
      patch url, params: { status: "dropped" }, headers: auth(@admin), as: :json
      assert_response :ok
      assert enrollment.reload.dropped?
      delete url, headers: auth(@admin)
      assert_response :no_content
      assert_not Enrollment.exists?(enrollment.id)

      post "#{path(@cohort)}/enrollments", params: { user_id: learner.id }, headers: auth(@admin), as: :json
      assert_response :not_found
      assert_not @cohort.enrollments.exists?(user: learner)
    end
  end

  test "activated CSG enrollments keep legacy auto-copy without enabling it for other schools" do
    [ [ @cohort, @csg ], [ @foreign, @other ] ].each do |cohort, school|
      source = cohort.cohort_files.create!(kind: :doc, title: "Plan", doc_content: "Class plan", auto_copy_to_students: true, ready: true)
      learner = member(school, :student)
      cohort.enrollments.create!(user: learner)
      copies = cohort.cohort_files.where(student_id: learner.id).pluck(:source_file_id)
      assert_equal school == @csg ? [ source.id ] : [], copies
    end
  end

  private

  def before_school_lock(controller, change)
    controller.define_method(:with_school_membership_lock) do |role, &block|
      change.call
      super(role, &block)
    end
    controller.class_eval { private :with_school_membership_lock }
    yield
  ensure
    controller.remove_method(:with_school_membership_lock)
  end

  def freeze_before_nominal_start(today)
    @foreign.update!(start_date: today + 2, status: :active)
    @foreign_enrollment.module_assignments.sole.update!(unlocked: false)
    publish_release(@foreign, CohortLearningDateAdjustment.lesson_key(@foreign_lesson.id), today + 2, today, frozen_at: Time.utc(2027, 3, 16, 5))
  end

  def publish_release(cohort, key, nominal, effective, frozen_at: nil)
    CohortLearningDateAdjustment.create!(cohort: cohort, school_id: cohort.school_id, schedule_item_key: key,
      nominal_value: nominal.iso8601, effective_value: effective.iso8601, frozen_at: frozen_at)
  end

  def release_preview
    get "#{path(@foreign)}/release_communications", headers: auth(@other_teacher, @other.slug)
    assert_response :ok
    response.parsed_body.dig("release_communications", "upcoming_releases")
  end

  def assert_release_readers(date, available:)
    assignment = @foreign_enrollment.module_assignments.sole
    headers = auth(@other_student, @other.slug)
    assert_equal date, @foreign_lesson.unlock_date(@foreign, assignment)
    assert_equal available, @foreign_lesson.available?(@foreign, assignment)
    get "/api/v1/lessons/#{@foreign_lesson.id}", params: { cohort_id: @foreign.id }, headers: headers
    assert_response(available ? :ok : :forbidden)
    get "/api/v1/dashboard", params: { cohort_id: @foreign.id }, headers: headers
    assert_response :ok
    mod = response.parsed_body.dig("dashboard", "modules").sole
    assert_equal [ available, available ], mod.values_at("available", "unlocked")
    get "/api/v1/course_outline", params: { cohort_id: @foreign.id }, headers: headers
    assert_response :ok
    group = response.parsed_body.dig("outline", "modules", 0, "groups", 0)
    assert_equal date.iso8601, group["opens_on"]
    assert_equal available, group.dig("lessons", 0, "available")

    progress = LearnerProgress.for_all([ @foreign_enrollment ]).fetch(@foreign_enrollment.id)
    assert_equal date, progress.scheduled_on(@foreign_lesson)
    assert_equal(available ? 1 : 0, progress.released.fetch(:total))

    context = SchoolContext.for_school(@other_student, @other.id)
    lookup_sql = []
    collect_lookup = ->(*, payload) { lookup_sql << payload.slice(:name, :sql) unless payload[:name] == "SCHEMA" }
    access = ActiveSupport::Notifications.subscribed(collect_lookup, "sql.active_record") do
      LessonReadAccess.lookup(@other_student, @foreign_lesson.id, cohort_id: @foreign.id, context: context)
    end
    assert_equal available, access.allowed?

    by_user = LessonReadAccess.check_users([ @other_student ], @foreign_lesson, cohort_id: @foreign.id, contexts: { @other_student.id => context })
    assert_equal available, by_user.fetch(@other_student.id).allowed?
    by_cohort = LessonReadAccess.check_cohorts(@other_student, { @foreign.id => [ @foreign_lesson ] }, context: context)
    assert_equal available, by_cohort.fetch([ @foreign_lesson.id, @foreign.id ]).allowed?

    assert_equal 2, lookup_sql.count { |entry| entry[:name] == "LessonReadAccess" }
    assert_empty lookup_sql.reject { |entry| [ "LessonReadAccess", "School Load" ].include?(entry[:name]) }
    content_sql = lookup_sql.select { |entry| entry[:name] == "LessonReadAccess" }.pluck(:sql)
    assert_empty content_sql.grep(/title|"name"|\.name\b|description|\.\*|content_blocks|causes/), content_sql.join("\n")

    get "#{path(@foreign)}/student_view", headers: auth(@other_teacher, @other.slug)
    assert_response :ok
    lesson = response.parsed_body.dig("student_view", "modules", 0, "lessons", 0)
    assert_equal date.iso8601, lesson["unlock_date"]
    assert_equal available, lesson["available"]
    assert_equal date.iso8601, release_preview.dig(0, "release_date")
    assert_equal 1, release_preview.dig(0, "eligible_recipient_count")
  end

  def member(school, role, state: :active, platform_role: :student)
    key = SecureRandom.hex(6)
    User.create!(email: "#{key}@example.test", clerk_id: "user_#{key}", role: platform_role).tap do |user|
      school.school_memberships.create!(user: user, role: role, state: state)
    end
  end

  def course(school, name)
    curriculum = Curriculum.create!(name: name, school_id: school.id)
    mod = curriculum.modules.create!(name: "Module #{name}", school_id: school.id)
    lesson = mod.lessons.create!(title: "Lesson #{name}", school_id: school.id, curriculum_id: curriculum.id)
    lesson.content_blocks.create!(block_type: :text, title: "Step", school_id: school.id, curriculum_id: curriculum.id)
    cohort = Cohort.create!(name: name, curriculum: curriculum, school_id: school.id, start_date: Date.current - 7)
    [ cohort, mod, lesson ]
  end

  def enroll(cohort, user, mod)
    cohort.enrollments.create!(user: user).tap do |enrollment|
      enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
    end
  end

  def auth(user, slug = "csg")
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => slug }
  end

  def path(cohort)
    "/api/v1/cohorts/#{cohort.id}"
  end
end
