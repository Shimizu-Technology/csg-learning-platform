require "test_helper"
require_relative "../support/query_counter"

class FeatureSwitchesTest < ActionDispatch::IntegrationTest
  include QueryCounter

  # Snapshot of the shipped defaults, independent of the implementation map.
  LEGACY_DEFAULTS = {
    "private_meetings" => true, "office_hours" => true, "recordings" => true,
    "class_channels" => true, "knowledge_checks" => true, "help_requests" => true,
    "github_sync" => true, "announcements" => true, "interventions" => true,
    "learning_plans" => true, "student_experience_v2" => true
  }.freeze

  setup do
    @admin = User.create!(clerk_id: "switch_admin", email: "switch-admin@example.com", role: :admin)
    @student = User.create!(clerk_id: "switch_student", email: "switch-student@example.com", role: :student)
    @cohort = Cohort.create!(name: "Switch course", curriculum: Curriculum.create!(name: "Switch curriculum"), start_date: Date.current, status: :active)
    @enrollment = Enrollment.create!(user: @student, cohort: @cohort)
  end

  test "lazy creation recovers when another writer already inserted the row" do
    SchoolSetting.current.update!(features: { recordings: false })
    original = SchoolSetting.method(:find_by)
    first_lookup = true
    SchoolSetting.define_singleton_method(:find_by) do |**args|
      if first_lookup
        first_lookup = false
        nil
      else
        original.call(**args)
      end
    end
    as_user(@admin) { get "/api/v1/feature_settings", headers: @headers }
    assert_response :success
    assert_equal false, response.parsed_body.dig("features", "recordings")
    assert_equal 1, SchoolSetting.count
  ensure
    SchoolSetting.define_singleton_method(:find_by, original)
  end

  test "removed keys are filtered on read and ignored on write" do
    @cohort.update!(settings: { features: { course_community: false, recordings: false } })
    as_user(@admin) do
      get "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers
      assert_response :success
      assert_equal({ "recordings" => false }, response.parsed_body["overrides"])
      patch "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers, params: { features: { course_community: false, recordings: true } }, as: :json
      assert_response :success
      assert_equal({ "recordings" => true }, @cohort.reload.settings["features"])
      patch "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers, params: { features: { recordings: "bad" } }, as: :json
      assert_response :unprocessable_entity
    end
  end

  test "settings are cached per request and refreshed next request" do
    SchoolSetting.current
    queries = []
    subscriber = ->(_name, _start, _finish, _id, payload) { queries << payload[:sql] if payload[:sql].match?(/SELECT.*school_settings/) }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      as_user(@admin) { get "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers }
    end
    assert_response :success
    assert_equal 1, queries.size
    SchoolSetting.current.update!(features: { recordings: false })
    as_user(@admin) { get "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers }
    assert_equal false, response.parsed_body.dig("features", "recordings")
    assert_nil SchoolSetting::RequestCache.school_setting
  end

  test "GET falls back to defaults when lazy creation fails" do
    SchoolSetting.delete_all
    original = SchoolSetting.method(:create_or_find_by!)
    [ ActiveRecord::ReadOnlyError, ActiveRecord::StatementInvalid ].each do |error|
      SchoolSetting.define_singleton_method(:create_or_find_by!) do |**_args|
        connection.execute("INSERT INTO school_settings (missing_column) VALUES (1)") if error == ActiveRecord::StatementInvalid
        raise error, "insert unavailable"
      end
      get "/api/v1/course_offerings"
      assert_response :success
      assert_equal "automatic", response.parsed_body["public_catalog_mode"]
      as_user(@admin) { get "/api/v1/feature_settings", headers: @headers }
      assert_response :success
      assert_equal FeatureSwitches::DEFAULTS, response.parsed_body["features"]
      assert_equal 0, SchoolSetting.count # Failed INSERT must not poison the surrounding transaction.
    end
  ensure
    SchoolSetting.define_singleton_method(:create_or_find_by!, original)
  end

  test "all switches default on and explicit cohort values override school with nil inheriting" do
    assert_equal LEGACY_DEFAULTS, FeatureSwitches.for(cohort: @cohort).slice(*LEGACY_DEFAULTS.keys)
    SchoolSetting.current.update!(features: { recordings: false, office_hours: false })
    @cohort.update!(settings: { features: { recordings: true, office_hours: nil, help_requests: false } })
    resolved = FeatureSwitches.for(cohort: @cohort)
    assert resolved["recordings"]
    assert_not resolved["office_hours"]
    assert_not resolved["help_requests"]
    assert resolved["announcements"]
  end

  test "every registered switch has an explicit boolean default and future switches default off" do
    assert_equal FeatureSwitches::KEYS.sort, FeatureSwitches::DEFAULTS.keys.sort
    FeatureSwitches::KEYS.each do |key|
      assert_includes [ true, false ], FeatureSwitches::DEFAULTS.fetch(key), key
    end
    assert_equal LEGACY_DEFAULTS, FeatureSwitches::DEFAULTS.slice(*LEGACY_DEFAULTS.keys)
    FeatureSwitches::DEFAULTS.except(*LEGACY_DEFAULTS.keys).each do |key, default|
      assert_equal false, default, "New switch #{key} must default Off"
    end
  end

  test "every shipped key keeps its no settings and no school row behaviour" do
    SchoolSetting.delete_all
    assert_equal LEGACY_DEFAULTS, FeatureSwitches.school(read_only: true).slice(*LEGACY_DEFAULTS.keys)
    assert_equal 0, SchoolSetting.count
    assert_equal LEGACY_DEFAULTS, FeatureSwitches.school.slice(*LEGACY_DEFAULTS.keys)
    assert_equal LEGACY_DEFAULTS, FeatureSwitches.for(cohort: @cohort).slice(*LEGACY_DEFAULTS.keys)
    assert_empty @cohort.reload.settings
  end

  test "every shipped key keeps school override cohort override and inherit behaviour" do
    [ true, false ].each do |school_value|
      SchoolSetting.current.update!(features: LEGACY_DEFAULTS.transform_values { school_value })
      assert_equal LEGACY_DEFAULTS.transform_values { school_value }, FeatureSwitches.for(cohort: @cohort).slice(*LEGACY_DEFAULTS.keys)
      @cohort.update!(settings: { features: LEGACY_DEFAULTS.transform_values { !school_value } })
      assert_equal LEGACY_DEFAULTS.transform_values { !school_value }, FeatureSwitches.for(cohort: @cohort).slice(*LEGACY_DEFAULTS.keys)
      @cohort.update!(settings: { features: LEGACY_DEFAULTS.transform_values { nil } })
      assert_equal LEGACY_DEFAULTS.transform_values { school_value }, FeatureSwitches.for(cohort: @cohort).slice(*LEGACY_DEFAULTS.keys)
    end
    @cohort.update!(settings: { features: { student_experience_v2: false } })
    SchoolSetting.current.update!(features: {})
    assert_equal LEGACY_DEFAULTS.merge("student_experience_v2" => false), FeatureSwitches.for(cohort: @cohort).slice(*LEGACY_DEFAULTS.keys)
  end

  test "read only school resolution does one read and batching cohorts adds no queries" do
    [ false, true ].each do |existing|
      SchoolSetting.delete_all
      SchoolSetting.current.update!(features: { recordings: false }) if existing
      school = nil
      queries = capture_queries { school = FeatureSwitches.school(read_only: true) }
      assert_equal 1, queries.size
      assert_match(/SELECT.*school_settings/, queries.sole)
      assert_equal 0, count_queries { 10.times { FeatureSwitches.for(cohort: @cohort, school: school) } }
      assert_equal existing ? 1 : 0, SchoolSetting.count
    end
  end

  test "a future off default inherits overrides validates and reaches the admin payload" do
    defaults, keys = FeatureSwitches::DEFAULTS, FeatureSwitches::KEYS
    FeatureSwitches.send(:remove_const, :DEFAULTS)
    FeatureSwitches.const_set(:DEFAULTS, defaults.merge("future_test_switch" => false).freeze)
    FeatureSwitches.send(:remove_const, :KEYS)
    FeatureSwitches.const_set(:KEYS, FeatureSwitches::DEFAULTS.keys.freeze)

    SchoolSetting.delete_all
    assert_equal false, FeatureSwitches.school(read_only: true).fetch("future_test_switch")
    assert_equal false, FeatureSwitches.for(cohort: @cohort).fetch("future_test_switch")
    as_user(@admin) do
      get "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("defaults", "future_test_switch")
      assert_equal false, response.parsed_body.dig("features", "future_test_switch")
      patch "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers, params: { features: { future_test_switch: true } }, as: :json
      assert_response :success
      assert_equal true, @cohort.reload.settings.dig("features", "future_test_switch")
      assert_equal true, response.parsed_body.dig("features", "future_test_switch")
      patch "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers, params: { features: { future_test_switch: nil } }, as: :json
      assert_response :success
      assert_equal false, response.parsed_body.dig("features", "future_test_switch")
    end
    SchoolSetting.current.update!(features: { future_test_switch: true })
    assert_equal true, FeatureSwitches.for(cohort: @cohort.reload).fetch("future_test_switch")
    assert_raises(ArgumentError) { FeatureSwitches.validate!("future_test_switch" => "on") }
  ensure
    FeatureSwitches.send(:remove_const, :DEFAULTS)
    FeatureSwitches.const_set(:DEFAULTS, defaults)
    FeatureSwitches.send(:remove_const, :KEYS)
    FeatureSwitches.const_set(:KEYS, keys)
  end

  test "admin settings preserve unrelated cohort configuration and audit actor and values" do
    @cohort.update!(settings: { "class_resources" => [], "recordings" => [] })
    as_user(@admin) do
      patch "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers, params: { features: { recordings: false, office_hours: nil } }, as: :json
    end
    assert_response :success
    assert_equal false, response.parsed_body.dig("features", "recordings")
    assert_equal [], @cohort.reload.settings["recordings"]
    assert_equal({ "recordings" => false }, @cohort.settings["features"])
    audit = FeatureSwitchChange.last
    assert_equal @admin, audit.actor
    assert_equal @cohort, audit.cohort
    assert_equal true, audit.before.dig("features", "recordings")
    assert_equal false, audit.after.dig("features", "recordings")
  end

  test "learners cannot change defaults and unknown switches are ignored" do
    as_user(@student) { patch "/api/v1/feature_settings", headers: @headers, params: { features: { recordings: false } }, as: :json }
    assert_response :forbidden
    as_user(@admin) { patch "/api/v1/feature_settings", headers: @headers, params: { features: { unknown: false } }, as: :json }
    assert_response :success
    assert_empty SchoolSetting.current.features
  end

  test "public catalog mode is available without authentication" do
    %w[automatic always hidden].each do |mode|
      SchoolSetting.current.update!(public_catalog_mode: mode)
      get "/api/v1/course_offerings"
      assert_response :success
      assert_equal mode, response.parsed_body["public_catalog_mode"]
    end
  end

  test "disabled office hours recordings help and meeting booking reject learner calls" do
    SchoolSetting.current.update!(features: FeatureSwitches::KEYS.index_with(false))
    as_user(@student) do
      get "/api/v1/cohorts/#{@cohort.id}/office_hours", headers: @headers
      assert_response :forbidden
      get "/api/v1/cohorts/#{@cohort.id}/recordings", headers: @headers
      assert_response :forbidden
      post "/api/v1/help_requests", headers: @headers, params: { help_request: { cohort_id: @cohort.id, context_type: "lesson", context_id: 1 } }, as: :json
      assert_response :forbidden
      get "/api/v1/private_meetings", headers: @headers
      assert_response :success
      assert_empty response.parsed_body["cohorts"]
      get "/api/v1/dashboard", headers: @headers, params: { cohort_id: @cohort.id }
      assert_response :success
      assert_equal false, response.parsed_body.dig("dashboard", "capabilities", "features", "recordings")
      assert_empty response.parsed_body.dig("dashboard", "office_hours")
      post "/api/v1/sessions", headers: @headers
      assert_equal false, response.parsed_body.dig("school", "features", "recordings")
    end
  end

  test "disabled announcements are hidden from lists and direct links" do
    announcement = Announcement.create!(title: "Synthetic update", body: "Practice", author: @admin, audience: :cohort, cohort: @cohort, published_at: Time.current)
    @cohort.update!(settings: { features: { announcements: false } })
    as_user(@student) do
      get "/api/v1/announcements", headers: @headers
      assert_response :success
      assert_empty response.parsed_body["announcements"]
      get "/api/v1/announcements/#{announcement.id}", headers: @headers
      assert_response :forbidden
    end
    as_user(@admin) { get "/api/v1/cohorts/#{@cohort.id}/recordings", headers: @headers }
    assert_response :success
  end

  test "empty feature maps reset school and cohort overrides" do
    as_user(@admin) do
      [ "/api/v1/feature_settings", "/api/v1/cohorts/#{@cohort.id}/feature_settings" ].each do |url|
        patch url, headers: @headers, params: { features: {} }, as: :json
        assert_response :success
      end
    end
  end

  test "cohort deletion preserves feature audit" do
    empty = Cohort.create!(name: "Disposable", curriculum: @cohort.curriculum, start_date: Date.current)
    as_user(@admin) do
      patch "/api/v1/cohorts/#{empty.id}/feature_settings", headers: @headers, params: { features: { recordings: false } }, as: :json
      assert_response :success
      audit = FeatureSwitchChange.last
      delete "/api/v1/cohorts/#{empty.id}", headers: @headers
      assert_response :success
      assert_nil audit.reload.cohort_id
      assert_equal({ "id" => empty.id, "name" => "Disposable" }, audit.after["cohort"])
      assert_equal audit.before["cohort"], audit.after["cohort"]
    end
  end

  test "removed stored keys are ignored" do
    @cohort.update!(settings: { features: { course_community: false, future: false } })
    assert_equal FeatureSwitches::DEFAULTS, FeatureSwitches.for(cohort: @cohort)
  end

  test "disabled learning features permit student lesson completion and preserve content" do
    mod = CurriculumModule.create!(curriculum: @cohort.curriculum, name: "Practice", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "Practice", position: 0, release_day: 0)
    checkpoint = lesson.content_blocks.create!(block_type: :checkpoint, position: 0, body: "Keep these instructions")
    checkpoint.create_knowledge_check!(prompt: "Two?", options: [ "1", "2" ], correct_option: 1, explanation: "Two")
    exercise = lesson.content_blocks.create!(block_type: :exercise, position: 1, filename: "practice.rb", submission_type: :prework_github_sync)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: mod, unlocked: true)
    @cohort.update!(settings: { features: { knowledge_checks: false, github_sync: false }, module_github_config: { mod.id.to_s => { requires_github: true } } })
    as_user(@student) do
      get "/api/v1/lessons/#{lesson.id}", headers: @headers, params: { cohort_id: @cohort.id }
      assert_response :success
      blocks = response.parsed_body.dig("lesson", "content_blocks")
      assert_equal "Keep these instructions", blocks.find { |b| b["id"] == checkpoint.id }["body"]
      assert_nil blocks.find { |b| b["id"] == checkpoint.id }["knowledge_check"]
      assert_equal "text_submission", blocks.find { |b| b["id"] == exercise.id }["submission_type"]
      patch "/api/v1/progress", headers: @headers, params: { cohort_id: @cohort.id, content_block_id: checkpoint.id, status: "completed" }, as: :json
      assert_response :success
      post "/api/v1/submissions", headers: @headers, params: { cohort_id: @cohort.id, content_block_id: exercise.id, text: "https://github.com/example/practice" }, as: :json
      assert_response :created
      get "/api/v1/dashboard", headers: @headers, params: { cohort_id: @cohort.id }
      assert_response :success
      assert_equal 100.0, response.parsed_body.dig("dashboard", "overall_progress", "percentage")
      get "/api/v1/cohorts/accessible", headers: @headers
      assert_equal false, response.parsed_body["cohorts"].first.dig("features", "github_sync")
    end
    assert_equal 2, @enrollment.progresses.completed.where(content_block_id: lesson.completion_block_ids).count
    as_user(@admin) do
      patch "/api/v1/cohorts/#{@cohort.id}/module_access", headers: @headers, params: { module_id: mod.id, requires_github: false }, as: :json
      assert_response :success
    end
    assert_equal false, @cohort.reload.settings.dig("features", "github_sync")
  end

  test "help history survives withdrawal and access errors do not disclose feature state" do
    request = HelpRequest.create!(student: @student, cohort: @cohort, context_type: :lesson, context_id: 1, context_label: "Practice", context_path: "/materials", category: :concept, message: "Help")
    @enrollment.update!(status: :dropped)
    as_user(@student) do
      get "/api/v1/help_requests", headers: @headers
      assert_response :success
      assert_equal [ request.id ], response.parsed_body["help_requests"].map { |r| r["id"] }
      [ @cohort.id, 999999 ].each do |id|
        post "/api/v1/help_requests", headers: @headers, params: { help_request: { cohort_id: id, context_type: "lesson", context_id: 1 } }, as: :json
        assert_response :forbidden
        assert_equal "You do not have access to this cohort", response.parsed_body["error"]
      end
    end
    @cohort.update!(settings: { features: { help_requests: false } })
    as_user(@student) { get "/api/v1/help_requests", headers: @headers }
    assert_empty response.parsed_body["help_requests"]
  end

  test "school announcements follow viewer cohort override in list and dashboard" do
    announcement = Announcement.create!(title: "School news", pinned: true, body: "Practice", author: @admin, audience: :global, published_at: Time.current)
    SchoolSetting.current.update!(features: { announcements: false })
    @cohort.update!(settings: { features: { announcements: true } })
    as_user(@student) do
      get "/api/v1/announcements", headers: @headers, params: { cohort_id: @cohort.id }
      assert_includes response.parsed_body["announcements"].map { |a| a["id"] }, announcement.id
      get "/api/v1/dashboard", headers: @headers, params: { cohort_id: @cohort.id }
      assert_includes response.parsed_body.dig("dashboard", "cohort", "announcements").map { |a| a["id"] }, announcement.id
      get "/api/v1/announcements", headers: @headers
      assert_empty response.parsed_body["announcements"]
    end
  end

  test "default dashboard feedback items retain main JSON contract" do
    mod = CurriculumModule.create!(curriculum: @cohort.curriculum, name: "Practice", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "Practice", position: 0, release_day: 0)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: mod, unlocked: true)
    %w[R A].each_with_index do |grade, position|
      block = lesson.content_blocks.create!(block_type: :exercise, position: position, submission_type: :text_submission)
      @student.submissions.create!(content_block: block, enrollment: @enrollment, submission_type: :text_submission, text: "Practice", grade: grade, graded_at: Time.current)
    end
    as_user(@student) { get "/api/v1/dashboard", headers: @headers, params: { cohort_id: @cohort.id } }
    assert_response :success
    dashboard = response.parsed_body["dashboard"]
    assert_equal %w[type submission_id content_block_id submission_type cohort_id lesson_id lesson_title content_block_title feedback submission_window submissions_closed].sort, dashboard["action_items"].first.keys.sort
    assert_equal %w[submission_id content_block_id cohort_id lesson_id lesson_title content_block_title grade feedback graded_at].sort, dashboard["recently_graded"].first.keys.sort
  end

  test "cohort settings writers preserve saved feature overrides" do
    as_user(@admin) do
      patch "/api/v1/cohorts/#{@cohort.id}/feature_settings", headers: @headers, params: { features: { recordings: false } }, as: :json
      %w[announcements class_resources].each do |key|
        patch "/api/v1/cohorts/#{@cohort.id}/#{key}", headers: @headers, params: { key => [] }, as: :json
        assert_response :success
        assert_equal false, @cohort.reload.settings.dig("features", "recordings")
      end
    end
  end

  test "self_paced_peer_space defaults off and requires both school activation and explicit cohort opt-in" do
    assert_equal false, FeatureSwitches.school(read_only: true).fetch("self_paced_peer_space")
    assert_equal false, FeatureSwitches.for(cohort: @cohort).fetch("self_paced_peer_space")

    [
      [ nil, nil, false ],
      [ false, true, false ],
      [ true, nil, false ],
      [ true, false, false ],
      [ true, true, true ]
    ].each do |school_val, cohort_val, expected|
      SchoolSetting.current.update!(features: school_val.nil? ? {} : { "self_paced_peer_space" => school_val })
      @cohort.update!(settings: { "features" => cohort_val.nil? ? {} : { "self_paced_peer_space" => cohort_val } })
      assert_equal expected, FeatureSwitches.for(cohort: @cohort.reload).fetch("self_paced_peer_space"),
        "expected #{expected} for school=#{school_val.inspect} cohort=#{cohort_val.inspect}"
    end
  end

  test "github_webhooks defaults off and requires both school activation and explicit cohort opt-in" do
    assert_equal false, FeatureSwitches.school(read_only: true).fetch("github_webhooks")
    assert_equal false, FeatureSwitches.for(cohort: @cohort).fetch("github_webhooks")
    assert_not FeatureSwitches.for_client(FeatureSwitches.for(cohort: @cohort)).key?("github_webhooks")

    [
      [ nil, nil, false ],
      [ false, true, false ],
      [ true, nil, false ],
      [ true, false, false ],
      [ true, true, true ]
    ].each do |school_val, cohort_val, expected|
      SchoolSetting.current.update!(features: school_val.nil? ? {} : { "github_webhooks" => school_val })
      @cohort.update!(settings: { "features" => cohort_val.nil? ? {} : { "github_webhooks" => cohort_val } })
      resolved = FeatureSwitches.for(cohort: @cohort.reload)
      assert_equal expected, resolved.fetch("github_webhooks"),
        "expected #{expected} for school=#{school_val.inspect} cohort=#{cohort_val.inspect}"
      client = FeatureSwitches.for_client(resolved)
      assert_not client.key?("github_webhooks")
    end
  end

  test "github_issue_delivery_v2 defaults off and requires both school activation and explicit cohort opt-in" do
    assert_equal false, FeatureSwitches.school(read_only: true).fetch("github_issue_delivery_v2")
    assert_equal false, FeatureSwitches.for(cohort: @cohort).fetch("github_issue_delivery_v2")

    [
      [ nil, nil, false ],
      [ false, true, false ],
      [ true, nil, false ],
      [ true, false, false ],
      [ true, true, true ]
    ].each do |school_val, cohort_val, expected|
      SchoolSetting.current.update!(features: school_val.nil? ? {} : { "github_issue_delivery_v2" => school_val })
      @cohort.update!(settings: { "features" => cohort_val.nil? ? {} : { "github_issue_delivery_v2" => cohort_val } })
      assert_equal expected, FeatureSwitches.for(cohort: @cohort.reload).fetch("github_issue_delivery_v2"),
        "expected #{expected} for school=#{school_val.inspect} cohort=#{cohort_val.inspect}"
    end
  end

  test "github_issue_delivery_v2 stays absent from full Off-cohort POST /api/v1/sessions payload even when school switch is On" do
    @cohort.update!(settings: { features: { student_experience_v2: false } })
    SchoolSetting.current.update!(features: { github_issue_delivery_v2: false })

    off_payload = nil
    as_user(@student) do
      post "/api/v1/sessions", headers: @headers
      assert_response :success
      off_payload = response.parsed_body
    end
    assert_not off_payload.dig("school", "features").key?("github_issue_delivery_v2")
    assert_not off_payload.dig("enrollments", 0, "cohort", "features").key?("github_issue_delivery_v2")

    SchoolSetting.current.update!(features: { github_issue_delivery_v2: true })
    on_payload = nil
    as_user(@student) do
      post "/api/v1/sessions", headers: @headers
      assert_response :success
      on_payload = response.parsed_body
    end

    assert_not on_payload.dig("school", "features").key?("github_issue_delivery_v2")
    assert_not on_payload.dig("enrollments", 0, "cohort", "features").key?("github_issue_delivery_v2")
    assert_equal off_payload, on_payload
  end

  test "github_grade_suggestions defaults off and requires both school activation and explicit cohort opt-in" do
    assert_equal false, FeatureSwitches.school(read_only: true).fetch("github_grade_suggestions")
    assert_equal false, FeatureSwitches.for(cohort: @cohort).fetch("github_grade_suggestions")
    assert_equal false, FeatureSwitches.enabled?(:github_grade_suggestions, cohort: @cohort)

    [
      [ nil, nil, false ],
      [ false, true, false ],
      [ true, nil, false ],
      [ true, false, false ],
      [ true, true, true ]
    ].each do |school_val, cohort_val, expected|
      SchoolSetting.current.update!(features: school_val.nil? ? {} : { "github_grade_suggestions" => school_val })
      @cohort.update!(settings: { "features" => cohort_val.nil? ? {} : { "github_grade_suggestions" => cohort_val } })
      assert_equal expected, FeatureSwitches.for(cohort: @cohort.reload).fetch("github_grade_suggestions"),
        "expected #{expected} for school=#{school_val.inspect} cohort=#{cohort_val.inspect}"
      assert_equal expected, FeatureSwitches.enabled?(:github_grade_suggestions, cohort: @cohort)
    end
  end

  test "github_grade_suggestions stays absent from full Off-cohort POST /api/v1/sessions payload even when school switch is On" do
    @cohort.update!(settings: { features: { student_experience_v2: false } })
    SchoolSetting.current.update!(features: { github_grade_suggestions: false })

    off_payload = nil
    as_user(@student) do
      post "/api/v1/sessions", headers: @headers
      assert_response :success
      off_payload = response.parsed_body
    end
    assert_not off_payload.dig("school", "features").key?("github_grade_suggestions")
    assert_not off_payload.dig("enrollments", 0, "cohort", "features").key?("github_grade_suggestions")

    SchoolSetting.current.update!(features: { github_grade_suggestions: true })
    on_payload = nil
    as_user(@student) do
      post "/api/v1/sessions", headers: @headers
      assert_response :success
      on_payload = response.parsed_body
    end

    assert_not on_payload.dig("school", "features").key?("github_grade_suggestions")
    assert_not on_payload.dig("enrollments", 0, "cohort", "features").key?("github_grade_suggestions")
    assert_equal off_payload, on_payload
  end

  test "github_reconciliation defaults off and requires both school activation and explicit cohort opt-in" do
    assert_equal false, FeatureSwitches.school(read_only: true).fetch("github_reconciliation")
    assert_equal false, FeatureSwitches.for(cohort: @cohort).fetch("github_reconciliation")
    assert_equal false, FeatureSwitches.enabled?(:github_reconciliation, cohort: @cohort)

    [
      [ nil, nil, false ],
      [ false, true, false ],
      [ true, nil, false ],
      [ true, false, false ],
      [ true, true, true ]
    ].each do |school_val, cohort_val, expected|
      SchoolSetting.current.update!(features: school_val.nil? ? {} : { "github_reconciliation" => school_val })
      @cohort.update!(settings: { "features" => cohort_val.nil? ? {} : { "github_reconciliation" => cohort_val } })
      resolved = FeatureSwitches.for(cohort: @cohort.reload)
      assert_equal expected, resolved.fetch("github_reconciliation"),
        "expected #{expected} for school=#{school_val.inspect} cohort=#{cohort_val.inspect}"
      assert_equal expected, FeatureSwitches.enabled?(:github_reconciliation, cohort: @cohort)
      assert_not FeatureSwitches.for_client(resolved).key?("github_reconciliation")
    end
  end

  test "github_reconciliation stays absent from full Off-cohort POST /api/v1/sessions payload even when school switch is On" do
    @cohort.update!(settings: { features: { student_experience_v2: false } })
    SchoolSetting.current.update!(features: { github_reconciliation: false })

    off_payload = nil
    as_user(@student) do
      post "/api/v1/sessions", headers: @headers
      assert_response :success
      off_payload = response.parsed_body
    end
    assert_not off_payload.dig("school", "features").key?("github_reconciliation")
    assert_not off_payload.dig("enrollments", 0, "cohort", "features").key?("github_reconciliation")

    SchoolSetting.current.update!(features: { github_reconciliation: true })
    on_payload = nil
    as_user(@student) do
      post "/api/v1/sessions", headers: @headers
      assert_response :success
      on_payload = response.parsed_body
    end

    assert_not on_payload.dig("school", "features").key?("github_reconciliation")
    assert_not on_payload.dig("enrollments", 0, "cohort", "features").key?("github_reconciliation")
    assert_equal off_payload, on_payload
  end

  test "unscoped for_setting with a CSG-owned row keeps main voice_dictation resolution" do
    previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    previous_voice = ENV["VOICE_DICTATION_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = School::CSG_SLUG
    ENV.delete("VOICE_DICTATION_SCHOOL_SLUGS")

    School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "Australia/Brisbane")
    setting = SchoolSetting.current
    setting.update!(school_id: School::CSG_ID, features: {})

    unscoped = FeatureSwitches.for_setting(setting)
    assert_equal false, unscoped.fetch("voice_dictation"),
      "unscoped for_setting must not derive school_id from the setting row to default voice_dictation on"

    scoped = FeatureSwitches.for_school_id(School::CSG_ID)
    assert_equal true, scoped.fetch("voice_dictation"),
      "scoped CSG resolution still defaults voice_dictation on"

    # Unscoped resolution keeps learning_skip_dates off even when cohort_emails is enabled on the same row.
    setting.update!(features: { "cohort_emails" => true, "learning_skip_dates" => true })
    unscoped_with_emails = FeatureSwitches.for_setting(setting)
    assert_equal true, unscoped_with_emails.fetch("cohort_emails")
    assert_equal false, unscoped_with_emails.fetch("learning_skip_dates")
    assert_equal false, unscoped_with_emails.fetch("voice_dictation")
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
    ENV["VOICE_DICTATION_SCHOOL_SLUGS"] = previous_voice
  end

  private

  def as_user(user, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email } }
    @headers = { "Authorization" => "Bearer test_token" }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
