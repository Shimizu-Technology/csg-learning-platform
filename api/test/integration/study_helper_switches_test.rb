require "test_helper"

class StudyHelperSwitchesTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "sh-switches-b", name: "Switches School B", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "shsw_owner", email: "shsw-owner@example.test", role: :admin)
    @admin = User.create!(clerk_id: "shsw_admin", email: "shsw-admin@example.test", role: :admin)
    @admin_b = User.create!(clerk_id: "shsw_admin_b", email: "shsw-admin-b@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "shsw_inst", email: "shsw-inst@example.test", role: :instructor)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    [ @csg, @school_b ].each { |school| school.school_memberships.create!(user: @owner, role: :admin, state: :active) }
    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @admin_b, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @csg.id)
    mod = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = Lesson.create!(curriculum_module: mod, title: "Loops", position: 0, release_day: 0)
    @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Write `total`.", solution: "return sum(items)")
    @no_ai = @lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "AI-free check", study_helper_setting: :no_ai_help,
      solution: "print('done')")
    @checkpoint = @lesson.content_blocks.create!(block_type: :checkpoint, position: 2, title: "Weekly checkpoint", submission_type: :text_submission,
      solution: "A worked answer")
    project_lesson = Lesson.create!(curriculum_module: mod, title: "Project", position: 1, release_day: 1)
    @project = project_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Expense summary", study_helper_setting: :no_ai_help,
      solution: "the project", study_helper_final_project: true)
    @cohort = Cohort.create!(name: "Helper Cohort", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @csg.id)

    curriculum_b = Curriculum.create!(name: "School B course", school_id: @school_b.id)
    @cohort_b = Cohort.create!(name: "School B Cohort", curriculum: curriculum_b, school_id: @school_b.id, start_date: Date.current, status: :active)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "the study helper's cohort opt-in gate is registered at boot" do
    assert Ai::CohortOptInGate.registered?("study_helper")
    assert Ai::CohortOptInGate.required_gate?("study_helper")

    error = assert_raises(Ai::CohortOptInGate::RejectedError) do
      Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @csg.id, actor: @admin)
    end
    assert_equal [ "no_gate_record" ], error.reasons
  end

  test "the helper is off by default and only the owner enables a school, after its own approval is recorded" do
    assert_equal false, FeatureSwitches.for_school_id(@csg.id)["ai_study_helper"]
    assert_equal StudyHelper::Switches::SCHOOL_NOT_APPROVED, StudyHelper::Switches.closed_reason(@cohort)

    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_match(/active approval for study_helper/, response.parsed_body["error"])
    end

    # Another school's approval doesn't count for this one.
    create_approval(@school_b)
    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :unprocessable_entity
    end

    create_approval(@csg)
    [ @admin, @instructor ].each do |user|
      as_user(user, school: @csg) do
        patch "/api/v1/feature_settings", params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
        assert_response :forbidden, "#{user.email} should not enable the school"
      end
    end
    assert_equal false, FeatureSwitches.for_school_id(@csg.id)["ai_study_helper"]
    assert_empty school_changes(@csg)

    as_user(@owner, school: @csg) do
      patch "/api/v1/feature_settings", params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_study_helper")
    end
    assert_equal true, FeatureSwitches.for_school_id(@csg.id)["ai_study_helper"]
    assert_equal StudyHelper::Switches::COHORT_NOT_OPTED_IN, StudyHelper::Switches.closed_reason(@cohort)

    change = school_changes(@csg).sole
    assert_equal @owner, change.actor
    assert_not_equal true, change.before.dig("features", "ai_study_helper")
    assert_equal true, change.after.dig("features", "ai_study_helper")

    # A school admin can turn it off.
    as_user(@admin, school: @csg) do
      patch "/api/v1/feature_settings", params: { features: { ai_study_helper: false } }, headers: @headers, as: :json
      assert_response :success
    end
    assert_equal false, FeatureSwitches.for_school_id(@csg.id)["ai_study_helper"]
    assert_equal [ @owner, @admin ], school_changes(@csg).map(&:actor)
  end

  test "after the owner enables the school, the owner or a school admin opts a ready cohort in or out, audited" do
    create_approval(@csg)
    record_gate!

    # Before the school is enabled, opt-in is refused.
    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_match(/Turn on ai_study_helper for the school/, response.parsed_body["error"])
    end
    assert_empty cohort_changes

    enable_school!(@csg)

    as_user(@instructor, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :forbidden
    end

    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "ai_study_helper")
    end
    assert StudyHelper::Switches.open?(@cohort.reload)

    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: false } }, headers: @headers, as: :json
      assert_response :success
    end
    assert_equal StudyHelper::Switches::COHORT_NOT_OPTED_IN, StudyHelper::Switches.closed_reason(@cohort.reload)

    as_user(@owner, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :success
    end
    assert StudyHelper::Switches.open?(@cohort.reload)

    changes = cohort_changes
    assert_equal [ @admin, @admin, @owner ], changes.map(&:actor)
    assert_equal [ [ nil, true ], [ true, false ], [ false, true ] ],
      changes.map { |change| [ change.before.dig("overrides", "ai_study_helper"), change.after.dig("overrides", "ai_study_helper") ] }

    as_user(@admin, school: @csg) do
      get "/api/v1/feature_settings/changes", params: { cohort_id: @cohort.id }, headers: @headers
      assert_response :success
      diffs = response.parsed_body["changes"].map { |row| row["diff"] }
      assert_equal 3, diffs.size
      assert(diffs.all? { |diff| diff.any? { |item| item["key"] == "ai_study_helper" } })
    end
  end

  test "opt-in is refused without a gate record for the running version set" do
    create_approval(@csg)
    enable_school!(@csg)
    stale_set = StudyHelper::VersionSet.current.merge("helper_logic_version" => "0")
    record_gate!(version_set: stale_set)

    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      body = response.parsed_body
      assert_equal [ "no_gate_record" ], body["reasons"]
      assert_equal [], body["blocks"]
      assert_match(/no gate record for the running version set/, body["error"])
    end
    assert_refused_without_change

    record_gate!
    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :success
    end
  end

  test "opt-in is refused while the worrying-message text holds its crisis-line placeholder" do
    create_approval(@csg)
    enable_school!(@csg)
    record_gate!
    StudyHelper::WorryingText.text = nil

    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_equal [ "worrying_text_pending" ], response.parsed_body["reasons"]
      assert_match(/worrying-message text still needs its approved crisis line/, response.parsed_body["error"])
    end
    assert_refused_without_change
  end

  test "opt-in is refused, naming the blocks, while a protected block has no staff solution or the final project isn't No AI help" do
    create_approval(@csg)
    enable_school!(@csg)
    record_gate!
    @no_ai.update!(solution: "  ")
    @checkpoint.update!(solution: nil)
    @project.update!(study_helper_setting: :hints_on)

    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      body = response.parsed_body
      assert_equal %w[protected_block_missing_solution final_project_not_no_ai_help], body["reasons"]
      assert_equal [
        [ @no_ai.id, "AI-free check", "Loops", "protected_block_missing_solution" ],
        [ @checkpoint.id, "Weekly checkpoint", "Loops", "protected_block_missing_solution" ],
        [ @project.id, "Expense summary", "Project", "final_project_not_no_ai_help" ]
      ], body["blocks"].map { |block| block.values_at("id", "title", "lesson_title", "reason") }
      assert_match(/Loops: AI-free check \(no staff solution\)/, body["error"])
      assert_match(/Project: Expense summary \(final project not set to No AI help\)/, body["error"])
    end
    assert_refused_without_change

    @project.update!(study_helper_setting: :no_ai_help)
    as_user(@owner, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_equal %w[protected_block_missing_solution], response.parsed_body["reasons"]
      assert_equal [ @no_ai.id, @checkpoint.id ], response.parsed_body["blocks"].map { |block| block["id"] }
    end

    @no_ai.update!(solution: "print('done')")
    @checkpoint.update!(solution: "A worked answer")
    as_user(@owner, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :success
    end
  end

  test "a school without its own active approval stays closed even with every other switch on" do
    create_approval(@csg)
    enable_school!(@csg)
    record_gate!
    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :success
    end
    assert StudyHelper::Switches.open?(@cohort.reload)

    # The approval lapses without the switch being turned off.
    AiFeatureApproval.for_school_feature(@csg.id, "study_helper").update_all(status: "revoked", revoked_at: Time.current)
    assert FeatureSwitches.enabled?(:ai_study_helper, cohort: @cohort, school: FeatureSwitches.for_school_id(@csg.id))
    assert_equal StudyHelper::Switches::SCHOOL_NOT_APPROVED, StudyHelper::Switches.closed_reason(@cohort)

    # School B has both switches on in storage but only CSG has an approval.
    create_approval(@csg)
    SchoolSetting.create_or_find_by!(school_id: @school_b.id).update!(features: { "ai_study_helper" => true })
    @cohort_b.update!(settings: { "features" => { "ai_study_helper" => true } })
    assert FeatureSwitches.enabled?(:ai_study_helper, cohort: @cohort_b, school: FeatureSwitches.for_school_id(@school_b.id))
    assert_equal StudyHelper::Switches::SCHOOL_NOT_APPROVED, StudyHelper::Switches.closed_reason(@cohort_b)
    assert StudyHelper::Switches.open?(@cohort)
  end

  test "cloning an opted-in cohort doesn't copy its opt-in" do
    opt_in_ready_cohort!

    [ false, true ].each do |with_curriculum|
      as_user(@admin, school: @csg) do
        post "/api/v1/cohorts/#{@cohort.id}/clone", headers: @headers, as: :json,
          params: { name: "Helper clone #{with_curriculum}", client_request_id: "sh-clone-#{with_curriculum}", start_date: (Date.current + 30).iso8601, clone_curriculum: with_curriculum }
        assert_response :created
      end
      copy = Cohort.find(response.parsed_body.fetch("clone").fetch("id"))
      assert_nil copy.settings.to_h.dig("features", "ai_study_helper")
      assert_equal StudyHelper::Switches::COHORT_NOT_OPTED_IN, StudyHelper::Switches.closed_reason(copy)
      assert_empty FeatureSwitchChange.where(cohort_id: copy.id)
    end
    assert StudyHelper::Switches.open?(@cohort.reload)
  end

  test "an opted-in cohort can't move to a course that fails the opt-in gate" do
    opt_in_ready_cohort!
    other = Curriculum.create!(name: "Ungated course", school_id: @csg.id)

    as_user(@admin, school: @csg) do
      patch "/api/v1/cohorts/#{@cohort.id}", params: { curriculum_id: other.id }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert(response.parsed_body["errors"].any? { |message| message.include?("opted in to the study helper") })
    end
    assert_equal @curriculum.id, @cohort.reload.curriculum_id

    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: false } }, headers: @headers, as: :json
      assert_response :success
      patch "/api/v1/cohorts/#{@cohort.id}", params: { curriculum_id: other.id }, headers: @headers, as: :json
      assert_response :success
    end
    assert_equal other.id, @cohort.reload.curriculum_id
  end

  private

  def opt_in_ready_cohort!
    create_approval(@csg)
    record_gate!
    enable_school!(@csg)
    as_user(@admin, school: @csg) do
      patch cohort_path, params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :success
    end
    assert StudyHelper::Switches.open?(@cohort.reload)
  end

  def cohort_path
    "/api/v1/cohorts/#{@cohort.id}/feature_settings"
  end

  def assert_refused_without_change
    assert_nil @cohort.reload.settings.to_h.dig("features", "ai_study_helper")
    assert_empty cohort_changes
    assert_equal StudyHelper::Switches::COHORT_NOT_OPTED_IN, StudyHelper::Switches.closed_reason(@cohort)
  end

  def school_changes(school)
    FeatureSwitchChange.where(school_id: school.id, cohort_id: nil).order(:id).to_a
  end

  def cohort_changes
    FeatureSwitchChange.where(cohort_id: @cohort.id).order(:id).to_a
  end

  def enable_school!(school)
    as_user(@owner, school: school) do
      patch "/api/v1/feature_settings", params: { features: { ai_study_helper: true } }, headers: @headers, as: :json
      assert_response :success
    end
  end

  def record_gate!(version_set: StudyHelper::VersionSet.current)
    StudyHelperGateRecord.create!(school: @csg, curriculum: @curriculum, version_set: version_set,
      version_set_digest: StudyHelper::VersionSet.digest(version_set), report: {}, approved_at: Time.current, recorded_by_user: @owner)
  end

  def create_approval(school)
    AiFeatureApproval.create!(
      school: school,
      feature_key: "study_helper",
      status: "active",
      approval_reference: "APR-#{school.slug}-study-helper",
      permitted_use: "Hints for learners",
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
