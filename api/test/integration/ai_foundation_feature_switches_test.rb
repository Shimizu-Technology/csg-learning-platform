require "test_helper"

class AiFoundationFeatureSwitchesTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @other_school = School.create!(slug: "actualize-test", name: "Actualize Test", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "ai_owner", email: "ai-owner@example.test", role: :admin)
    @csg_admin = User.create!(clerk_id: "ai_csg_admin", email: "ai-csg-admin@example.test", role: :admin)
    @other_admin = User.create!(clerk_id: "ai_other_admin", email: "ai-other-admin@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "ai_instructor", email: "ai-instructor@example.test", role: :instructor)
    @student = User.create!(clerk_id: "ai_student", email: "ai-student@example.test", role: :student)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@other_school.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @other_school.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @other_school.school_memberships.create!(user: @other_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @student, role: :student, state: :active)

    @csg_curriculum = Curriculum.create!(name: "CSG AI Curriculum", school_id: @csg.id)
    @csg_cohort = Cohort.create!(
      name: "CSG AI Cohort",
      curriculum: @csg_curriculum,
      school_id: @csg.id,
      start_date: Date.current,
      status: :active
    )
    @csg_other_cohort = Cohort.create!(
      name: "CSG Other Cohort",
      curriculum: @csg_curriculum,
      school_id: @csg.id,
      start_date: Date.current,
      status: :active
    )
    CohortInstructorAssignment.create!(user: @instructor, cohort: @csg_cohort, school_id: @csg.id)
    Enrollment.create!(user: @student, cohort: @csg_cohort, school_id: @csg.id, curriculum_id: @csg_curriculum.id)

    Ai::CohortOptInGate.reset!
  end

  teardown do
    Ai::CohortOptInGate.reset!
    # Restore the gates registered at boot for later tests in this process.
    Rails.application.reloader.prepare!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "AI switches default off, require cohort opt-in, stay server-only, and do not touch voice_dictation" do
    %w[ai_grading_assistant ai_study_helper].each do |key|
      assert_equal false, FeatureSwitches::DEFAULTS.fetch(key)
      assert_includes FeatureSwitches::COHORT_OPT_IN, key
      assert_includes FeatureSwitches::SCHOOL_ONLY, key
      assert_includes FeatureSwitches::OWNER_ENABLE_ONLY, key
      assert_includes FeatureSwitches::SERVER_ONLY, key
      assert_not_includes FeatureSwitches::NON_OVERRIDABLE_AT_COHORT, key
    end

    # CSG defaults voice_dictation on, but both AI switches remain false.
    csg_features = FeatureSwitches.for_school_id(@csg.id)
    assert_equal true, csg_features.fetch("voice_dictation")
    assert_equal false, csg_features.fetch("ai_grading_assistant")
    assert_equal false, csg_features.fetch("ai_study_helper")

    # Cohort requires BOTH school switch ON and explicit cohort opt-in.
    setting = SchoolSetting.find_or_create_for_context!(SchoolContext.for_school(@owner, @csg.id))
    [
      [ nil, nil, false ],
      [ false, true, false ],
      [ true, nil, false ],
      [ true, false, false ],
      [ true, true, true ]
    ].each do |school_val, cohort_val, expected|
      setting.update!(features: school_val.nil? ? {} : { "ai_grading_assistant" => school_val, "ai_study_helper" => school_val })
      @csg_cohort.update!(settings: { "features" => cohort_val.nil? ? {} : { "ai_grading_assistant" => cohort_val, "ai_study_helper" => cohort_val } })

      school_resolved = FeatureSwitches.for_school_id(@csg.id)
      resolved = FeatureSwitches.for(cohort: @csg_cohort.reload, school: school_resolved)
      assert_equal expected, resolved.fetch("ai_grading_assistant")
      assert_equal expected, resolved.fetch("ai_study_helper")

      # SERVER_ONLY: never exposed by for_client even when enabled and scoped_session: true.
      client_default = FeatureSwitches.for_client(resolved, scoped_session: false)
      client_scoped = FeatureSwitches.for_client(resolved, scoped_session: true)
      assert_not client_default.key?("ai_grading_assistant")
      assert_not client_default.key?("ai_study_helper")
      assert_not client_scoped.key?("ai_grading_assistant")
      assert_not client_scoped.key?("ai_study_helper")
    end

    # Session payload never exposes AI switches even when both school and cohort are ON.
    as_user(@student, school: @csg) do
      post "/api/v1/sessions", headers: @headers
      assert_response :success
      assert_not response.parsed_body.dig("school", "features").key?("ai_grading_assistant")
      assert_not response.parsed_body.dig("school", "features").key?("ai_study_helper")
      cohort_features = response.parsed_body.dig("enrollments", 0, "cohort", "features")
      assert_not cohort_features.key?("ai_grading_assistant")
      assert_not cohort_features.key?("ai_study_helper")
    end

    # Inactive school fails closed even with persisted switch overrides.
    ENV["ACTIVE_SCHOOL_SLUGS"] = @other_school.slug
    assert_equal false, FeatureSwitches.for_school_id(@csg.id).fetch("ai_grading_assistant")
    assert_equal false, FeatureSwitches.for_school_id(@csg.id).fetch("ai_study_helper")
  end

  test "school admin gets 403 trying to enable AI switches even on CSG" do
    create_active_approval(school: @csg, feature_key: "grading")
    create_active_approval(school: @csg, feature_key: "study_helper")
    create_active_approval(school: @other_school, feature_key: "grading")

    [ [ @csg_admin, @csg, "ai_grading_assistant" ],
      [ @csg_admin, @csg, "ai_study_helper" ],
      [ @other_admin, @other_school, "ai_grading_assistant" ] ].each do |admin, school, key|
      assert_no_difference "FeatureSwitchChange.count" do
        as_user(admin, school: school) do
          patch "/api/v1/feature_settings", headers: @headers, params: { features: { key => true } }, as: :json
          assert_response :forbidden
          assert_equal "feature_rollout_restricted", response.parsed_body["code"]
        end
      end
    end
  end

  test "platform owner enablement requires an active approval and returns 422 without one" do
    assert_no_difference "FeatureSwitchChange.count" do
      as_user(@owner, school: @csg) do
        patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
        assert_response :unprocessable_entity
        assert_match(/active approval/i, response.parsed_body["error"])
      end
    end

    create_active_approval(school: @csg, feature_key: "grading")

    assert_difference "FeatureSwitchChange.count", 1 do
      as_user(@owner, school: @csg) do
        patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
        assert_response :success
        assert_equal true, response.parsed_body.dig("features", "ai_grading_assistant")
      end
    end

    # study_helper still lacks approval and must fail with 422.
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_study_helper: true } }, as: :json
      assert_response :unprocessable_entity
      assert_match(/active approval/i, response.parsed_body["error"])
    end
  end

  test "school admin can save unrelated settings with omitted or unchanged AI switch and can disable it" do
    create_active_approval(school: @csg, feature_key: "grading")
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
    end

    # Unrelated school save omitting ai_grading_assistant preserves it.
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers, params: { features: { recordings: false } }, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_grading_assistant")
      assert_equal false, response.parsed_body.dig("features", "recordings")
    end

    # Unrelated school save resending unchanged ai_grading_assistant: true succeeds (never 403).
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers,
        params: { features: { recordings: true, ai_grading_assistant: true } }, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_grading_assistant")
      assert_equal true, response.parsed_body.dig("features", "recordings")
    end

    # School admin can disable ai_grading_assistant (true -> false).
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_grading_assistant: false } }, as: :json
      assert_response :success
      assert_equal false, response.parsed_body.dig("features", "ai_grading_assistant")
    end

    # Once disabled, school admin cannot turn it back on (false -> true -> 403).
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers, params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :forbidden
      assert_equal "feature_rollout_restricted", response.parsed_body["code"]
    end
  end

  test "school admin cohort opt-in requires school switch ON and CohortOptInGate pass, preserves on unrelated saves, and blocks instructors" do
    create_active_approval(school: @csg, feature_key: "grading")
    create_active_approval(school: @csg, feature_key: "study_helper")

    # School switch is still OFF -> cohort opt-in returns 422.
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :unprocessable_entity
      assert_match(/school/i, response.parsed_body["error"])
    end

    # Platform owner turns both school switches ON.
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: true, ai_study_helper: true } }, as: :json
      assert_response :success
    end

    # Register a failing precondition for study_helper (simulating course-gate failure).
    Ai::CohortOptInGate.register("study_helper") do |cohort:, school_id:|
      raise ArgumentError, "Course gate failed for cohort #{cohort.id}" if cohort.id == @csg_cohort.id && school_id == @csg.id

      true
    end

    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_study_helper: true } }, as: :json
      assert_response :unprocessable_entity
      assert_match(/Course gate failed/, response.parsed_body["error"])
    end

    # School admin opts cohort into ai_grading_assistant (gate passes by default).
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_grading_assistant")
      assert_equal true, response.parsed_body.dig("overrides", "ai_grading_assistant")
    end

    # Other cohort remains off.
    assert_equal false, FeatureSwitches.enabled?(:ai_grading_assistant, cohort: @csg_other_cohort, school: FeatureSwitches.for_school_id(@csg.id))

    # Saving unrelated cohort feature settings preserves ai_grading_assistant opt-in.
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { recordings: false } }, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_grading_assistant")
      assert_equal true, @csg_cohort.reload.settings.dig("features", "ai_grading_assistant")
      assert_equal false, response.parsed_body.dig("features", "recordings")
    end

    # Instructor cannot toggle AI switches (403).
    as_user(@instructor, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: false } }, as: :json
      assert_response :forbidden
    end
    assert_equal true, @csg_cohort.reload.settings.dig("features", "ai_grading_assistant")

    # Instructor toggling voice_dictation preserves AI opt-in.
    as_user(@instructor, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { voice_dictation: false } }, as: :json
      assert_response :success
      assert_equal false, response.parsed_body.dig("features", "voice_dictation")
      assert_equal true, @csg_cohort.reload.settings.dig("features", "ai_grading_assistant")
    end

    # School admin can opt cohort out.
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: false } }, as: :json
      assert_response :success
      assert_equal false, response.parsed_body.dig("features", "ai_grading_assistant")
    end
  end

  test "cohort opt-in gate receives actor, renders structured 422 reasons/blocks, and runs only on off/nil -> true transition" do
    create_active_approval(school: @csg, feature_key: "study_helper")
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers,
        params: { features: { ai_study_helper: true } }, as: :json
      assert_response :success
    end

    # Structured rejection returns 422 with error, reasons, and blocks, and receives actor: current_user
    observed_actors = []
    gate_allow = false
    Ai::CohortOptInGate.register("study_helper") do |cohort:, school_id:, actor:|
      observed_actors << [ cohort.id, school_id, actor&.id ]
      if gate_allow
        { ok: true }
      else
        {
          ok: false,
          reasons: [ "Course readiness check has not passed" ],
          blocks: [ { code: "readiness_not_passed", cohort_id: cohort.id } ]
        }
      end
    end

    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_study_helper: true } }, as: :json
      assert_response :unprocessable_entity
      assert_equal "Course readiness check has not passed", response.parsed_body["error"]
      assert_equal [ "Course readiness check has not passed" ], response.parsed_body["reasons"]
      assert_equal [ { "code" => "readiness_not_passed", "cohort_id" => @csg_cohort.id } ], response.parsed_body["blocks"]
    end
    assert_equal [ [ @csg_cohort.id, @csg.id, @csg_admin.id ] ], observed_actors

    # Allow opt-in -> nil -> true passes and persists
    gate_allow = true
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_study_helper: true } }, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_study_helper")
      assert_equal true, response.parsed_body.dig("overrides", "ai_study_helper")
    end
    assert_equal 2, observed_actors.size

    # Now make the gate fail again: unrelated cohort save resending unchanged ai_study_helper: true MUST NOT re-trigger the gate!
    gate_allow = false
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { recordings: false, ai_study_helper: true } }, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_study_helper")
      assert_equal false, response.parsed_body.dig("features", "recordings")
    end
    assert_equal 2, observed_actors.size

    # Opt out (true -> false) then try to opt back in (false -> true) -> gate runs again and rejects!
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_study_helper: false } }, as: :json
      assert_response :success
    end

    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_study_helper: true } }, as: :json
      assert_response :unprocessable_entity
      assert_equal [ "Course readiness check has not passed" ], response.parsed_body["reasons"]
    end
    assert_equal 3, observed_actors.size
  end

  test "cohort opt-in returns 422 without mutating settings or audit history when a required gate is unregistered" do
    create_active_approval(school: @csg, feature_key: "study_helper")
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers,
        params: { features: { ai_study_helper: true } }, as: :json
      assert_response :success
    end

    Ai::CohortOptInGate.require_gate!("study_helper")
    refute Ai::CohortOptInGate.registered?("study_helper")

    assert_no_difference "FeatureSwitchChange.count" do
      as_user(@csg_admin, school: @csg) do
        patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
          params: { features: { ai_study_helper: true } }, as: :json
        assert_response :unprocessable_entity
        assert_equal "Cohort opt-in gate for study_helper is not registered.", response.parsed_body["error"]
      end
    end
    assert_nil @csg_cohort.reload.settings.to_h.dig("features", "ai_study_helper")
  end

  test "cloning a cohort opted in to ai_grading_assistant strips the AI opt-in while preserving non-AI features" do
    create_active_approval(school: @csg, feature_key: "grading")
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
    end

    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: true, recordings: false, voice_dictation: true } }, as: :json
      assert_response :success
    end

    [ false, true ].each do |with_curriculum|
      as_user(@csg_admin, school: @csg) do
        post "/api/v1/cohorts/#{@csg_cohort.id}/clone", headers: @headers, as: :json,
          params: {
            name: "AI Grading Clone #{with_curriculum}",
            client_request_id: "ai-grading-clone-#{with_curriculum}",
            start_date: (Date.current + 30).iso8601,
            clone_curriculum: with_curriculum
          }
        assert_response :created
      end

      copy = Cohort.find(response.parsed_body.fetch("clone").fetch("id"))
      assert_nil copy.settings.to_h.dig("features", "ai_grading_assistant")
      assert_equal false, copy.settings.to_h.dig("features", "recordings")
      assert_equal true, copy.settings.to_h.dig("features", "voice_dictation")
      assert_equal false, FeatureSwitches.enabled?(:ai_grading_assistant, cohort: copy, school: FeatureSwitches.for_school_id(@csg.id))
      assert_empty FeatureSwitchChange.where(cohort_id: copy.id)
    end

    assert_equal true, @csg_cohort.reload.settings.to_h.dig("features", "ai_grading_assistant")
  end

  test "changing curriculum_id on an empty cohort opted in to ai_grading_assistant is rejected except when moving to its own copy, and allowed after opting out" do
    create_active_approval(school: @csg, feature_key: "grading")
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
    end

    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_other_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: true } }, as: :json
      assert_response :success
    end

    other_curriculum = Curriculum.create!(name: "Other CSG Curriculum", school_id: @csg.id)

    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_other_cohort.id}", headers: @headers, as: :json,
        params: { curriculum_id: other_curriculum.id }
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"],
        "Curriculum can't change while the cohort is opted in to the AI grading assistant. Opt the cohort out first."
    end
    assert_equal @csg_curriculum.id, @csg_other_cohort.reload.curriculum_id

    # Moving to its own copy keeps the AI grading assistant opt-in.
    context = SchoolContext.for_school(@csg_admin, @csg.id)
    result = CurriculumCopyForCohort.new(
      cohort: @csg_other_cohort.reload,
      user: @csg_admin,
      source_curriculum_id: @csg_curriculum.id,
      context: context
    ).copy!
    assert_equal result.copy.copy_curriculum_id, @csg_other_cohort.reload.curriculum_id
    assert_equal true, @csg_other_cohort.settings.to_h.dig("features", "ai_grading_assistant")

    # Still blocked from moving to a different curriculum while opted in.
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_other_cohort.id}", headers: @headers, as: :json,
        params: { curriculum_id: other_curriculum.id }
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"],
        "Curriculum can't change while the cohort is opted in to the AI grading assistant. Opt the cohort out first."
    end

    # Opting out first allows changing curriculum_id.
    as_user(@csg_admin, school: @csg) do
      patch "/api/v1/cohorts/#{@csg_other_cohort.id}/feature_settings", headers: @headers,
        params: { features: { ai_grading_assistant: false } }, as: :json
      assert_response :success

      patch "/api/v1/cohorts/#{@csg_other_cohort.id}", headers: @headers, as: :json,
        params: { curriculum_id: other_curriculum.id }
      assert_response :success
    end
    assert_equal other_curriculum.id, @csg_other_cohort.reload.curriculum_id
  end

  private

  def create_active_approval(school:, feature_key:)
    AiFeatureApproval.create!(
      school: school,
      feature_key: feature_key,
      status: "active",
      approval_reference: "APR-#{school.slug}-#{feature_key}",
      permitted_use: "Instructor-reviewed assistance",
      policy_version: "2026-12-06",
      effective_on: Date.current,
      disclosure_summary: "Approved disclosure summary",
      approved_by_user: @owner
    )
  end

  def as_user(user, school:, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
