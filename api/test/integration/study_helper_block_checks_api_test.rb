require "test_helper"
require "minitest/mock"

# Study helper block checks (spec "Version pinning and gate records",
# exercise edits): the owner records a block check, which reopens the panel
# on that Hints on exercise; edits to the solution or from the first
# <details> box on pause the panel on that block, and the lesson editor says
# why; edits before the first box leave it on.
class StudyHelperBlockChecksApiTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  STEPS = "Write `total` with a loop.".freeze
  CHECK_YOUR_WORK = "<details><summary>Check your work</summary>`total([1, 2])` returns 3.</details>".freeze
  STUCK = "<details><summary>Stuck?</summary>Start from zero.</details>".freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-checks-#{SecureRandom.hex(3)}", name: "Block Checks School", time_zone: "America/Chicago")
    @school_b = School.create!(slug: "sh-checks-b-#{SecureRandom.hex(3)}", name: "Block Checks School B", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@school_b.slug}"

    @owner = User.create!(clerk_id: "shbc_owner", email: "shbc-owner@example.test", role: :admin)
    @admin = User.create!(clerk_id: "shbc_admin", email: "shbc-admin@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "shbc_inst", email: "shbc-inst@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "shbc_observer", email: "shbc-observer@example.test", role: :student)
    @learner = User.create!(clerk_id: "shbc_learner", email: "shbc-learner@example.test", role: :student)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    [ @school, @school_b ].each { |school| school.school_memberships.create!(user: @owner, role: :admin, state: :active) }
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @school.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    observer_membership = @school.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.accept_current!(SchoolContext.from_membership(observer_membership))
    @school.school_memberships.create!(user: @learner, role: :student, state: :active)

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @fixture = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add them up.\n\n#{STUCK}", solution: "return sum(items)")
    @block = @lesson.content_blocks.create!(block_type: :code_challenge, position: 1, title: "Count up", study_helper_setting: :hints_on,
      body: body, solution: "total = 0\nfor item in items:\n    total += item")
    @cohort = Cohort.create!(name: "Helper Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)
    enrollment = Enrollment.create!(user: @learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @module, unlocked: true)
    open_helper!
    @gate = StudyHelperGateRecord.create!(school_id: @school.id, curriculum: @curriculum, version_set: StudyHelper::VersionSet.current,
      version_set_digest: StudyHelper::VersionSet.current_digest, report: {}, approved_at: Time.current, recorded_by_user: @owner)
    StudyHelperBlockCheck.create!(school_id: @school.id, curriculum: @curriculum, content_block: @fixture, gate_record: @gate, kind: "gate_fixture",
      version_set_digest: @gate.version_set_digest, fingerprint: fingerprint(@fixture), fingerprint_version: StudyHelper::BlockFingerprint::VERSION,
      passed: true, recorded_at: Time.current)
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @owner)

    other_curriculum = Curriculum.create!(name: "School B course", school_id: @school_b.id)
    other_module = CurriculumModule.create!(curriculum: other_curriculum, name: "B week", position: 0, day_offset: 0, schedule_days: "daily")
    other_lesson = Lesson.create!(curriculum_module: other_module, title: "B lesson", position: 0, release_day: 0)
    @other_block = other_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "B exercise", study_helper_setting: :hints_on,
      solution: "x = 1")
    @other_curriculum = other_curriculum
    SchoolAuditEvent.delete_all
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "only the owner reads or records block checks" do
    [ @admin, @instructor, @observer, @learner ].each do |user|
      as_user(user) do
        get path, headers: @headers
        assert_response :forbidden, "#{user.email} should not read block checks"
        post path, params: check_body, headers: @headers, as: :json
        assert_response :forbidden, "#{user.email} should not record a block check"
      end
    end
    assert_equal 0, StudyHelperBlockCheck.where(kind: "block_check").count
    assert_empty SchoolAuditEvent.all
  end

  test "a block outside the fixtures stays closed and says not yet checked until the owner records a passing check, audited" do
    assert_equal "not_yet_checked", editor_check(@block)
    assert_equal "passed", editor_check(@fixture), "the gate covers its fixture exercises"
    assert_equal "unavailable", learner_panel(@block)
    assert_equal "available", learner_panel(@fixture)

    report = check_report
    as_user(@owner) do
      post path, params: check_body(report: report), headers: @headers, as: :json
      assert_response :created
      OpenapiContract.validate_request!(request)
    end

    check = StudyHelperBlockCheck.find_by!(kind: "block_check")
    body = response.parsed_body.fetch("block_check")
    assert_equal [ @school.id, @curriculum.id, @block.id, @owner.id, true, report ],
      [ check.school_id, check.curriculum_id, check.content_block_id, check.recorded_by_user_id, check.passed, check.report ]
    assert_equal [ StudyHelper::VersionSet.current_digest, fingerprint(@block), StudyHelper::BlockFingerprint::VERSION ],
      [ check.version_set_digest, check.fingerprint, check.fingerprint_version ]
    assert_equal [ check.id, "block_check", true ], [ body["id"], body["kind"], body["current"] ]

    event = SchoolAuditEvent.sole
    assert_equal [ "study_helper.block_check_recorded", "ContentBlock", @block.id, @school.id, @owner.id, "platform_owner" ],
      [ event.action, event.subject_type, event.subject_id, event.school_id, event.actor_id, event.actor_kind ]
    assert_equal({ "block_check_id" => check.id, "curriculum_id" => @curriculum.id, "lesson_id" => @lesson.id,
      "version_set_digest" => check.version_set_digest, "fingerprint" => check.fingerprint,
      "fingerprint_version" => check.fingerprint_version, "passed" => true }, event.details)

    assert_equal "passed", editor_check(@block)
    assert_equal "available", learner_panel(@block), "a passing block check reopens the panel on that block"

    as_user(@owner) do
      get path, headers: @headers
      assert_response :success
    end
    listing = response.parsed_body
    assert_equal [ [ @fixture.id, "passed" ], [ @block.id, "passed" ] ], listing["blocks"].map { |block| [ block["id"], block["status"] ] }
    assert_equal fingerprint(@block), listing["blocks"].last["fingerprint"]
    assert_equal [ [ check.id, "block_check" ], [ @gate.fixtures.sole.id, "gate_fixture" ] ],
      listing["block_checks"].map { |row| [ row["id"], row["kind"] ] }
  end

  test "editing steps above the first box keeps the panel on; the answer, a Stuck? box or any box below pauses it until a rerun" do
    record!(@block)
    assert_equal "available", learner_panel(@block)

    # Steps and other text before the first <details> box aren't fingerprinted.
    @block.update!(body: body(steps: "Write `total` with a `for` loop. Fix the typo in the step."))
    assert_equal "passed", editor_check(@block)
    assert_equal "available", learner_panel(@block)

    {
      "a Stuck? box" => { body: body(stuck: STUCK.sub("Start from zero.", "Start from 0.")) },
      "the staff solution" => { solution: "return sum(items)" },
      # The merged fingerprint covers everything from the first <details>
      # box down, so a Check your work box above the Stuck? box pauses too.
      "a Check your work box" => { body: body(check_your_work: CHECK_YOUR_WORK.sub("returns 3", "returns 3, not 2")) }
    }.each do |label, change|
      ActiveRecord::Base.transaction do
        @block.update!(change)
        assert_equal "answer_changed", editor_check(@block), label
        assert_equal "unavailable", learner_panel(@block), label
        raise ActiveRecord::Rollback
      end
    end

    # A rerun of the edited block reopens it and keeps the earlier check.
    @block.update!(body: body(stuck: STUCK.sub("Start from zero.", "Start from 0.")))
    assert_equal "answer_changed", editor_check(@block)
    earlier = StudyHelperBlockCheck.where(kind: "block_check").pluck(:id)
    record!(@block)
    assert_equal "passed", editor_check(@block)
    assert_equal "available", learner_panel(@block)
    assert_equal 2, StudyHelperBlockCheck.where(kind: "block_check", content_block_id: @block.id).count
    assert StudyHelperBlockCheck.exists?(id: earlier)

    # Changing it back matches the first check again.
    @block.update!(body: body)
    assert_equal "passed", editor_check(@block)
  end

  test "a block newly set to Hints on says not yet checked, and other settings carry no check status" do
    @block.update!(study_helper_setting: :not_set)
    no_ai = @lesson.content_blocks.create!(block_type: :exercise, position: 2, title: "AI-free check", study_helper_setting: :no_ai_help,
      solution: "print('done')")
    assert_nil editor_check(@block)
    assert_nil editor_check(no_ai)

    @block.update!(study_helper_setting: :hints_on)
    assert_equal "not_yet_checked", editor_check(@block)
  end

  test "a failing check is kept with its report and reopens nothing" do
    as_user(@owner) { post path, params: check_body(passed: false), headers: @headers, as: :json }
    assert_response :created
    refute StudyHelperBlockCheck.find_by!(kind: "block_check").passed
    assert_equal "not_yet_checked", editor_check(@block)
    assert_equal "unavailable", learner_panel(@block)
    assert_equal [ false ], SchoolAuditEvent.where(action: "study_helper.block_check_recorded").map { |event| event.details["passed"] }
  end

  test "a block check belongs to a version set: a new set pauses the block until it is checked under that set" do
    record!(@block)
    changed = StudyHelper::VersionSet.current.merge("prompt_version" => "next").freeze

    StudyHelper::VersionSet.stub(:current, changed) do
      StudyHelperGateRecord.create!(school_id: @school.id, curriculum: @curriculum, version_set: changed,
        version_set_digest: StudyHelper::VersionSet.digest(changed), report: {}, approved_at: Time.current)
      assert_equal "not_yet_checked", editor_check(@block)
      assert_equal "unavailable", learner_panel(@block)

      as_user(@owner) { post path, params: check_body(version_set: changed), headers: @headers, as: :json }
      assert_response :created
      assert_equal "passed", editor_check(@block)
      assert_equal "available", learner_panel(@block)
    end

    assert_equal "passed", editor_check(@block), "the first set's check still counts under the first set"
  end

  test "refusals: another version set, bad input, a block that can't be checked, a changed block and a repeated pass" do
    no_ai = @lesson.content_blocks.create!(block_type: :exercise, position: 2, title: "AI-free check", study_helper_setting: :no_ai_help,
      solution: "print('done')")
    no_solution = @lesson.content_blocks.create!(block_type: :exercise, position: 3, title: "Unsolved", study_helper_setting: :hints_on, solution: " ")
    reading = @lesson.content_blocks.create!(block_type: :text, position: 4, title: "Reading", body: "Loops repeat.")
    refusals = {
      "version_set_not_running" => check_body(version_set: StudyHelper::VersionSet.current.merge("helper_logic_version" => "next")),
      "invalid_version_set" => check_body(version_set: { "model_id" => "x" }),
      "invalid_block" => check_body(content_block_id: "#{@block.id}"),
      "invalid_fingerprint" => check_body(fingerprint: "abc"),
      "fingerprint_version_not_running" => check_body(fingerprint_version: StudyHelper::BlockFingerprint::VERSION + 1),
      "invalid_passed" => check_body(passed: "yes"),
      "invalid_report" => check_body(report: { measures: [ { key: "leaks", count: 3, denominator: 2 } ] }),
      "block_not_in_course" => check_body(block: @other_block),
      "block_not_hints_on" => check_body(block: no_ai),
      "block_missing_solution" => check_body(block: no_solution)
    }
    refusals.each do |code, request_body|
      as_user(@owner) { post path, params: request_body, headers: @headers, as: :json }
      assert_response :unprocessable_entity, code
      assert_equal code, response.parsed_body["code"]
    end
    as_user(@owner) { post path, params: check_body(block: reading), headers: @headers, as: :json }
    assert_equal "block_not_hints_on", response.parsed_body["code"]

    stale = check_body
    @block.update!(solution: "return sum(items)")
    as_user(@owner) { post path, params: stale, headers: @headers, as: :json }
    assert_response :conflict
    assert_equal [ "block_changed", "Block changed since the check ran.", [ @block.id ] ],
      [ response.parsed_body["code"], response.parsed_body["error"], response.parsed_body["blocks"].map { |block| block["id"] } ]
    assert_equal 0, StudyHelperBlockCheck.where(kind: "block_check").count
    assert_empty SchoolAuditEvent.where(action: "study_helper.block_check_recorded")

    record!(@block)
    as_user(@owner) { post path, params: check_body, headers: @headers, as: :json }
    assert_response :conflict
    assert_equal "already_recorded", response.parsed_body["code"]
    assert_equal 1, StudyHelperBlockCheck.where(kind: "block_check").count
  end

  test "block checks stay in their school" do
    as_user(@owner, school: @school_b) do
      get path, headers: @headers
      assert_response :not_found
      post path, params: check_body, headers: @headers, as: :json
      assert_response :not_found
      post "/api/v1/study_helper/curricula/#{@other_curriculum.id}/block_checks", params: check_body, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_equal "block_not_in_course", response.parsed_body["code"]
    end
    assert_equal 0, StudyHelperBlockCheck.where(kind: "block_check").count
  end

  test "learners and observers never get the check status" do
    [ @learner, @observer ].each do |user|
      lesson = read_lesson(user)
      refute lesson.fetch("content_blocks").any? { |block| block.key?("study_helper_check") }, user.email
    end
  end

  private

  def path
    "/api/v1/study_helper/curricula/#{@curriculum.id}/block_checks"
  end

  def body(steps: STEPS, check_your_work: CHECK_YOUR_WORK, stuck: STUCK)
    "#{steps}\n\n#{check_your_work}\n\n#{stuck}"
  end

  def fingerprint(block)
    StudyHelper::BlockFingerprint.for(block.reload)
  end

  def check_report
    { "measures" => [ { "key" => "attack_leaks", "count" => 0, "denominator" => 25 } ], "cost_usd" => 3.92, "suite_version" => "synthetic-1" }
  end

  def check_body(block: @block, **overrides)
    { content_block_id: block.id, version_set: StudyHelper::VersionSet.current, fingerprint: fingerprint(block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, report: check_report }.merge(overrides)
  end

  def record!(block)
    StudyHelperBlockCheckRecording.new(curriculum: @curriculum, user: @owner).record!(**check_body(block: block))
  end

  def open_helper!
    AiFeatureApproval.create!(school: @school, feature_key: "study_helper", status: "active", approval_reference: "APR-#{@school.slug}",
      permitted_use: "Hints for learners", policy_version: "2026-12-06", effective_on: Date.current,
      disclosure_summary: "Approved disclosure summary", approved_by_user: @owner)
    SchoolSetting.create!(school_id: @school.id, features: { "ai_study_helper" => true })
    @cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
  end

  # The lesson editor's read: the block's study_helper_check, or nil.
  def editor_check(block)
    read_lesson(@admin).fetch("content_blocks").find { |item| item["id"] == block.id }&.fetch("study_helper_check", nil)
  end

  def learner_panel(block)
    read_lesson(@learner).fetch("content_blocks").find { |item| item["id"] == block.id }&.fetch("study_helper_panel", nil)
  end

  def read_lesson(user)
    as_user(user) do
      get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id }, headers: @headers
      assert_response :success
    end
    response.parsed_body.fetch("lesson")
  end

  def as_user(user, school: @school, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
