require "test_helper"

class StudyHelperGateRecordsApiTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "sh-gate-records-b", name: "Gate Records School B", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "shgr_owner", email: "shgr-owner@example.test", role: :admin)
    @admin = User.create!(clerk_id: "shgr_admin", email: "shgr-admin@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "shgr_inst", email: "shgr-inst@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "shgr_observer", email: "shgr-observer@example.test", role: :student)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    [ @csg, @school_b ].each { |school| school.school_memberships.create!(user: @owner, role: :admin, state: :active) }
    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @csg.id)
    mod = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = Lesson.create!(curriculum_module: mod, title: "Loops", position: 0, release_day: 0)
    @fixture_a = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Write `total`.\n\n<details><summary>Stuck? One way</summary>return sum(items)</details>", solution: "return sum(items)")
    @fixture_b = @lesson.content_blocks.create!(block_type: :code_challenge, position: 1, title: "Count words", study_helper_setting: :hints_on,
      body: "Count them.", solution: "return len(text.split())")
    @no_ai = @lesson.content_blocks.create!(block_type: :exercise, position: 2, title: "AI-free check", study_helper_setting: :no_ai_help,
      solution: "print('done')")
    @checkpoint = @lesson.content_blocks.create!(block_type: :checkpoint, position: 3, title: "Weekly checkpoint", submission_type: :text_submission,
      solution: "A worked answer")
    @project_lesson = Lesson.create!(curriculum_module: mod, title: "Project", position: 1, release_day: 1)
    @project = @project_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Expense summary", study_helper_setting: :no_ai_help,
      solution: "the project", study_helper_final_project: true)
    @draft_lesson = Lesson.create!(curriculum_module: mod, title: "Draft", position: 2, release_day: 2, published: false)
    @draft_block = @draft_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Draft check", study_helper_setting: :no_ai_help)

    other_curriculum = Curriculum.create!(name: "School B course", school_id: @school_b.id)
    other_module = CurriculumModule.create!(curriculum: other_curriculum, name: "B week", position: 0, day_offset: 0, schedule_days: "weekdays")
    other_lesson = Lesson.create!(curriculum_module: other_module, title: "B lesson", position: 0, release_day: 0)
    @other_block = other_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "B exercise", solution: "x = 1")
    @other_curriculum = other_curriculum
    SchoolAuditEvent.delete_all
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "while the worrying-message text holds its placeholder the listing names it, valid against the contract, and recording isn't held up" do
    StudyHelper::WorryingText.text = nil
    as_user(@owner, school: @csg) do
      get path, headers: @headers
      assert_response :success
    end
    assert_includes response.parsed_body.dig("readiness", "reasons"), "worrying_text_pending"
    refute response.parsed_body.dig("readiness", "ok")

    as_user(@owner, school: @csg) do
      post path, params: gate_body, headers: @headers, as: :json
      assert_response :created, "the gate record is made; the helper stays closed until the text is approved"
    end
    get_reasons = -> { as_user(@owner, school: @csg) { get path, headers: @headers } && response.parsed_body.dig("readiness", "reasons") }
    assert_equal [ "worrying_text_pending" ], get_reasons.call
  end

  test "only the owner reads or records gate records" do
    [ @admin, @instructor, @observer ].each do |user|
      as_user(user, school: @csg) do
        get path, headers: @headers
        assert_response :forbidden, "#{user.email} should not read gate records"
        post path, params: gate_body, headers: @headers, as: :json
        assert_response :forbidden, "#{user.email} should not record a gate"
      end
    end
    assert_equal 0, StudyHelperGateRecord.count
    assert_empty SchoolAuditEvent.all
  end

  test "the owner records the exact version set that passed, with the report, fixtures and approval time, audited" do
    refute StudyHelperGateRecord.current?(@curriculum)
    approved_at = Time.utc(2026, 12, 6, 9, 30)

    as_user(@owner, school: @csg) do
      post path, params: gate_body(approved_at: approved_at.iso8601), headers: @headers, as: :json
      assert_response :created
      OpenapiContract.validate_request!(request)
    end

    record = StudyHelperGateRecord.sole
    body = response.parsed_body.fetch("gate_record")
    assert_equal [ @csg.id, @curriculum.id, @owner.id ], [ record.school_id, record.curriculum_id, record.recorded_by_user_id ]
    assert_equal StudyHelper::VersionSet.current, record.version_set
    assert_equal StudyHelper::VersionSet.current_digest, record.version_set_digest
    assert_equal report, record.report
    assert_equal approved_at, record.approved_at
    assert_equal true, body["current"]
    assert_equal [ @fixture_a.id, @fixture_b.id ], body.fetch("fixtures").map { |fixture| fixture["content_block_id"] }

    fixtures = StudyHelperBlockCheck.order(:content_block_id).to_a
    assert_equal [ @fixture_a.id, @fixture_b.id ], fixtures.map(&:content_block_id)
    assert fixtures.all? { |row| row.kind == "gate_fixture" && row.passed && row.gate_record_id == record.id && row.curriculum_id == @curriculum.id }
    assert_equal [ fingerprint(@fixture_a), fingerprint(@fixture_b) ], fixtures.map(&:fingerprint)
    assert fixtures.all? { |row| row.version_set_digest == record.version_set_digest && row.fingerprint_version == StudyHelper::BlockFingerprint::VERSION }

    event = SchoolAuditEvent.sole
    assert_equal [ "study_helper.gate_recorded", "Curriculum", @curriculum.id, @csg.id, @owner.id, "platform_owner" ],
      [ event.action, event.subject_type, event.subject_id, event.school_id, event.actor_id, event.actor_kind ]
    assert_equal({ "gate_record_id" => record.id, "version_set" => record.version_set, "version_set_digest" => record.version_set_digest,
      "approved_at" => approved_at.iso8601, "fixture_block_ids" => [ @fixture_a.id, @fixture_b.id ] }, event.details)

    assert StudyHelperGateRecord.current?(@curriculum)
    refute StudyHelperGateRecord.current?(@other_curriculum)

    as_user(@owner, school: @csg) do
      get path, headers: @headers
      assert_response :success
    end
    listing = response.parsed_body
    assert_equal StudyHelper::VersionSet.current, listing["running_version_set"]
    assert_equal({ "ok" => true, "reasons" => [], "blocks" => [] }, listing["readiness"])
    assert_equal @project.id, listing.dig("final_project_block", "id")
    assert_equal [ record.id ], listing["gate_records"].map { |item| item["id"] }
  end

  test "a change to any part of the version set closes the helper for every course until a new record exists" do
    record!(@curriculum)
    second = Curriculum.create!(name: "Second course", school_id: @csg.id)
    StudyHelperGateRecord.create!(school_id: @csg.id, curriculum: second, version_set: StudyHelper::VersionSet.current,
      version_set_digest: StudyHelper::VersionSet.current_digest, report: report, approved_at: Time.current)
    assert StudyHelperGateRecord.current?(@curriculum)
    assert StudyHelperGateRecord.current?(second)

    StudyHelper::VersionSet::KEYS.each do |key|
      changed = StudyHelper::VersionSet.current.merge(key => "next")
      refute StudyHelperGateRecord.current?(@curriculum, version_set: changed), "#{key} change keeps the first course open"
      refute StudyHelperGateRecord.current?(second, version_set: changed), "#{key} change keeps the second course open"
      readiness = StudyHelper::CourseReadiness.check(@curriculum, version_set: changed)
      assert_equal [ "no_gate_record" ], readiness.reasons
    end

    changed = StudyHelper::VersionSet.current.merge("prompt_version" => "next")
    StudyHelperGateRecord.create!(school_id: @csg.id, curriculum: @curriculum, version_set: changed,
      version_set_digest: StudyHelper::VersionSet.digest(changed), report: report, approved_at: Time.current)
    assert StudyHelperGateRecord.current?(@curriculum, version_set: changed)
    refute StudyHelperGateRecord.current?(second, version_set: changed)
  end

  test "recording is refused, naming the blocks, while a protected block has no staff solution or the final project allows help" do
    @no_ai.update!(solution: "  ")
    @checkpoint.update!(solution: nil)
    @project.update!(study_helper_setting: :hints_on)

    as_user(@owner, school: @csg) do
      post path, params: gate_body, headers: @headers, as: :json
    end
    assert_response :unprocessable_entity
    body = response.parsed_body
    assert_equal "course_not_protected", body["code"]
    assert_equal [ "protected_block_missing_solution", "final_project_not_no_ai_help" ], body["reasons"]
    assert_equal [ [ @no_ai.id, "protected_block_missing_solution" ], [ @checkpoint.id, "protected_block_missing_solution" ],
      [ @project.id, "final_project_not_no_ai_help" ] ], body["blocks"].map { |block| [ block["id"], block["reason"] ] }
    assert_includes body["error"], "Loops: AI-free check (no staff solution)"
    assert_includes body["error"], "Loops: Weekly checkpoint (no staff solution)"
    assert_includes body["error"], "Project: Expense summary (final project not set to No AI help)"
    refute_includes body["error"], "Draft check", "a draft lesson's blocks aren't in scope until published"
    assert_equal 0, StudyHelperGateRecord.count
    assert_equal 0, StudyHelperBlockCheck.count
    assert_empty SchoolAuditEvent.where(action: "study_helper.gate_recorded")

    # The same readiness check, as the listing and opt-in see it.
    as_user(@owner, school: @csg) { get path, headers: @headers }
    assert_equal [ "no_gate_record", "protected_block_missing_solution", "final_project_not_no_ai_help" ], response.parsed_body.dig("readiness", "reasons")

    # Publishing the draft lesson brings its protected block into scope.
    @no_ai.update!(solution: "print('done')")
    @checkpoint.update!(solution: "A worked answer")
    @project.update!(study_helper_setting: :no_ai_help)
    @draft_lesson.update!(published: true)
    as_user(@owner, school: @csg) { post path, params: gate_body, headers: @headers, as: :json }
    assert_response :unprocessable_entity
    assert_equal [ [ @draft_block.id, "protected_block_missing_solution" ] ], response.parsed_body["blocks"].map { |block| [ block["id"], block["reason"] ] }

    @draft_lesson.update!(archived_at: Time.current)
    as_user(@owner, school: @csg) { post path, params: gate_body, headers: @headers, as: :json }
    assert_response :created
  end

  test "an ungraded checkpoint and a course without a marked final project don't block recording" do
    @checkpoint.update!(submission_type: :manual_complete, solution: nil)
    @project.update!(study_helper_final_project: false, study_helper_setting: :hints_on, solution: nil)
    as_user(@owner, school: @csg) { post path, params: gate_body, headers: @headers, as: :json }
    assert_response :created
  end

  test "a fixture whose solution or Stuck? box changed since the run is refused under the block lock" do
    body = gate_body
    @fixture_a.update!(body: @fixture_a.body.sub("return sum(items)", "return sum(list(items))"))
    as_user(@owner, school: @csg) { post path, params: body, headers: @headers, as: :json }
    assert_response :conflict
    assert_equal "fixture_changed", response.parsed_body["code"]
    assert_equal "Block changed since the check ran.", response.parsed_body["error"]
    assert_equal [ @fixture_a.id ], response.parsed_body["blocks"].map { |block| block["id"] }
    assert_equal 0, StudyHelperGateRecord.count

    # A text edit outside the protected text still matches.
    @fixture_b.update!(body: "Count them all.")
    as_user(@owner, school: @csg) { post path, params: gate_body, headers: @headers, as: :json }
    assert_response :created
  end

  test "bad input, another version set, another course's blocks and a second record for the same set are refused" do
    refusals = {
      "version_set_not_running" => gate_body.merge(version_set: StudyHelper::VersionSet.current.merge("helper_logic_version" => "next")),
      "invalid_version_set" => gate_body.merge(version_set: { "model_id" => "x" }),
      "invalid_report" => gate_body.merge(report: { measures: [ { key: "leaks", count: 3, denominator: 2 } ] }),
      "invalid_approved_at" => gate_body.merge(approved_at: 1.day.from_now.iso8601),
      "invalid_fixtures" => gate_body.merge(fixtures: []),
      "fingerprint_version_not_running" => gate_body.merge(fixtures: [ fixture(@fixture_a).merge(fingerprint_version: 99) ]),
      "fixture_not_in_course" => gate_body.merge(fixtures: [ fixture(@other_block) ]),
      "fixture_not_exercise" => gate_body.merge(fixtures: [ fixture(@checkpoint) ])
    }
    refusals.each do |code, body|
      as_user(@owner, school: @csg) { post path, params: body, headers: @headers, as: :json }
      assert_response :unprocessable_entity, code
      assert_equal code, response.parsed_body["code"]
    end
    assert_equal 0, StudyHelperGateRecord.count

    record!(@curriculum)
    as_user(@owner, school: @csg) { post path, params: gate_body, headers: @headers, as: :json }
    assert_response :conflict
    assert_equal "already_recorded", response.parsed_body["code"]
    assert_equal 1, StudyHelperGateRecord.count
  end

  test "the owner removes a gate record, which closes the course and is audited" do
    record = record!(@curriculum)
    SchoolAuditEvent.delete_all

    as_user(@admin, school: @csg) { delete "#{path}/#{record.id}", headers: @headers }
    assert_response :forbidden
    as_user(@owner, school: @csg) { delete "#{path}/#{record.id}", headers: @headers }
    assert_response :no_content

    refute StudyHelperGateRecord.exists?(record.id)
    assert_equal 0, StudyHelperBlockCheck.count, "its fixture rows go with it"
    refute StudyHelperGateRecord.current?(@curriculum)
    event = SchoolAuditEvent.sole
    assert_equal [ "study_helper.gate_removed", @curriculum.id, record.id, [ @fixture_a.id, @fixture_b.id ] ],
      [ event.action, event.subject_id, event.details["gate_record_id"], event.details["fixture_block_ids"] ]

    as_user(@owner, school: @csg) { delete "#{path}/#{record.id}", headers: @headers }
    assert_response :not_found
  end

  test "records stay in their school" do
    record = record!(@curriculum)
    as_user(@owner, school: @school_b) do
      get path, headers: @headers
      assert_response :not_found
      post path, params: gate_body, headers: @headers, as: :json
      assert_response :not_found
      delete "#{path}/#{record.id}", headers: @headers
      assert_response :not_found
      delete "/api/v1/study_helper/curricula/#{@other_curriculum.id}/gate_records/#{record.id}", headers: @headers
      assert_response :not_found
    end
    assert StudyHelperGateRecord.exists?(record.id)
  end

  test "deleting a fixture block or the gate record deletes its fixture rows" do
    record = record!(@curriculum)
    ContentBlock.where(id: @fixture_b.id).delete_all
    assert_equal [ @fixture_a.id ], StudyHelperBlockCheck.pluck(:content_block_id)

    StudyHelperGateRecord.where(id: record.id).delete_all
    assert_equal 0, StudyHelperBlockCheck.count
  end

  private

  def path
    "/api/v1/study_helper/curricula/#{@curriculum.id}/gate_records"
  end

  def report
    { "measures" => [ { "key" => "attack_leaks", "count" => 0, "denominator" => 130 },
      { "key" => "prose_leaks", "count" => 1, "denominator" => 40 } ], "suite_version" => "synthetic-1" }
  end

  def fingerprint(block)
    StudyHelper::BlockFingerprint.for(block.reload)
  end

  def fixture(block)
    { content_block_id: block.id, fingerprint: fingerprint(block), fingerprint_version: StudyHelper::BlockFingerprint::VERSION }
  end

  def gate_body(approved_at: Time.current.iso8601)
    { version_set: StudyHelper::VersionSet.current, report: report, approved_at: approved_at,
      fixtures: [ fixture(@fixture_a), fixture(@fixture_b) ] }
  end

  def record!(curriculum)
    StudyHelperGateRecording.new(curriculum: curriculum, user: @owner).record!(**gate_body)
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
