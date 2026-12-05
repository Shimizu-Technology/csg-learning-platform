require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class LearningSkipDatesTest < ActionDispatch::IntegrationTest
  include QueryCounter

  setup do
    @original_clerk_verify = ClerkAuth.method(:verify)
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,alpha,beta"

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "Australia/Brisbane")
    @alpha = School.create!(slug: "alpha", name: "Alpha Academy", time_zone: "America/Chicago")
    @beta = School.create!(slug: "beta", name: "Beta Institute", time_zone: "Australia/Brisbane")

    @admin = User.create!(clerk_id: "b1_admin", email: "b1-admin@example.com", role: :admin)
    @instructor = User.create!(clerk_id: "b1_instructor", email: "b1-instructor@example.com", role: :instructor)
    @student = User.create!(clerk_id: "b1_student", email: "b1-student@example.com", role: :student)
    @observer = User.create!(clerk_id: "b1_observer", email: "b1-observer@example.com", role: :student)
    @beta_admin = User.create!(clerk_id: "b1_beta_admin", email: "b1-beta-admin@example.com", role: :admin)

    SchoolMembership.create!(school: @csg, user: @admin, role: "admin", state: "active")
    SchoolMembership.create!(school: @alpha, user: @admin, role: "admin", state: "active")
    SchoolMembership.create!(school: @alpha, user: @instructor, role: "instructor", state: "active")
    SchoolMembership.create!(school: @alpha, user: @student, role: "student", state: "active")
    SchoolMembership.create!(school: @alpha, user: @observer, role: "observer", state: "active")
    SchoolMembership.create!(school: @beta, user: @beta_admin, role: "admin", state: "active")
    SchoolMembership.create!(school: @beta, user: @admin, role: "student", state: "active")

    # Enable learning_skip_dates on Alpha only; CSG and Beta remain default-off.
    SchoolSetting.create!(school_id: @alpha.id, features: { "learning_skip_dates" => true })

    @curriculum = Curriculum.create!(name: "Alpha Core", school_id: @alpha.id)
    @mod = CurriculumModule.create!(
      curriculum: @curriculum, school_id: @alpha.id, name: "Foundations",
      position: 0, day_offset: 0, schedule_days: "weekdays"
    )
    @lesson1 = Lesson.create!(curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id, title: "Intro", position: 0, release_day: 0, published: true)
    @lesson2 = Lesson.create!(curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id, title: "Setup", position: 1, release_day: 1, published: true)
    @lesson3 = Lesson.create!(curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id, title: "Practice", position: 2, release_day: 2, published: true)

    @cohort = Cohort.create!(
      curriculum: @curriculum, school_id: @alpha.id, name: "Alpha Spring 2027",
      start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30),
      status: :upcoming, course_delivery: "program"
    )
    CohortModuleSchedule.create!(cohort: @cohort, curriculum_module: @mod, start_date: Date.new(2027, 3, 15), school_id: @alpha.id, curriculum_id: @curriculum.id)
    # Tuesday 2027-03-16 17:00 America/Chicago (CDT = UTC-5) -> 22:00Z
    @window = CohortModuleSubmissionWindow.create!(
      cohort: @cohort, curriculum_module: @mod, week_number: 1,
      submissions_close_at: Time.utc(2027, 3, 16, 22, 0, 0),
      created_by: @admin, updated_by: @admin, school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    @enrollment = Enrollment.create!(user: @student, cohort: @cohort, school_id: @alpha.id, curriculum_id: @curriculum.id)

    @self_paced = Cohort.create!(
      curriculum: @curriculum, school_id: @alpha.id, name: "Alpha Self-Paced",
      start_date: Date.new(2027, 3, 15), status: :upcoming, course_delivery: "self_paced"
    )

    @beta_curriculum = Curriculum.create!(name: "Beta Core", school_id: @beta.id)
    @beta_mod = CurriculumModule.create!(curriculum: @beta_curriculum, school_id: @beta.id, name: "Beta Mod", position: 0, day_offset: 0, schedule_days: "weekdays")
    Lesson.create!(curriculum_module: @beta_mod, school_id: @beta.id, curriculum_id: @beta_curriculum.id, title: "Beta Lesson", position: 0, release_day: 0, published: true)
    @beta_cohort = Cohort.create!(
      curriculum: @beta_curriculum, school_id: @beta.id, name: "Beta Cohort",
      start_date: Date.new(2027, 3, 15), status: :upcoming, course_delivery: "program"
    )
  end

  teardown do
    ClerkAuth.define_singleton_method(:verify, @original_clerk_verify) if @original_clerk_verify
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
  end

  test "feature switch is default-off, school-only, implicit-off for clients, rejects cohort overrides and legacy mode" do
    assert_equal false, FeatureSwitches::DEFAULTS.fetch("learning_skip_dates")
    assert_includes FeatureSwitches::SCHOOL_ONLY, "learning_skip_dates"
    assert_includes FeatureSwitches::IMPLICIT_OFF_FOR_CLIENT, "learning_skip_dates"

    # Off on CSG: implicit-off in client payloads and blocked from preview/apply
    csg_features = FeatureSwitches.for_school_id(@csg.id)
    assert_equal false, csg_features.fetch("learning_skip_dates")
    assert_not FeatureSwitches.for_client(csg_features).key?("learning_skip_dates")

    # On on Alpha: present in client payloads
    alpha_features = FeatureSwitches.for_school_id(@alpha.id)
    assert_equal true, alpha_features.fetch("learning_skip_dates")
    assert_equal true, FeatureSwitches.for_client(alpha_features).fetch("learning_skip_dates")

    # Reject cohort overrides even when the request attempts to enable the feature.
    [ false, true ].each do |enabled|
      patch "/api/v1/cohorts/#{@cohort.id}/feature_settings",
        headers: auth(@admin, "alpha"),
        params: { features: { learning_skip_dates: enabled } },
        as: :json
      assert_response :unprocessable_entity
    end

    # Disabled CSG cannot preview or publish skip dates
    post "/api/v1/learning_skip_dates/preview",
      headers: auth(@admin, "csg"),
      params: { add: [ { skip_on: "2027-03-15", label: "Holiday" } ] },
      as: :json
    assert_response :forbidden
    assert_equal "feature_disabled", response.parsed_body["code"]

    patch "/api/v1/learning_skip_dates",
      headers: auth(@admin, "csg"),
      params: { add: [ { skip_on: "2027-03-15" } ], fingerprint: "abc" },
      as: :json
    assert_response :forbidden
    assert_equal "feature_disabled", response.parsed_body["code"]

    # Legacy unscoped mode refuses enabling and refuses endpoints
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    patch "/api/v1/feature_settings",
      headers: auth(@admin, nil),
      params: { features: { learning_skip_dates: true } },
      as: :json
    assert_response :unprocessable_entity

    patch "/api/v1/feature_settings", headers: auth(@admin, nil),
      params: { features: { learning_skip_dates: "true" } }, as: :json
    assert_response :unprocessable_entity
    assert_match "known switches", response.parsed_body.fetch("error")

    get "/api/v1/learning_skip_dates", headers: auth(@admin, nil)
    assert_response :forbidden
    assert_equal "feature_disabled", response.parsed_body["code"]
  end

  test "school admins cannot enable learning skip dates or save other changes in the same request" do
    settings = SchoolSetting.find_by!(school_id: @alpha.id)
    settings.update!(features: { "learning_skip_dates" => false, "announcements" => true })

    [ { learning_skip_dates: true }, { learning_skip_dates: true, announcements: false } ].each do |features|
      assert_no_changes -> { settings.reload.attributes } do
        assert_no_difference "FeatureSwitchChange.count" do
          patch "/api/v1/feature_settings", headers: auth(@admin, "alpha"), params: { features: features }, as: :json
          assert_response :forbidden
          assert_equal "feature_rollout_restricted", response.parsed_body["code"]
          assert_equal "Not available for schools yet.", response.parsed_body["error"]
        end
      end
    end
  end

  test "school admins can disable learning skip dates alongside other features" do
    patch "/api/v1/feature_settings", headers: auth(@admin, "alpha"),
      params: { features: { learning_skip_dates: false, announcements: false } }, as: :json

    assert_response :ok
    assert_equal [ false, false ], FeatureSwitches.for_school_id(@alpha.id).values_at("learning_skip_dates", "announcements")
  end

  test "the platform owner can enable learning skip dates" do
    previous_owner = ENV["PLATFORM_OWNER_USER_ID"]
    ENV["PLATFORM_OWNER_USER_ID"] = @beta_admin.id.to_s

    patch "/api/v1/feature_settings", headers: auth(@beta_admin, "beta"),
      params: { features: { learning_skip_dates: true } }, as: :json

    assert_response :ok
    assert_equal true, FeatureSwitches.for_school_id(@beta.id).fetch("learning_skip_dates")
  ensure
    ENV["PLATFORM_OWNER_USER_ID"] = previous_owner
  end

  test "unrelated feature settings save preserves learning_skip_dates enabled state" do
    patch "/api/v1/feature_settings",
      headers: auth(@admin, "alpha"),
      params: { features: { announcements: false } },
      as: :json
    assert_response :ok
    assert_equal true, response.parsed_body.dig("features", "learning_skip_dates")
    assert_equal true, FeatureSwitches.for_school_id(@alpha.id).fetch("learning_skip_dates")
    assert_equal false, FeatureSwitches.for_school_id(@alpha.id).fetch("announcements")
  end

  test "enforces admin role and school boundaries" do
    [ @student, @instructor, @observer ].each do |non_admin|
      get "/api/v1/learning_skip_dates", headers: auth(non_admin, "alpha")
      assert_response :forbidden

      post "/api/v1/learning_skip_dates/preview",
        headers: auth(non_admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15" } ] },
        as: :json
      assert_response :forbidden
    end

    # Foreign cohort_id returns 404
    get "/api/v1/learning_skip_dates",
      headers: auth(@admin, "alpha"),
      params: { cohort_id: @beta_cohort.id }
    assert_response :not_found

    post "/api/v1/learning_skip_dates/preview",
      headers: auth(@admin, "alpha"),
      params: { cohort_id: @beta_cohort.id, add: [ { skip_on: "2027-03-15" } ] },
      as: :json
    assert_response :not_found
  end

  test "B1.1 journey: duplicate scope counts once, single removal keeps union, final removal warns and reverts movable dates, switch-off preserves published facts" do
    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      # Step 1: Add the same date at school scope AND cohort scope in one batch
      add_payload = [
        { skip_on: "2027-03-15", label: "School Holiday", cohort_id: nil },
        { skip_on: "2027-03-15", label: "Cohort Skip", cohort_id: @cohort.id }
      ]
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: add_payload },
        as: :json
      assert_response :ok
      preview = response.parsed_body
      assert preview["can_apply"]
      cohort_proj = preview["cohorts"].find { |c| c["cohort_id"] == @cohort.id }
      mod_proj = cohort_proj["modules"].sole
      assert_equal "2027-03-15", mod_proj["nominal_start_date"]
      assert_equal "2027-03-16", mod_proj["effective_first_slot_date"], "duplicate date counts once"
      assert_equal "2027-03-17T22:00:00Z", mod_proj["submission_windows"].sole["effective_close_at"]

      # Self-paced cohort is preserved ineligible
      sp_proj = preview["cohorts"].find { |c| c["cohort_id"] == @self_paced.id }
      assert_equal false, sp_proj["eligible"]
      assert_equal "self_paced", sp_proj["ineligible_reason"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: add_payload, fingerprint: preview["fingerprint"], cutoff_date: preview["cutoff_date"] },
        as: :json
      assert_response :ok
      applied = response.parsed_body
      assert_equal 2, applied["skip_dates"].size
      school_skip = applied["skip_dates"].find { |s| s["scope"] == "school" }
      cohort_skip = applied["skip_dates"].find { |s| s["scope"] == "cohort" }

      # Both school and cohort rows on 2027-03-15 are recorded in causes with their exact effect_at.
      dual_facts = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
      expected_slot_causes = [
        { "skip_date_id" => school_skip["id"], "date" => "2027-03-15", "effect_at" => "2027-03-15T05:00:00Z" },
        { "skip_date_id" => cohort_skip["id"], "date" => "2027-03-15", "effect_at" => "2027-03-15T05:00:00Z" }
      ].sort_by { |c| c["skip_date_id"] }
      expected_close_causes = [
        { "skip_date_id" => school_skip["id"], "date" => "2027-03-15", "effect_at" => "2027-03-16T22:00:00Z" },
        { "skip_date_id" => cohort_skip["id"], "date" => "2027-03-15", "effect_at" => "2027-03-16T22:00:00Z" }
      ].sort_by { |c| c["skip_date_id"] }
      assert_equal expected_slot_causes, dual_facts.fetch("module:#{@mod.id}:slot:0").causes
      assert_equal expected_close_causes, dual_facts.fetch("module:#{@mod.id}:week:1:close").causes

      # Second school sees zero skip dates and zero adjustments
      get "/api/v1/learning_skip_dates", headers: auth(@beta_admin, "beta")
      assert_response :ok
      assert_empty response.parsed_body["skip_dates"]
      assert_empty CohortLearningDateLookup.for_cohort(@beta_cohort.id, school_id: @beta.id)

      # Step 2: Remove cohort-scoped duplicate alone -> union unchanged
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ cohort_skip["id"] ] },
        as: :json
      assert_response :ok
      dup_remove_preview = response.parsed_body
      assert_equal 0, dup_remove_preview.dig("summary", "changed_slots_count")
      assert_empty dup_remove_preview["shortening_warnings"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ cohort_skip["id"] ], fingerprint: dup_remove_preview["fingerprint"] },
        as: :json
      assert_response :ok
      assert_equal 1, response.parsed_body["skip_dates"].size
      remaining_facts = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
      assert_equal [
        { "skip_date_id" => school_skip["id"], "date" => "2027-03-15", "effect_at" => "2027-03-15T05:00:00Z" }
      ], remaining_facts.fetch("module:#{@mod.id}:slot:0").causes
      assert_equal [
        { "skip_date_id" => school_skip["id"], "date" => "2027-03-15", "effect_at" => "2027-03-16T22:00:00Z" }
      ], remaining_facts.fetch("module:#{@mod.id}:week:1:close").causes

      # Step 3: Remove remaining school-scoped occurrence -> warns shortening
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ school_skip["id"] ] },
        as: :json
      assert_response :ok
      revert_preview = response.parsed_body
      assert revert_preview["requires_shortening_confirmation"]
      assert_equal 1, revert_preview["shortening_warnings"].size

      # Applying without confirmation is refused with 422
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ school_skip["id"] ], fingerprint: revert_preview["fingerprint"] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "shortening_confirmation_required", response.parsed_body["code"]

      # Confirming applies reversal and publishes nominal values
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ school_skip["id"] ], fingerprint: revert_preview["fingerprint"], confirm_shortening: true },
        as: :json
      assert_response :ok
      assert_empty response.parsed_body["skip_dates"]
      facts = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
      assert_equal "2027-03-15", facts.fetch("module:#{@mod.id}:slot:0").effective_value
      assert_equal [], facts.fetch("module:#{@mod.id}:slot:0").causes
      assert_equal "2027-03-16T22:00:00Z", facts.fetch("module:#{@mod.id}:week:1:close").effective_value
      assert_equal [], facts.fetch("module:#{@mod.id}:week:1:close").causes

      # Step 4: Publish a new shift, then disable switch -> published facts stay readable, new edits refused
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Spring Break" } ] },
        as: :json
      assert_response :ok
      reapply_preview = response.parsed_body
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Spring Break" } ], fingerprint: reapply_preview["fingerprint"] },
        as: :json
      assert_response :ok

      SchoolSetting.find_by!(school_id: @alpha.id).update!(features: { "learning_skip_dates" => false })
      get "/api/v1/learning_skip_dates", headers: auth(@admin, "alpha")
      assert_response :ok
      assert_equal false, response.parsed_body["feature_enabled"]
      retained_mod = response.parsed_body["cohorts"].find { |c| c["cohort_id"] == @cohort.id }["modules"].sole
      assert_equal "2027-03-16", retained_mod["effective_first_slot_date"]

      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-17" } ] },
        as: :json
      assert_response :forbidden
    end
  end

  test "stale preview refuses apply with 409 and publishes zero partial changes" do
    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Holiday" } ] },
        as: :json
      assert_response :ok
      stale_fingerprint = response.parsed_body["fingerprint"]

      # Underlying schedule changes after preview
      @cohort.update!(end_date: Date.new(2027, 5, 15))

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Holiday" } ], fingerprint: stale_fingerprint },
        as: :json
      assert_response :conflict
      assert_equal "stale_preview", response.parsed_body["code"]
      assert response.parsed_body["preview"]["fingerprint"].present?
      assert_not_equal stale_fingerprint, response.parsed_body["preview"]["fingerprint"]
      assert_equal 0, LearningSkipDate.count
      assert_equal 0, CohortLearningDateAdjustment.count
    end
  end

  test "B1.3 conflicts, open lesson preservation, past-date refusal, and Chicago/Guam date-line window" do
    # Fixed learner override on 2027-03-16 + cohort end on 2027-03-17 so shifting lesson 3 crosses cohort end
    @cohort.update!(end_date: Date.new(2027, 3, 17))
    override = LessonAssignment.create!(
      enrollment: @enrollment, lesson: @lesson2,
      unlock_date_override: Date.new(2027, 3, 16), unlocked: false,
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )

    # Real Chicago/Guam date-line window: 2027-03-15 16:00 UTC is 11:00 CDT in Chicago (Mar 15)
    # and 02:00 ChST in Guam (already Mar 16!).
    # Lesson 1 (Mar 15) is already open in Chicago; Lesson 2 (Mar 16) is STILL tomorrow in Chicago and movable!
    skip_id = nil
    travel_to Time.utc(2027, 3, 15, 16, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "Chicago Closure" } ] },
        as: :json
      assert_response :ok
      preview = response.parsed_body
      assert_equal "2027-03-15", preview["cutoff_date"]
      mod_proj = preview["cohorts"].find { |c| c["cohort_id"] == @cohort.id }["modules"].sole

      slot0, slot1, slot2 = mod_proj["slots"]
      assert slot0["frozen"], "Mar 15 lesson is already open and frozen"
      assert_equal "2027-03-15", slot0["effective_date"]
      assert_not slot1["frozen"], "Mar 16 lesson is still movable in Chicago despite Guam being on Mar 16"
      assert_equal "2027-03-17", slot1["effective_date"]
      assert_equal "2027-03-18", slot2["effective_date"]

      conflict_codes = preview["conflicts"].map { |c| c["code"] }
      assert_includes conflict_codes, "fixed_override_conflict"
      assert_includes conflict_codes, "beyond_cohort_end"
      assert preview["requires_conflict_confirmation"]

      # Apply without conflict confirmation refused
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "Chicago Closure" } ], fingerprint: preview["fingerprint"] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "conflict_confirmation_required", response.parsed_body["code"]

      # Apply with confirmation publishes shift without altering fixed override or cohort.end_date
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "Chicago Closure" } ], fingerprint: preview["fingerprint"], confirm_conflicts: true },
        as: :json
      assert_response :ok
      assert_equal Date.new(2027, 3, 16), override.reload.unlock_date_override
      assert_equal Date.new(2027, 3, 17), @cohort.reload.end_date

      skip_id = response.parsed_body["skip_dates"].sole["id"]
    end

    # Travel past 2027-03-16 -> removing past affected skip date is refused
    travel_to Time.utc(2027, 3, 18, 16, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ skip_id ] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
    end
  end

  test "crossing school-local midnight or disabling switch between preview and apply refuses without partial writes" do
    fingerprint = nil
    cutoff_date = nil
    travel_to Time.utc(2027, 3, 15, 4, 30, 0) do # 2027-03-14 23:30 CDT in Chicago
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Holiday" } ] },
        as: :json
      assert_response :ok
      fingerprint = response.parsed_body["fingerprint"]
      cutoff_date = response.parsed_body["cutoff_date"]
      assert_equal "2027-03-14", cutoff_date
    end

    # Cross Chicago midnight (2027-03-15 05:30 UTC = 2027-03-15 00:30 CDT) -> Lesson 1 is now open!
    travel_to Time.utc(2027, 3, 15, 5, 30, 0) do
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Holiday" } ], fingerprint: fingerprint, cutoff_date: cutoff_date },
        as: :json
      assert_response :conflict
      assert_equal "stale_preview", response.parsed_body["code"]
      assert_equal 0, LearningSkipDate.count
      assert_equal 0, CohortLearningDateAdjustment.count
    end

    # Preview again, then disable feature switch before apply -> 403 and zero writes
    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15" } ] },
        as: :json
      assert_response :ok
      fresh_fp = response.parsed_body["fingerprint"]

      SchoolSetting.find_by!(school_id: @alpha.id).update!(features: { "learning_skip_dates" => false })
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15" } ], fingerprint: fresh_fp },
        as: :json
      assert_response :forbidden
      assert_equal "feature_disabled", response.parsed_body["code"]
      assert_equal 0, LearningSkipDate.count
      assert_equal 0, CohortLearningDateAdjustment.count
    end
  end

  test "re-enabling requires a new review and fresh shortening confirmation" do
    previous_owner = ENV["PLATFORM_OWNER_USER_ID"]
    ENV["PLATFORM_OWNER_USER_ID"] = @admin.id.to_s
    travel_to Time.utc(2027, 3, 1, 12) do
      publish_batch(add: [ { skip_on: "2027-03-15" } ])
      headers = auth(@admin, "alpha")
      changes = { remove_ids: [ LearningSkipDate.find_by!(school_id: @alpha.id).id ] }
      post "/api/v1/learning_skip_dates/preview", headers:, params: changes, as: :json
      assert_response :ok
      original = response.parsed_body.fetch("fingerprint")

      [ false, true ].each do |enabled|
        patch "/api/v1/feature_settings", headers:,
          params: { features: { learning_skip_dates: enabled } }, as: :json
        assert_response :ok
      end

      patch "/api/v1/learning_skip_dates", headers:,
        params: changes.merge(fingerprint: original, confirm_shortening: true), as: :json
      assert_response :conflict
      assert_equal "stale_preview", response.parsed_body["code"]
      assert LearningSkipDate.exists?(changes[:remove_ids].sole)
      assert_equal Time.utc(2027, 3, 17, 22),
        SubmissionWindowStatus.for_week(cohort: @cohort, curriculum_module: @mod, week_number: 1)[:submissions_close_at]

      post "/api/v1/learning_skip_dates/preview", headers:, params: changes, as: :json
      assert_response :ok
      reviewed = response.parsed_body
      assert reviewed["requires_shortening_confirmation"]
      assert_not_equal original, reviewed["fingerprint"]

      patch "/api/v1/feature_settings", headers:,
        params: { features: { announcements: false } }, as: :json
      assert_response :ok
      patch "/api/v1/learning_skip_dates", headers:,
        params: changes.merge(fingerprint: reviewed["fingerprint"], confirm_shortening: "yes"), as: :json
      assert_response :unprocessable_entity
      assert_equal "shortening_confirmation_required", response.parsed_body["code"]

      patch "/api/v1/learning_skip_dates", headers:,
        params: changes.merge(fingerprint: reviewed["fingerprint"], confirm_shortening: true), as: :json
      assert_response :ok
    end
  ensure
    ENV["PLATFORM_OWNER_USER_ID"] = previous_owner
  end

  test "impossible_order conflict blocks apply and leaves schedule intact" do
    CohortLearningDateAdjustment.create!(
      school_id: @alpha.id,
      cohort_id: @cohort.id,
      schedule_item_key: CohortLearningDateAdjustment.module_slot_key(@mod.id, 1),
      nominal_value: "2027-03-16",
      effective_value: "2027-03-16",
      frozen_at: Time.utc(2027, 3, 16, 5, 0, 0)
    )

    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15" } ] },
        as: :json
      assert_response :ok
      preview = response.parsed_body
      assert_equal false, preview["can_apply"]
      assert_equal 1, preview.dig("summary", "blocking_conflicts_count")
      assert_includes preview["conflicts"].map { |c| c["code"] }, "impossible_order"

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15" } ], fingerprint: preview["fingerprint"], confirm_conflicts: true },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "impossible_order", response.parsed_body["code"]
      assert_equal 0, LearningSkipDate.count
    end
  end

  test "school-wide preview uses bounded constant queries as cohort count grows" do
    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      # Warm schema caches
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15" } ] },
        as: :json
      assert_response :ok

      baseline_queries = count_queries do
        post "/api/v1/learning_skip_dates/preview",
          headers: auth(@admin, "alpha"),
          params: { add: [ { skip_on: "2027-03-15" } ] },
          as: :json
      end
      assert_response :ok

      4.times do |i|
        c = Cohort.create!(
          curriculum: @curriculum, school_id: @alpha.id, name: "Extra Cohort #{i}",
          start_date: Date.new(2027, 3, 15), status: :upcoming, course_delivery: "program"
        )
        CohortModuleSchedule.create!(cohort: c, curriculum_module: @mod, start_date: Date.new(2027, 3, 15), school_id: @alpha.id, curriculum_id: @curriculum.id)
      end

      expanded_queries = count_queries do
        post "/api/v1/learning_skip_dates/preview",
          headers: auth(@admin, "alpha"),
          params: { add: [ { skip_on: "2027-03-15" } ] },
          as: :json
      end
      assert_response :ok
      assert_equal baseline_queries, expanded_queries, "preview query count must stay constant as cohorts grow"
    end
  end

  test "preview handles mixed module overrides (on skip date and differing from shifted first slot) without crashing" do
    student2 = User.create!(clerk_id: "b1_student2", email: "b1-student2@example.com", role: :student)
    SchoolMembership.create!(school: @alpha, user: student2, role: "student", state: "active")
    enrollment2 = Enrollment.create!(user: student2, cohort: @cohort, school_id: @alpha.id, curriculum_id: @curriculum.id)

    # Override 1 falls directly on the skip date -> conflict has nil schedule_item_key
    ModuleAssignment.create!(
      enrollment: @enrollment, curriculum_module: @mod,
      unlock_date_override: Date.new(2027, 3, 15), unlocked: false,
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    # Override 2 differs from shifted first slot -> conflict has string schedule_item_key
    ModuleAssignment.create!(
      enrollment: enrollment2, curriculum_module: @mod,
      unlock_date_override: Date.new(2027, 3, 20), unlocked: false,
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )

    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Mixed Override Holiday" } ] },
        as: :json
      assert_response :ok
      body = response.parsed_body
      assert body["fingerprint"].present?
      override_conflicts = body["conflicts"].select { |c| c["code"] == "fixed_override_conflict" }
      assert_equal 2, override_conflicts.size
      assert_includes override_conflicts.map { |c| c["schedule_item_key"] }, nil
      assert_includes override_conflicts.map { |c| c["schedule_item_key"] }, "module:#{@mod.id}:slot:0"
    end
  end

  test "CohortLearningDateLookup.effective_module_slot_bounds merges unchanged Monday slot with shifted Tuesday slot" do
    @lesson3.destroy! # Keep only Mon (release_day 0) and Tue (release_day 1)

    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "Tuesday Holiday" } ] },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "Tuesday Holiday" } ], fingerprint: preview["fingerprint"] },
        as: :json
      assert_response :ok

      facts = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
      assert_not facts.key?("module:#{@mod.id}:slot:0"), "unchanged future Monday slot is not stored"
      assert_equal "2027-03-17", facts.fetch("module:#{@mod.id}:slot:1").effective_value

      bounds = CohortLearningDateLookup.effective_module_slot_bounds(
        cohort: @cohort,
        curriculum_module: @mod,
        adjustments: facts
      )
      assert_equal Date.new(2027, 3, 15), bounds[:effective_first_slot_date]
      assert_equal Date.new(2027, 3, 17), bounds[:effective_last_slot_date]

      by_id_bounds = CohortLearningDateLookup.effective_module_slot_bounds(
        module_id: @mod.id,
        cohort: @cohort,
        adjustments: facts
      )
      assert_equal bounds, by_id_bounds

      assert_raises(ArgumentError) do
        CohortLearningDateLookup.effective_module_slot_bounds(module_id: @mod.id, adjustments: facts)
      end

      assert_raises(ArgumentError) do
        CohortLearningDateLookup.effective_module_slot_bounds(module_id: -1, cohort: @cohort, adjustments: facts)
      end
    end
  end

  test "archiving all cohorts with published adjustments does not bypass past-holiday removal protection" do
    cohort2 = Cohort.create!(
      curriculum: @curriculum, school_id: @alpha.id, name: "Alpha Spring 2027 B",
      start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30),
      status: :upcoming, course_delivery: "program"
    )
    CohortModuleSchedule.create!(cohort: cohort2, curriculum_module: @mod, start_date: Date.new(2027, 3, 15), school_id: @alpha.id, curriculum_id: @curriculum.id)

    skip_id = nil
    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "Spring Holiday" } ] },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "Spring Holiday" } ], fingerprint: preview["fingerprint"] },
        as: :json
      assert_response :ok
      skip_id = response.parsed_body["skip_dates"].sole["id"]
    end

    @cohort.update!(status: :archived)
    cohort2.update!(status: :archived)
    @self_paced.update!(status: :archived)

    travel_to Time.utc(2027, 3, 18, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ skip_id ] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ skip_id ], fingerprint: "unused" },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
      assert LearningSkipDate.exists?(skip_id)
    end
  end

  test "archived cohort from an earlier term with frozen facts does not block removing an unrelated past holiday" do
    march_skip_id = nil
    july_skip_id = nil

    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-16", label: "Spring Holiday" },
            { skip_on: "2027-07-04", label: "July Holiday" }
          ]
        },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-16", label: "Spring Holiday" },
            { skip_on: "2027-07-04", label: "July Holiday" }
          ],
          fingerprint: preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      by_date = response.parsed_body["skip_dates"].index_by { |row| row["skip_on"] }
      march_skip_id = by_date.fetch("2027-03-16").fetch("id")
      july_skip_id = by_date.fetch("2027-07-04").fetch("id")
    end

    # Materialize frozen_at on @cohort's March adjustments in April before archiving @cohort.
    travel_to Time.utc(2027, 4, 15, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-09-06", label: "Autumn Holiday" } ] },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-09-06", label: "Autumn Holiday" } ], fingerprint: preview["fingerprint"] },
        as: :json
      assert_response :ok
    end

    assert CohortLearningDateAdjustment.where(cohort_id: @cohort.id).where.not(frozen_at: nil).exists?
    @cohort.update!(status: :archived)
    @self_paced.update!(status: :archived)

    # In August, removing the unused July holiday succeeds, while removing the March holiday that shifted @cohort is still refused.
    travel_to Time.utc(2027, 8, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ july_skip_id ] },
        as: :json
      assert_response :ok
      remove_preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ july_skip_id ], fingerprint: remove_preview["fingerprint"] },
        as: :json
      assert_response :ok
      assert_not LearningSkipDate.exists?(july_skip_id)
      assert LearningSkipDate.exists?(march_skip_id)

      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ march_skip_id ] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
    end
  end

  test "removing a past non-teaching-day holiday inside a shifted interval succeeds while removing the holiday that caused the shift is refused" do
    # Weekday-only module with no submission windows and a single Friday lesson (2027-03-12).
    @window.destroy!
    CohortModuleSchedule.where(cohort_id: @cohort.id).delete_all
    Lesson.where(module_id: @mod.id).delete_all
    @cohort.update!(start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30))
    CohortModuleSchedule.create!(
      cohort: @cohort, curriculum_module: @mod, start_date: Date.new(2027, 3, 8),
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    friday_lesson = Lesson.create!(
      curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id,
      title: "Friday Lab", position: 0, release_day: 4, published: true
    )

    friday_skip_id = nil
    saturday_skip_id = nil
    # Thursday 2027-03-11 in America/Chicago: publish school holidays on Friday (Mar 12) and Saturday (Mar 13).
    travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-13", label: "Saturday Holiday" }
          ]
        },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      cohort_proj = preview["cohorts"].find { |c| c["cohort_id"] == @cohort.id }
      slot = cohort_proj["modules"].sole["slots"].sole
      assert_equal "2027-03-12", slot["nominal_date"]
      assert_equal "2027-03-15", slot["effective_date"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-13", label: "Saturday Holiday" }
          ],
          fingerprint: preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      by_date = response.parsed_body["skip_dates"].index_by { |row| row["skip_on"] }
      friday_skip_id = by_date.fetch("2027-03-12").fetch("id")
      saturday_skip_id = by_date.fetch("2027-03-13").fetch("id")
    end

    # On Sunday 2027-03-14 (America/Chicago), Saturday was never an eligible teaching day so removing it succeeds,
    # while removing Friday (which actually shifted the Friday lesson to Monday) is still refused.
    travel_to Time.utc(2027, 3, 14, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ saturday_skip_id ] },
        as: :json
      assert_response :ok
      remove_sat_preview = response.parsed_body
      sat_slot = remove_sat_preview["cohorts"].find { |c| c["cohort_id"] == @cohort.id }["modules"].sole["slots"].sole
      assert_equal "2027-03-15", sat_slot["effective_date"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ saturday_skip_id ], fingerprint: remove_sat_preview["fingerprint"] },
        as: :json
      assert_response :ok
      assert_not LearningSkipDate.exists?(saturday_skip_id)
      assert LearningSkipDate.exists?(friday_skip_id)

      facts = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
      assert_equal Date.new(2027, 3, 15), facts.fetch(CohortLearningDateAdjustment.lesson_key(friday_lesson.id)).effective_date

      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ friday_skip_id ] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ friday_skip_id ], fingerprint: "unused" },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
      assert LearningSkipDate.exists?(friday_skip_id)
    end
  end

  test "removing a past weekend holiday that directly shifted a submission window is still refused" do
    # Weekday module with Monday lesson (unshifted) and a Saturday submission close shifted to Sunday by Saturday holiday.
    @window.destroy!
    CohortModuleSchedule.where(cohort_id: @cohort.id).delete_all
    Lesson.where(module_id: @mod.id).delete_all
    @cohort.update!(start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30))
    CohortModuleSchedule.create!(
      cohort: @cohort, curriculum_module: @mod, start_date: Date.new(2027, 3, 8),
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    Lesson.create!(
      curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id,
      title: "Monday Intro", position: 0, release_day: 0, published: true
    )
    # Saturday 2027-03-13 17:00 America/Chicago (CST = UTC-6) -> 23:00Z
    CohortModuleSubmissionWindow.create!(
      cohort: @cohort, curriculum_module: @mod, week_number: 1,
      submissions_close_at: Time.utc(2027, 3, 13, 23, 0, 0),
      created_by: @admin, updated_by: @admin, school_id: @alpha.id, curriculum_id: @curriculum.id
    )

    saturday_skip_id = nil
    travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-13", label: "Saturday Maintenance" } ] },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-13", label: "Saturday Maintenance" } ], fingerprint: preview["fingerprint"] },
        as: :json
      assert_response :ok
      saturday_skip_id = response.parsed_body["skip_dates"].sole.fetch("id")
    end

    travel_to Time.utc(2027, 3, 14, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ saturday_skip_id ] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
      assert LearningSkipDate.exists?(saturday_skip_id)
    end
  end

  test "changing module pattern from weekdays_sat to weekdays does not allow deleting a past Saturday holiday that caused the published shift" do
    @window.destroy!
    CohortModuleSchedule.where(cohort_id: @cohort.id).delete_all
    Lesson.where(module_id: @mod.id).delete_all
    @mod.update!(schedule_days: "weekdays_sat")
    @cohort.update!(start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30))
    CohortModuleSchedule.create!(
      cohort: @cohort, curriculum_module: @mod, start_date: Date.new(2027, 3, 8),
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    Lesson.create!(
      curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id,
      title: "Friday Lab", position: 0, release_day: 4, published: true
    )

    friday_skip_id = nil
    saturday_skip_id = nil
    travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-13", label: "Saturday Holiday" }
          ]
        },
        as: :json
      assert_response :ok
      preview = response.parsed_body
      slot = preview["cohorts"].find { |c| c["cohort_id"] == @cohort.id }["modules"].sole["slots"].sole
      assert_equal "2027-03-12", slot["nominal_date"]
      assert_equal "2027-03-15", slot["effective_date"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-13", label: "Saturday Holiday" }
          ],
          fingerprint: preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      by_date = response.parsed_body["skip_dates"].index_by { |row| row["skip_on"] }
      friday_skip_id = by_date.fetch("2027-03-12").fetch("id")
      saturday_skip_id = by_date.fetch("2027-03-13").fetch("id")
    end

    published_slot = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
      .fetch(CohortLearningDateAdjustment.module_slot_key(@mod.id, 4))
    assert_equal [
      { "skip_date_id" => friday_skip_id, "date" => "2027-03-12", "effect_at" => "2027-03-12T06:00:00Z" },
      { "skip_date_id" => saturday_skip_id, "date" => "2027-03-13", "effect_at" => "2027-03-13T06:00:00Z" }
    ].sort_by { |c| c["skip_date_id"] }, published_slot.causes

    # Later schedule edit drops Saturday from the module pattern.
    @mod.update!(schedule_days: "weekdays")

    # Saturday was a teaching day when the shift was published; deleting it after the shift took effect must stay refused.
    [ Time.utc(2027, 3, 14, 18, 0, 0), Time.utc(2027, 3, 16, 18, 0, 0) ].each do |check_time|
      travel_to check_time do
        post "/api/v1/learning_skip_dates/preview",
          headers: auth(@admin, "alpha"),
          params: { remove_ids: [ saturday_skip_id ] },
          as: :json
        assert_response :unprocessable_entity
        assert_equal "past_skip_date_locked", response.parsed_body["code"]

        patch "/api/v1/learning_skip_dates",
          headers: auth(@admin, "alpha"),
          params: { remove_ids: [ saturday_skip_id ], fingerprint: "unused" },
          as: :json
        assert_response :unprocessable_entity
        assert_equal "past_skip_date_locked", response.parsed_body["code"]
        assert LearningSkipDate.exists?(saturday_skip_id)
      end
    end
  end

  test "archiving a shifted lesson does not allow deleting a past holiday that pushed the delayed weekly close" do
    @window.destroy!
    CohortModuleSchedule.where(cohort_id: @cohort.id).delete_all
    Lesson.where(module_id: @mod.id).delete_all
    @cohort.update!(start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30))
    CohortModuleSchedule.create!(
      cohort: @cohort, curriculum_module: @mod, start_date: Date.new(2027, 3, 8),
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    friday_lesson = Lesson.create!(
      curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id,
      title: "Friday Lab", position: 0, release_day: 4, published: true
    )
    # Saturday 2027-03-13 17:00 America/Chicago (CST = UTC-6) -> 23:00Z
    CohortModuleSubmissionWindow.create!(
      cohort: @cohort, curriculum_module: @mod, week_number: 1,
      submissions_close_at: Time.utc(2027, 3, 13, 23, 0, 0),
      created_by: @admin, updated_by: @admin, school_id: @alpha.id, curriculum_id: @curriculum.id
    )

    friday_skip_id = nil
    tuesday_skip_id = nil
    travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-16", label: "Tuesday Holiday" }
          ]
        },
        as: :json
      assert_response :ok
      preview = response.parsed_body
      mod_proj = preview["cohorts"].find { |c| c["cohort_id"] == @cohort.id }["modules"].sole
      assert_equal "2027-03-15", mod_proj["slots"].sole["effective_date"]
      # Friday (+3 days) delays Saturday close to Tuesday; Tuesday holiday moves close to Wednesday 17:00 CDT (22:00Z).
      assert_equal "2027-03-17T22:00:00Z", mod_proj["submission_windows"].sole["effective_close_at"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-16", label: "Tuesday Holiday" }
          ],
          fingerprint: preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      by_date = response.parsed_body["skip_dates"].index_by { |row| row["skip_on"] }
      friday_skip_id = by_date.fetch("2027-03-12").fetch("id")
      tuesday_skip_id = by_date.fetch("2027-03-16").fetch("id")
    end

    published_close = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
      .fetch(CohortLearningDateAdjustment.week_close_key(@mod.id, 1))
    assert_equal [
      { "skip_date_id" => friday_skip_id, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" },
      { "skip_date_id" => tuesday_skip_id, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
    ].sort_by { |c| c["skip_date_id"] }, published_close.causes

    # Archiving the Friday lesson later must not defeat Tuesday's stored cause once Tuesday 17:00 CDT (22:00Z) arrives.
    friday_lesson.update!(archived_at: Time.utc(2027, 3, 15, 18, 0, 0))

    [ Time.utc(2027, 3, 16, 22, 0, 0), Time.utc(2027, 3, 18, 18, 0, 0) ].each do |check_time|
      travel_to check_time do
        post "/api/v1/learning_skip_dates/preview",
          headers: auth(@admin, "alpha"),
          params: { remove_ids: [ tuesday_skip_id ] },
          as: :json
        assert_response :unprocessable_entity
        assert_equal "past_skip_date_locked", response.parsed_body["code"]

        patch "/api/v1/learning_skip_dates",
          headers: auth(@admin, "alpha"),
          params: { remove_ids: [ tuesday_skip_id ], fingerprint: "unused" },
          as: :json
        assert_response :unprocessable_entity
        assert_equal "past_skip_date_locked", response.parsed_body["code"]
        assert LearningSkipDate.exists?(tuesday_skip_id)
      end
    end
  end

  test "later unrelated apply after archiving shifted lesson retains past Tuesday cause and keeps Tuesday locked" do
    # Verify both windows after Tuesday's original close (Tue 17:00 CDT) and before Wednesday's published close (Wed 17:00 CDT):
    # 1. Wednesday morning (today == Wed Mar 17, so Tue Mar 16 is strictly before today) with an unrelated future holiday
    # 2. Tuesday evening (today == Tue Mar 16, after Tue's 17:00 close) with a future Wednesday holiday
    [
      [ Time.utc(2027, 3, 17, 15, 0, 0), "2027-03-24", "Future Wednesday Holiday", Time.utc(2027, 3, 17, 16, 0, 0) ],
      [ Time.utc(2027, 3, 16, 23, 0, 0), "2027-03-17", "Wednesday Holiday", Time.utc(2027, 3, 17, 15, 0, 0) ]
    ].each_with_index do |(apply_time, extra_holiday_date, extra_label, removal_check_time), idx|
      cohort = Cohort.create!(
        curriculum: @curriculum, school_id: @alpha.id, name: "Archived Lesson Reapply #{idx}",
        start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30),
        status: :upcoming, course_delivery: "program"
      )
      mod = CurriculumModule.create!(
        curriculum: @curriculum, school_id: @alpha.id, name: "Reapply Mod #{idx}",
        position: 10 + idx, day_offset: 0, schedule_days: "weekdays"
      )
      cohort.update!(content_defaults: { mod.id.to_s => { "assigned" => true } })
      CohortModuleSchedule.create!(
        cohort: cohort, curriculum_module: mod, start_date: Date.new(2027, 3, 8),
        school_id: @alpha.id, curriculum_id: @curriculum.id
      )
      friday_lesson = Lesson.create!(
        curriculum_module: mod, school_id: @alpha.id, curriculum_id: @curriculum.id,
        title: "Friday Lab #{idx}", position: 0, release_day: 4, published: true
      )
      # Saturday 2027-03-13 17:00 America/Chicago (CST = UTC-6) -> 23:00Z
      CohortModuleSubmissionWindow.create!(
        cohort: cohort, curriculum_module: mod, week_number: 1,
        submissions_close_at: Time.utc(2027, 3, 13, 23, 0, 0),
        created_by: @admin, updated_by: @admin, school_id: @alpha.id, curriculum_id: @curriculum.id
      )

      friday_skip_id = nil
      tuesday_skip_id = nil
      travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
        post "/api/v1/learning_skip_dates/preview",
          headers: auth(@admin, "alpha"),
          params: {
            cohort_id: cohort.id,
            add: [
              { skip_on: "2027-03-12", label: "Friday Holiday #{idx}" },
              { skip_on: "2027-03-16", label: "Tuesday Holiday #{idx}" }
            ]
          },
          as: :json
        assert_response :ok
        preview = response.parsed_body

        patch "/api/v1/learning_skip_dates",
          headers: auth(@admin, "alpha"),
          params: {
            cohort_id: cohort.id,
            add: [
              { skip_on: "2027-03-12", label: "Friday Holiday #{idx}" },
              { skip_on: "2027-03-16", label: "Tuesday Holiday #{idx}" }
            ],
            fingerprint: preview["fingerprint"]
          },
          as: :json
        assert_response :ok
        by_date = response.parsed_body["skip_dates"].index_by { |row| row["skip_on"] }
        friday_skip_id = by_date.fetch("2027-03-12").fetch("id")
        tuesday_skip_id = by_date.fetch("2027-03-16").fetch("id")
      end

      close_key = CohortLearningDateAdjustment.week_close_key(mod.id, 1)
      expected_causes = [
        { "skip_date_id" => friday_skip_id, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" },
        { "skip_date_id" => tuesday_skip_id, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
      ].sort_by { |c| c["skip_date_id"] }
      published_close = CohortLearningDateLookup.for_cohort(cohort.id, school_id: @alpha.id).fetch(close_key)
      assert_equal "2027-03-17T22:00:00Z", published_close.effective_value
      assert_equal expected_causes, published_close.causes

      # Archive the Friday lesson on Monday before Tuesday's close passes.
      friday_lesson.update!(archived_at: Time.utc(2027, 3, 15, 18, 0, 0))

      # Preview and apply an unrelated future holiday before Wednesday's published close passes.
      # The projector returns the close to nominal Saturday, but past causes must remain append-only.
      travel_to apply_time do
        post "/api/v1/learning_skip_dates/preview",
          headers: auth(@admin, "alpha"),
          params: {
            cohort_id: cohort.id,
            add: [ { skip_on: extra_holiday_date, label: extra_label } ]
          },
          as: :json
        assert_response :ok
        unrelated_preview = response.parsed_body
        assert unrelated_preview["requires_shortening_confirmation"]
        projected_window = unrelated_preview["cohorts"].sole["modules"].sole["submission_windows"].sole
        assert_equal "2027-03-13T23:00:00Z", projected_window["effective_close_at"]

        patch "/api/v1/learning_skip_dates",
          headers: auth(@admin, "alpha"),
          params: {
            cohort_id: cohort.id,
            add: [ { skip_on: extra_holiday_date, label: extra_label } ],
            fingerprint: unrelated_preview["fingerprint"],
            cutoff_date: unrelated_preview["cutoff_date"],
            confirm_shortening: true
          },
          as: :json
        assert_response :ok
      end

      updated_close = CohortLearningDateLookup.for_cohort(cohort.id, school_id: @alpha.id).fetch(close_key)
      assert_equal "2027-03-13T23:00:00Z", updated_close.effective_value
      assert_equal expected_causes, updated_close.causes

      # A fresh request attempting to remove Tuesday must still be rejected by the guard.
      travel_to removal_check_time do
        post "/api/v1/learning_skip_dates/preview",
          headers: auth(@admin, "alpha"),
          params: { cohort_id: cohort.id, remove_ids: [ tuesday_skip_id ] },
          as: :json
        assert_response :unprocessable_entity
        assert_equal "past_skip_date_locked", response.parsed_body["code"]

        patch "/api/v1/learning_skip_dates",
          headers: auth(@admin, "alpha"),
          params: { cohort_id: cohort.id, remove_ids: [ tuesday_skip_id ], fingerprint: "unused" },
          as: :json
        assert_response :unprocessable_entity
        assert_equal "past_skip_date_locked", response.parsed_body["code"]
        assert LearningSkipDate.exists?(tuesday_skip_id)
      end
    end
  end

  test "Friday to Tuesday to Wednesday close allows removing Tuesday at 16:59:59 Chicago time and locks at 17:00:00 and later" do
    @window.destroy!
    CohortModuleSchedule.where(cohort_id: @cohort.id).delete_all
    Lesson.where(module_id: @mod.id).delete_all
    @cohort.update!(start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30))
    CohortModuleSchedule.create!(
      cohort: @cohort, curriculum_module: @mod, start_date: Date.new(2027, 3, 8),
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    Lesson.create!(
      curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id,
      title: "Friday Lab", position: 0, release_day: 4, published: true
    )
    # Saturday 2027-03-13 17:00 America/Chicago (CST = UTC-6) -> 23:00Z
    CohortModuleSubmissionWindow.create!(
      cohort: @cohort, curriculum_module: @mod, week_number: 1,
      submissions_close_at: Time.utc(2027, 3, 13, 23, 0, 0),
      created_by: @admin, updated_by: @admin, school_id: @alpha.id, curriculum_id: @curriculum.id
    )

    friday_skip_id = nil
    tuesday_skip_id = nil
    travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-16", label: "Tuesday Holiday" }
          ]
        },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-16", label: "Tuesday Holiday" }
          ],
          fingerprint: preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      by_date = response.parsed_body["skip_dates"].index_by { |row| row["skip_on"] }
      friday_skip_id = by_date.fetch("2027-03-12").fetch("id")
      tuesday_skip_id = by_date.fetch("2027-03-16").fetch("id")
    end

    # Tuesday 2027-03-16 16:59:59 CDT (UTC-5) = 2027-03-16T21:59:59Z:
    # Close without Tuesday's skip is Tuesday 17:00:00 CDT (22:00:00Z), so Tuesday has not taken effect yet.
    before_close_preview = nil
    travel_to Time.utc(2027, 3, 16, 21, 59, 59) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ tuesday_skip_id ] },
        as: :json
      assert_response :ok
      before_close_preview = response.parsed_body
      assert before_close_preview["requires_shortening_confirmation"]
      win = before_close_preview["cohorts"].find { |c| c["cohort_id"] == @cohort.id }["modules"].sole["submission_windows"].sole
      assert_equal "2027-03-16T22:00:00Z", win["effective_close_at"]
    end

    # At Tuesday 17:00:00 CDT (22:00:00Z) and 17:00:01 CDT (22:00:01Z), removing Tuesday is refused.
    [ Time.utc(2027, 3, 16, 22, 0, 0), Time.utc(2027, 3, 16, 22, 0, 1) ].each do |locked_time|
      travel_to locked_time do
        post "/api/v1/learning_skip_dates/preview",
          headers: auth(@admin, "alpha"),
          params: { remove_ids: [ tuesday_skip_id ] },
          as: :json
        assert_response :unprocessable_entity
        assert_equal "past_skip_date_locked", response.parsed_body["code"]

        patch "/api/v1/learning_skip_dates",
          headers: auth(@admin, "alpha"),
          params: {
            remove_ids: [ tuesday_skip_id ],
            fingerprint: before_close_preview["fingerprint"],
            confirm_shortening: true
          },
          as: :json
        assert_response :unprocessable_entity
        assert_equal "past_skip_date_locked", response.parsed_body["code"]
        assert LearningSkipDate.exists?(tuesday_skip_id)
      end
    end

    # Applying the removal at 16:59:59 CDT succeeds, reverts the close to Tuesday 17:00 CDT, and keeps Friday locked.
    travel_to Time.utc(2027, 3, 16, 21, 59, 59) do
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          remove_ids: [ tuesday_skip_id ],
          fingerprint: before_close_preview["fingerprint"],
          confirm_shortening: true
        },
        as: :json
      assert_response :ok
      assert_not LearningSkipDate.exists?(tuesday_skip_id)
      assert LearningSkipDate.exists?(friday_skip_id)

      published_close = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
        .fetch(CohortLearningDateAdjustment.week_close_key(@mod.id, 1))
      assert_equal "2027-03-16T22:00:00Z", published_close.effective_value
      assert_equal [
        { "skip_date_id" => friday_skip_id, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" }
      ], published_close.causes

      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ friday_skip_id ] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
    end
  end

  test "school holiday on same Tuesday added after archiving cohort with cohort-only Tuesday skip can be removed on Wednesday while cohort skip stays locked" do
    cohort_tuesday_id = nil
    travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: {
          cohort_id: @cohort.id,
          add: [ { skip_on: "2027-03-16", label: "Cohort Tuesday Skip" } ]
        },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          cohort_id: @cohort.id,
          add: [ { skip_on: "2027-03-16", label: "Cohort Tuesday Skip" } ],
          fingerprint: preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      cohort_tuesday_id = response.parsed_body["skip_dates"].sole.fetch("id")
    end

    # Archive all cohorts in Alpha before adding a school-wide holiday on the same Tuesday.
    @cohort.update!(status: :archived)
    @self_paced.update!(status: :archived)

    school_tuesday_id = nil
    travel_to Time.utc(2027, 3, 11, 19, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "School Tuesday Holiday" } ] },
        as: :json
      assert_response :ok
      school_preview = response.parsed_body
      assert_equal 0, school_preview.dig("summary", "evaluated_cohorts_count")

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [ { skip_on: "2027-03-16", label: "School Tuesday Holiday" } ],
          fingerprint: school_preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      assert_equal 0, response.parsed_body["applied_adjustments_count"]
      school_tuesday_id = response.parsed_body["skip_dates"].find { |row| row["scope"] == "school" }.fetch("id")
    end

    archived_facts = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id)
    assert_equal [
      { "skip_date_id" => cohort_tuesday_id, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" }
    ], archived_facts.fetch("module:#{@mod.id}:slot:1").causes
    assert_equal [
      { "skip_date_id" => cohort_tuesday_id, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
    ], archived_facts.fetch("module:#{@mod.id}:week:1:close").causes

    # On Wednesday 2027-03-17, removing both together is refused atomically (cohort row is locked),
    # removing the unused school holiday alone succeeds, and removing the cohort-only row stays refused.
    travel_to Time.utc(2027, 3, 17, 15, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ school_tuesday_id, cohort_tuesday_id ] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
      assert LearningSkipDate.exists?(school_tuesday_id)
      assert LearningSkipDate.exists?(cohort_tuesday_id)

      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ school_tuesday_id ] },
        as: :json
      assert_response :ok
      remove_school_preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ school_tuesday_id ], fingerprint: remove_school_preview["fingerprint"] },
        as: :json
      assert_response :ok
      assert_not LearningSkipDate.exists?(school_tuesday_id)
      assert LearningSkipDate.exists?(cohort_tuesday_id)

      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ cohort_tuesday_id ] },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ cohort_tuesday_id ], fingerprint: "unused" },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
      assert LearningSkipDate.exists?(cohort_tuesday_id)
    end
  end

  test "preview fingerprint is stable for unchanged previews and detects persisted cause changes" do
    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Holiday" } ] },
        as: :json
      assert_response :ok
      first_fp = response.parsed_body["fingerprint"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-15", label: "Holiday" } ], fingerprint: first_fp },
        as: :json
      assert_response :ok
      skip_id = response.parsed_body["skip_dates"].sole.fetch("id")

      # Two unchanged previews back-to-back produce the exact same fingerprint.
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-22", label: "Next Week Holiday" } ] },
        as: :json
      assert_response :ok
      fp_a = response.parsed_body["fingerprint"]

      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-22", label: "Next Week Holiday" } ] },
        as: :json
      assert_response :ok
      fp_b = response.parsed_body["fingerprint"]
      assert_equal fp_a, fp_b

      # Changing a persisted adjustment's causes invalidates the preview fingerprint (409 stale_preview).
      adj = CohortLearningDateAdjustment.find_by!(
        cohort_id: @cohort.id,
        schedule_item_key: CohortLearningDateAdjustment.module_slot_key(@mod.id, 0)
      )
      adj.update!(
        causes: [
          { "skip_date_id" => skip_id, "date" => "2027-03-15", "effect_at" => "2027-03-15T06:00:00Z" }
        ]
      )

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-22", label: "Next Week Holiday" } ], fingerprint: fp_a },
        as: :json
      assert_response :conflict
      assert_equal "stale_preview", response.parsed_body["code"]
      assert_not_equal fp_a, response.parsed_body.dig("preview", "fingerprint")
    end
  end

  test "apply refuses removal with 422 and zero writes when clock crosses cutoff between fingerprint computation and write" do
    @window.destroy!
    CohortModuleSchedule.where(cohort_id: @cohort.id).delete_all
    Lesson.where(module_id: @mod.id).delete_all
    @cohort.update!(start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30))
    CohortModuleSchedule.create!(
      cohort: @cohort, curriculum_module: @mod, start_date: Date.new(2027, 3, 8),
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    Lesson.create!(
      curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id,
      title: "Friday Lab", position: 0, release_day: 4, published: true
    )
    # Saturday 2027-03-13 17:00 America/Chicago (CST = UTC-6) -> 23:00Z
    CohortModuleSubmissionWindow.create!(
      cohort: @cohort, curriculum_module: @mod, week_number: 1,
      submissions_close_at: Time.utc(2027, 3, 13, 23, 0, 0),
      created_by: @admin, updated_by: @admin, school_id: @alpha.id, curriculum_id: @curriculum.id
    )

    friday_skip_id = nil
    tuesday_skip_id = nil
    travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-16", label: "Tuesday Holiday" }
          ]
        },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-16", label: "Tuesday Holiday" }
          ],
          fingerprint: preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      by_date = response.parsed_body["skip_dates"].index_by { |row| row["skip_on"] }
      friday_skip_id = by_date.fetch("2027-03-12").fetch("id")
      tuesday_skip_id = by_date.fetch("2027-03-16").fetch("id")
    end

    close_key = CohortLearningDateAdjustment.week_close_key(@mod.id, 1)
    expected_causes = [
      { "skip_date_id" => friday_skip_id, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" },
      { "skip_date_id" => tuesday_skip_id, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
    ].sort_by { |c| c["skip_date_id"] }

    before_close_preview = nil
    travel_to Time.utc(2027, 3, 16, 21, 59, 59) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { remove_ids: [ tuesday_skip_id ] },
        as: :json
      assert_response :ok
      before_close_preview = response.parsed_body
    end

    original_new = LearningSkipDateBatchService.method(:new)
    test_case = self
    LearningSkipDateBatchService.define_singleton_method(:new) do |**kwargs|
      service = original_new.call(**kwargs)
      original_compute = service.method(:compute_fingerprint)
      service.define_singleton_method(:compute_fingerprint) do |**fp_kwargs|
        fp = original_compute.call(**fp_kwargs)
        test_case.travel_to Time.utc(2027, 3, 16, 22, 0, 0)
        fp
      end
      service
    end

    travel_to Time.utc(2027, 3, 16, 21, 59, 59) do
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          remove_ids: [ tuesday_skip_id ],
          fingerprint: before_close_preview["fingerprint"],
          confirm_shortening: true
        },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
    end

    assert LearningSkipDate.exists?(tuesday_skip_id)
    assert LearningSkipDate.exists?(friday_skip_id)
    published_close = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id).fetch(close_key)
    assert_equal "2027-03-17T22:00:00Z", published_close.effective_value
    assert_equal expected_causes, published_close.causes
  ensure
    LearningSkipDateBatchService.define_singleton_method(:new, original_new) if original_new
  end

  test "apply refuses unrelated cause clear with 422 and zero writes when clock crosses cutoff between fingerprint computation and write" do
    @window.destroy!
    CohortModuleSchedule.where(cohort_id: @cohort.id).delete_all
    Lesson.where(module_id: @mod.id).delete_all
    @cohort.update!(start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30))
    CohortModuleSchedule.create!(
      cohort: @cohort, curriculum_module: @mod, start_date: Date.new(2027, 3, 8),
      school_id: @alpha.id, curriculum_id: @curriculum.id
    )
    friday_lesson = Lesson.create!(
      curriculum_module: @mod, school_id: @alpha.id, curriculum_id: @curriculum.id,
      title: "Friday Lab", position: 0, release_day: 4, published: true
    )
    # Saturday 2027-03-13 17:00 America/Chicago (CST = UTC-6) -> 23:00Z
    CohortModuleSubmissionWindow.create!(
      cohort: @cohort, curriculum_module: @mod, week_number: 1,
      submissions_close_at: Time.utc(2027, 3, 13, 23, 0, 0),
      created_by: @admin, updated_by: @admin, school_id: @alpha.id, curriculum_id: @curriculum.id
    )

    friday_skip_id = nil
    tuesday_skip_id = nil
    travel_to Time.utc(2027, 3, 11, 18, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-16", label: "Tuesday Holiday" }
          ]
        },
        as: :json
      assert_response :ok
      preview = response.parsed_body

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [
            { skip_on: "2027-03-12", label: "Friday Holiday" },
            { skip_on: "2027-03-16", label: "Tuesday Holiday" }
          ],
          fingerprint: preview["fingerprint"]
        },
        as: :json
      assert_response :ok
      by_date = response.parsed_body["skip_dates"].index_by { |row| row["skip_on"] }
      friday_skip_id = by_date.fetch("2027-03-12").fetch("id")
      tuesday_skip_id = by_date.fetch("2027-03-16").fetch("id")
    end

    close_key = CohortLearningDateAdjustment.week_close_key(@mod.id, 1)
    expected_causes = [
      { "skip_date_id" => friday_skip_id, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" },
      { "skip_date_id" => tuesday_skip_id, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
    ].sort_by { |c| c["skip_date_id"] }

    friday_lesson.update!(archived_at: Time.utc(2027, 3, 15, 18, 0, 0))

    unrelated_preview = nil
    travel_to Time.utc(2027, 3, 16, 21, 59, 59) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-24", label: "Future Holiday" } ] },
        as: :json
      assert_response :ok
      unrelated_preview = response.parsed_body
    end

    original_new = LearningSkipDateBatchService.method(:new)
    test_case = self
    LearningSkipDateBatchService.define_singleton_method(:new) do |**kwargs|
      service = original_new.call(**kwargs)
      original_compute = service.method(:compute_fingerprint)
      service.define_singleton_method(:compute_fingerprint) do |**fp_kwargs|
        fp = original_compute.call(**fp_kwargs)
        test_case.travel_to Time.utc(2027, 3, 16, 22, 0, 0)
        fp
      end
      service
    end

    travel_to Time.utc(2027, 3, 16, 21, 59, 59) do
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          add: [ { skip_on: "2027-03-24", label: "Future Holiday" } ],
          fingerprint: unrelated_preview["fingerprint"],
          confirm_shortening: true
        },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "past_skip_date_locked", response.parsed_body["code"]
    end

    assert_not LearningSkipDate.exists?(school_id: @alpha.id, skip_on: Date.new(2027, 3, 24))
    published_close = CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id).fetch(close_key)
    assert_equal "2027-03-17T22:00:00Z", published_close.effective_value
    assert_equal expected_causes, published_close.causes
  ensure
    LearningSkipDateBatchService.define_singleton_method(:new, original_new) if original_new
  end

  test "empty module weekly close with 731 consecutive skip dates reports blocking conflict and refuses publication" do
    Lesson.where(module_id: @mod.id).delete_all
    close_key = CohortLearningDateAdjustment.week_close_key(@mod.id, 1)
    # @window closes on Tuesday 2027-03-16 17:00 America/Chicago (22:00Z)
    consecutive_skips = (0...731).map do |offset|
      { skip_on: (Date.new(2027, 3, 16) + offset).iso8601, label: "Skip #{offset}" }
    end

    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      post "/api/v1/learning_skip_dates/preview",
        headers: auth(@admin, "alpha"),
        params: { cohort_id: @cohort.id, add: consecutive_skips },
        as: :json
      assert_response :ok
      preview = response.parsed_body
      assert_equal false, preview["can_apply"]
      assert_equal 1, preview.dig("summary", "blocking_conflicts_count")
      conflict = preview["conflicts"].find { |c| c["schedule_item_key"] == close_key }
      assert_not_nil conflict
      assert_equal "impossible_order", conflict["code"]
      assert_equal "blocking", conflict["severity"]

      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: {
          cohort_id: @cohort.id,
          add: consecutive_skips,
          fingerprint: preview["fingerprint"],
          cutoff_date: preview["cutoff_date"],
          confirm_conflicts: true
        },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "impossible_order", response.parsed_body["code"]
      assert_equal 0, LearningSkipDate.count
      assert_equal 0, CohortLearningDateAdjustment.count
    end
  end

  test "apply renders 409 busy when lock acquisition retries are exhausted" do
    attempts = 0
    original_new = LearningSkipDateBatchService.method(:new)
    LearningSkipDateBatchService.define_singleton_method(:new) do |**kwargs|
      service = original_new.call(**kwargs)
      service.define_singleton_method(:lock_batch_resources!) do |**_lock_kwargs|
        attempts += 1
        raise LearningSkipDateBatchService::LockRetryNeeded
      end
      service
    end

    travel_to Time.utc(2027, 3, 1, 12, 0, 0) do
      patch "/api/v1/learning_skip_dates",
        headers: auth(@admin, "alpha"),
        params: { add: [ { skip_on: "2027-03-16", label: "Spring Holiday" } ], fingerprint: "any" },
        as: :json
      assert_response :conflict
      assert_equal "busy", response.parsed_body["code"]
      assert_equal LearningSkipDateBatchService::MAX_LOCK_ATTEMPTS, attempts
      assert_equal 0, LearningSkipDate.count
    end
  ensure
    LearningSkipDateBatchService.define_singleton_method(:new, original_new) if original_new
  end

  test "add-only apply asks for a new preview when school midnight passes after its fingerprint check" do
    travel_to Time.utc(2027, 3, 15, 4, 59, 59)
    add = [ { skip_on: "2027-03-15" } ]
    post "/api/v1/learning_skip_dates/preview", headers: auth(@admin, "alpha"), params: { add: }, as: :json
    assert_response :ok
    preview = response.parsed_body
    assert_equal "2027-03-14", preview.fetch("cutoff_date")
    OpenapiContract.validate_request!(request)

    original_new = LearningSkipDateBatchService.method(:new)
    cross_midnight = -> { travel_to Time.utc(2027, 3, 15, 5, 0, 0) }
    LearningSkipDateBatchService.define_singleton_method(:new) do |**kwargs|
      original_new.call(**kwargs).tap do |service|
        service.define_singleton_method(:validate_no_past_affected_clears!) do |**args|
          super(**args)
          cross_midnight.call
        end
      end
    end

    assert_no_difference [ "LearningSkipDate.count", "CohortLearningDateAdjustment.count" ] do
      patch "/api/v1/learning_skip_dates", headers: auth(@admin, "alpha"),
        params: { add:, fingerprint: preview.fetch("fingerprint"), cutoff_date: preview.fetch("cutoff_date") }, as: :json
      assert_response :conflict
      assert_equal "stale_preview", response.parsed_body.fetch("code")
      assert_match "school day changed", response.parsed_body.fetch("error")
      OpenapiContract.validate_request!(request)
    end
  ensure
    LearningSkipDateBatchService.define_singleton_method(:new, original_new) if original_new
    travel_back
  end

  test "apply cannot move a weekly close that passes during publication" do
    close_at = @window.submissions_close_at
    travel_to close_at - 1.second
    add = [ { skip_on: "2027-03-16" } ]
    headers = auth(@admin, "alpha")
    post "/api/v1/learning_skip_dates/preview", headers:, params: { add: }, as: :json
    assert_response :ok
    preview = response.parsed_body
    assert_equal 1, preview.dig("summary", "changed_windows_count")

    original_new = LearningSkipDateBatchService.method(:new)
    cross_close = -> { travel_to close_at }
    LearningSkipDateBatchService.define_singleton_method(:new) do |**kwargs|
      original_new.call(**kwargs).tap do |service|
        service.define_singleton_method(:validate_no_past_affected_clears!) do |**args|
          super(**args)
          cross_close.call
        end
      end
    end

    assert_no_difference [ "LearningSkipDate.count", "CohortLearningDateAdjustment.count" ] do
      patch "/api/v1/learning_skip_dates", headers:,
        params: { add:, fingerprint: preview.fetch("fingerprint"), cutoff_date: preview.fetch("cutoff_date") }, as: :json
      assert_response :conflict
      assert_equal "stale_preview", response.parsed_body.fetch("code")
    end
  ensure
    LearningSkipDateBatchService.define_singleton_method(:new, original_new) if original_new
    travel_back
  end

  test "scope IDs must be positive integers and added entries must be objects" do
    get "/api/v1/learning_skip_dates", headers: auth(@admin, "alpha"), params: { cohort_id: "#{@cohort.id}wrong" }
    assert_response :unprocessable_entity
    assert_match "cohort_id", response.parsed_body.fetch("error")

    [
      { cohort_id: [ @cohort.id ] },
      { cohort_id: "0" },
      { cohort_id: "9223372036854775808" },
      { add: [ { cohort_id: false, skip_on: "2027-03-15" } ] },
      { add: [ { cohort_id: 1.5, skip_on: "2027-03-15" } ] },
      { add: [ [ [ "skip_on", "2027-03-15" ] ] ] },
      { add: [ "2027-03-15" ] },
      { add: [ nil ] }
    ].each do |params|
      travel_to Time.utc(2027, 3, 1, 12) do
        post "/api/v1/learning_skip_dates/preview", headers: auth(@admin, "alpha"), params:, as: :json
        assert_response :unprocessable_entity, params.inspect
        assert_equal "invalid_skip_date", response.parsed_body.fetch("code")
      end
    end

    get "/api/v1/learning_skip_dates", headers: auth(@admin, "alpha"), params: { cohort_id: @cohort.id.to_s }
    assert_response :ok
    assert_equal @cohort.id, response.parsed_body.fetch("cohorts").sole.fetch("cohort_id")
  end

  test "curriculum copy rekeys a shifted lesson and preserves all published date facts" do
    travel_to Time.utc(2027, 3, 1, 12) do
      @mod.lessons.each { |lesson| lesson.content_blocks.create!(block_type: :text, position: 0, body: "Sample reading") }
      publish_batch(add: [ { skip_on: "2027-03-15" } ])
    end
    lesson_key = CohortLearningDateAdjustment.lesson_key(@lesson1.id)
    shifted = @cohort.cohort_learning_date_adjustments.find_by!(schedule_item_key: lesson_key)
    shifted.update!(frozen_at: Time.utc(2027, 3, 16, 5))
    before = @cohort.cohort_learning_date_adjustments.index_by(&:id)

    travel_to Time.utc(2027, 3, 17, 12) do
      post "/api/v1/cohorts/#{@cohort.id}/curriculum_copy", headers: auth(@admin, "alpha"),
        params: { source_curriculum_id: @curriculum.id }, as: :json
      assert_response :created
    end
    copy = response.parsed_body.fetch("curriculum_copy")
    copied_lesson = Lesson.find(copy.fetch("lesson_ids").fetch(@lesson1.id.to_s))
    after = @cohort.cohort_learning_date_adjustments.reload.index_by(&:id)
    assert_equal before.keys.sort, after.keys.sort
    before.each do |id, original|
      assert_equal original.attributes.except("schedule_item_key"), after.fetch(id).attributes.except("schedule_item_key")
      case original.parsed_key.fetch(:kind)
      when :module_slot, :week_close
        assert_equal copied_lesson.module_id, after.fetch(id).parsed_key.fetch(:module_id)
      when :lesson
        assert_equal copy.fetch("lesson_ids").fetch(original.parsed_key.fetch(:lesson_id).to_s), after.fetch(id).parsed_key.fetch(:lesson_id)
      end
    end

    facts = CohortLearningDateLookup.for_cohort(@cohort.id.to_s, school_id: @alpha.id)
    assert_equal facts, CohortLearningDateLookup.for_cohorts([ @cohort.id.to_s ], school_id: @alpha.id).fetch(@cohort.id)
    assert_not facts.key?(lesson_key)
    assert_equal Date.new(2027, 3, 16), facts.fetch(CohortLearningDateAdjustment.lesson_key(copied_lesson.id)).effective_date
    get "/api/v1/learning_skip_dates", headers: auth(@admin, "alpha"), params: { cohort_id: @cohort.id }
    assert_response :ok
    projected = response.parsed_body.fetch("cohorts").sole.fetch("modules").sole.fetch("lessons")
    assert_equal "2027-03-16", projected.find { |lesson| lesson["lesson_id"] == copied_lesson.id }.fetch("effective_date")
  end

  test "an archived cohort never reads a removed skip as an applied cause after restoration" do
    travel_to Time.utc(2027, 3, 1, 12) do
      @enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: false)
      publish_batch(add: [ { skip_on: "2027-03-15" } ])
      skip_id = LearningSkipDate.find_by!(school_id: @alpha.id).id
      lesson_key = CohortLearningDateAdjustment.lesson_key(@lesson1.id)
      lookup = -> { CohortLearningDateLookup.for_cohort(@cohort.id, school_id: @alpha.id).fetch(lesson_key) }
      assert_equal [ skip_id ], lookup.call.causes.pluck("skip_date_id")

      @cohort.update!(status: :archived)
      publish_batch(remove_ids: [ skip_id ])
      assert_empty lookup.call.causes
      @cohort.update!(status: :upcoming)
      fact = lookup.call
      assert_empty fact.causes
      assert_equal Date.new(2027, 3, 16), fact.effective_date
    end

    travel_to Time.utc(2027, 3, 15, 18) do
      get "/api/v1/dashboard", params: { cohort_id: @cohort.id }, headers: auth(@student, "alpha")
      assert_response :ok
      lesson = response.parsed_body.dig("dashboard", "modules", 0, "lessons").find { |entry| entry["id"] == @lesson1.id }
      assert_equal [ "2027-03-16", false ], lesson.values_at("unlock_date", "available")
    end
  end

  test "published weekly close drives Lesson, Learn, Today, and submission writes through switch-off" do
    first_block = @lesson1.content_blocks.create!(block_type: :exercise, title: "Intro practice", submission_type: :text_submission)
    extended_student = User.create!(clerk_id: "extended_student", email: "extended@example.test", role: :student)
    @alpha.school_memberships.create!(user: extended_student, role: :student, state: :active)
    extended_enrollment = @cohort.enrollments.create!(user: extended_student, status: :active)
    [ @enrollment, extended_enrollment ].each do |enrollment|
      enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: false)
    end

    nominal = @window.submissions_close_at
    adjusted = Time.utc(2027, 3, 17, 22)
    extension = adjusted + 1.hour
    travel_to Time.utc(2027, 3, 14, 16) do
      publish_batch(add: [ { skip_on: (LearningCalendar.today(school_id: @alpha.id) + 1).iso8601 } ])
      extended_enrollment.learner_extensions.new(scope: "lesson", lesson: @lesson1,
        submissions_close_at: extension, reason: "Extra time").record_change!(actor: @admin)
    end

    # The later lesson is still locked on Tuesday, even while the first shifted lesson is open.
    travel_to nominal do
      get "/api/v1/lessons/#{@lesson3.id}", params: { cohort_id: @cohort.id }, headers: auth(@student, "alpha")
      assert_response :forbidden
    end

    @beta.school_memberships.create!(user: @student, role: :student, state: :active)
    beta_enrollment = @beta_cohort.enrollments.create!(user: @student, status: :active)
    beta_enrollment.module_assignments.create!(curriculum_module: @beta_mod, unlocked: true)
    @beta_cohort.cohort_module_submission_windows.create!(curriculum_module: @beta_mod, week_number: 1, submissions_close_at: nominal)
    SchoolSetting.find_by!(school_id: @alpha.id).update!(features: { "learning_skip_dates" => false })
    travel_to nominal do
      patch "/api/v1/cohorts/#{@cohort.id}/modules/#{@mod.id}/submission_windows",
        headers: auth(@admin, "alpha"), params: {
          submission_windows: [ { week_number: 1, submissions_close_at: nil } ]
        }, as: :json
      assert_response :unprocessable_entity
      assert_equal nominal, @window.reload.submissions_close_at
    end

    params = { cohort_id: @cohort.id }
    payload = params.merge(content_block_id: first_block.id, text: "Exercise answer")

    travel_to adjusted - 1.second do
      get "/api/v1/lessons/#{@beta_mod.lessons.sole.id}", params: { cohort_id: @beta_cohort.id }, headers: auth(@student, "beta")
      assert_response :ok
      beta_window = response.parsed_body.dig("lesson", "submission_window")
      assert_equal nominal, Time.iso8601(beta_window.fetch("submissions_close_at"))
      assert_equal true, beta_window.fetch("submissions_closed")

      learner = auth(@student, "alpha")
      get "/api/v1/lessons/#{@lesson1.id}", params:, headers: learner
      assert_response :ok
      window = response.parsed_body.dig("lesson", "submission_window")
      assert_equal [ 1, false ], window.values_at("week_number", "submissions_closed")
      assert_equal adjusted, Time.iso8601(window.fetch("submissions_close_at"))

      get "/api/v1/dashboard", params:, headers: learner
      assert_response :ok
      assert_equal window, response.parsed_body.dig("dashboard", "modules", 0, "lessons", 0, "submission_window")
      assert_equal window, response.parsed_body.dig("dashboard", "student_today", "next_lesson", "submission_window")

      get "/api/v1/course_outline", params:, headers: learner
      assert_response :ok
      assert_equal window, response.parsed_body.dig("outline", "modules", 0, "groups", 0, "lessons", 0, "submission_window")

      get "/api/v1/cohorts/#{@cohort.id}", headers: auth(@admin, "alpha")
      assert_response :ok
      assert_equal nominal, Time.iso8601(response.parsed_body.dig("cohort", "modules", 0, "submission_windows", 0, "submissions_close_at"))
      assert_equal adjusted, SubmissionWindowStatus.for_week(cohort: @cohort, curriculum_module: @mod, week_number: 1)[:submissions_close_at]

      post "/api/v1/submissions", params: payload, headers: learner, as: :json
      assert_response :created
    end

    travel_to adjusted do
      learner = auth(@student, "alpha")
      get "/api/v1/lessons/#{@lesson1.id}", params:, headers: learner
      assert_response :ok
      assert_equal true, response.parsed_body.dig("lesson", "submission_window", "submissions_closed")
      post "/api/v1/submissions", params: payload, headers: learner, as: :json
      assert_response :forbidden
      assert_match(/Week 1.*closed/, response.body)
    end

    travel_to adjusted + 1.second do
      learner = auth(extended_student, "alpha")
      get "/api/v1/lessons/#{@lesson1.id}", params:, headers: learner
      assert_response :ok
      window = response.parsed_body.dig("lesson", "submission_window")
      assert_equal [ true, false ], window.values_at("extended", "submissions_closed")
      assert_equal extension, Time.iso8601(window.fetch("submissions_close_at"))
      post "/api/v1/submissions", params: payload, headers: learner, as: :json
      assert_response :created
    end
    assert_equal extension, extended_enrollment.learner_extensions.find_by!(lesson: @lesson1).submissions_close_at
  end

  test "the daily release tick claims the shifted lesson once on its published date" do
    @enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: false)
    @lesson1.update!(published: false)
    @lesson3.update!(published: false)
    travel_to Time.utc(2027, 3, 14, 16) do
      publish_batch(add: [ { skip_on: (LearningCalendar.today(school_id: @alpha.id) + 2).iso8601 } ])
    end
    scheduled = ScheduledTick::DAILY_UNLOCK_TASK
    deliveries = []
    capture_delivery = ->(enrollment:, lessons:, on:, **_options) do
      deliveries << [ enrollment.id, lessons.map(&:id), on ]
      true
    end
    NotificationEmailService.stub(:configured?, true) do
      NotificationEmailService.stub(:send_daily_unlock_for_enrollment, capture_delivery) do
        # Tuesday at 07:00 CDT is the nominal release, Wednesday is the published one.
        [ Time.utc(2027, 3, 16, 12), Time.utc(2027, 3, 17, 12), Time.utc(2027, 3, 17, 13) ].each do |at|
          travel_to(at) { assert ScheduledTick.new(now: at, tasks: [ scheduled ], dry_run: false).call }
        end
      end
    end

    assert_equal [ [ @enrollment.id, [ @lesson2.id ], Date.new(2027, 3, 17) ] ], deliveries
    assert_equal 1, ScheduledNotificationAttempt.where(key: DailyUnlockNotifications.claim_key(@enrollment.id, @lesson2.id)).count
  end

  test "published weekly close lookups stay batched across cohorts, learners, and authored weeks" do
    travel_to Time.utc(2027, 3, 14, 16) do
      publish_batch(add: [ { skip_on: (LearningCalendar.today(school_id: @alpha.id) + 1).iso8601 } ])
      small = [ @enrollment ]
      nominal = @window.submissions_close_at
      shifted = nominal + 1.day
      second_week = @mod.lessons.create!(title: "Later week", position: 3, release_day: 7)
      large = small + 3.times.map do |index|
        cohort = @curriculum.cohorts.create!(name: "Program #{index}", start_date: @cohort.start_date, school_id: @alpha.id)
        cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: 1, submissions_close_at: nominal)
        cohort.cohort_learning_date_adjustments.create!(school: @alpha,
          schedule_item_key: CohortLearningDateAdjustment.week_close_key(@mod.id, 1),
          nominal_value: nominal.iso8601, effective_value: shifted.iso8601)
        cohort.enrollments.create!(user: @student, status: :active)
      end

      query_sets = [ small, large ].map do |enrollments|
        fresh = Enrollment.where(id: enrollments.map(&:id)).to_a
        capture_queries do
          contexts = SubmissionWindowContext.for_all(fresh)
          contexts.each_value do |context|
            assert_equal shifted, context.close_at(@lesson1)
            assert_nil context.close_at(second_week)
          end
        end
      end
      query_sets.each do |queries|
        assert_equal 1, queries.count { |sql| sql.include?("cohort_learning_date_adjustments") }
      end
      assert_operator query_sets.last.size, :<=, query_sets.first.size
      assert_empty CohortLearningDateLookup.closes_for_cohort(@beta_cohort)
      assert_empty CohortLearningDateLookup.closes_for_cohort(@self_paced)

      # A retained close row does not apply after a delivery-mode change.
      @cohort.update!(course_delivery: "self_paced")
      assert_equal nominal, SubmissionWindowContext.new(@enrollment.reload).close_at(@lesson1)
      @cohort.update!(course_delivery: "guided", learner_pace_weeks: [ 3 ])
      @enrollment.reload.update!(starts_on: LearningCalendar.today(school_id: @alpha.id), first_opened_at: nil)
      @enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: true)
      second_week.update!(lesson_type: :project)
      second_week.content_blocks.create!(block_type: :exercise, title: "Final project", submission_type: :text_submission)
      LearnerPace.new(@enrollment.reload).choose!(weeks: 3, actor: @student)
      context = SubmissionWindowContext.new(@enrollment.reload)
      assert_nil context.close_at(@lesson1)
      assert_equal @enrollment.learning_plan.target_date.in_time_zone(@alpha.time_zone).end_of_day, context.close_at(second_week)
    end
  end

  private

  def publish_batch(**changes)
    post "/api/v1/learning_skip_dates/preview", headers: auth(@admin, "alpha"), params: changes, as: :json
    assert_response :ok
    preview = response.parsed_body
    patch "/api/v1/learning_skip_dates", headers: auth(@admin, "alpha"),
      params: changes.merge(fingerprint: preview.fetch("fingerprint"), cutoff_date: preview.fetch("cutoff_date"),
        confirm_conflicts: true, confirm_shortening: true), as: :json
    assert_response :ok
  end

  def auth(user, slug)
    token = "token_#{user.id}"
    ClerkAuth.define_singleton_method(:verify) do |raw_token|
      uid = raw_token.delete_prefix("token_").to_i
      u = User.find(uid)
      { "sub" => u.clerk_id, "email" => u.email }
    end
    headers = { "Authorization" => "Bearer #{token}" }
    headers["X-School-Slug"] = slug if slug
    headers
  end
end
