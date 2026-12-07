require "test_helper"
require "minitest/mock"

# StudyHelper::Availability: every condition in the spec's "Where the panel
# appears", alone and combined, the zero provider calls in each closed case,
# the rechecks at dispatch and serve, and the lesson page's panel state.
class StudyHelperAvailabilityTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS ANTHROPIC_API_KEY].freeze
  A = StudyHelper::Availability
  CourseReadiness = StudyHelper::CourseReadiness
  CourseProtection = StudyHelper::CourseProtection
  Switches = StudyHelper::Switches

  # Scripts the provider reply after the real client's preflight, and counts
  # what would have been sent.
  class ScriptedClient
    attr_reader :sends

    def initialize
      @real = Ai::AnthropicClient.new(api_key: "test-prod-key")
      @sends = 0
    end

    def preflight_check(**args) = @real.preflight_check(**args)

    def create_message(**)
      @sends += 1
      Ai::AnthropicClient::Response.new(
        status: :ok, error_code: nil, http_status: 200, provider_request_id: "req_#{SecureRandom.hex(4)}",
        model_id: Ai::AnthropicClient::MODEL_ID, content_text: { reply: "What does your loop print?", worrying: false, answer_request: false }.to_json,
        usage: { input_tokens: 1_000, output_tokens: 100 }, ambiguous: false, estimated_input_tokens: nil,
        serialized_bytesize: nil, prompt_version: nil, teaching_guide_version: nil
      )
    end
  end

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-avail-#{SecureRandom.hex(3)}", name: "Availability School", time_zone: "America/Chicago")
    @school_b = School.create!(slug: "sh-avail-b-#{SecureRandom.hex(3)}", name: "Availability School B", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@school_b.slug}"

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Write `total`.\n\n<details><summary>Stuck?</summary>Start from zero.</details>", solution: "return sum(items)")
    @no_ai = @lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "AI-free check", study_helper_setting: :no_ai_help,
      solution: "print('done')")
    @checkpoint = @lesson.content_blocks.create!(block_type: :checkpoint, position: 2, title: "Weekly checkpoint", submission_type: :text_submission,
      solution: "A worked answer")
    @reading = @lesson.content_blocks.create!(block_type: :text, position: 3, title: "Reading", body: "Loops repeat.")
    project_lesson = Lesson.create!(curriculum_module: @module, title: "Project", position: 1, release_day: 0)
    @project = project_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Expense summary", study_helper_setting: :no_ai_help,
      solution: "the project", study_helper_final_project: true)
    @cohort = Cohort.create!(name: "Helper Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)

    @learner = User.create!(clerk_id: "shav_learner_#{SecureRandom.hex(3)}", email: "shav-learner-#{SecureRandom.hex(3)}@example.test", role: :student)
    @membership = @school.school_memberships.create!(user: @learner, role: :student, state: :active)
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)
    @owner = User.create!(clerk_id: "shav_owner_#{SecureRandom.hex(3)}", email: "shav-owner-#{SecureRandom.hex(3)}@example.test", role: :admin)

    open_helper!(@school, @cohort)
    @gate = record_gate!(@curriculum)
    @check = block_check!(@block)
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "available when every condition holds, and only on the Hints on exercise" do
    assert_available

    results = A.check_lesson(user: @learner, context: context, cohort: @cohort, blocks: [ @block, @no_ai, @checkpoint, @reading ])
    assert_equal({ @block.id => nil, @no_ai.id => A::NOT_HINTS_ON, @checkpoint.id => A::NOT_EXERCISE, @reading.id => A::NOT_EXERCISE },
      results.transform_values(&:reason))
  end

  test "each condition alone closes the helper, and the closed check makes zero provider calls" do
    closed_cases.each do |label, expected, arrange|
      ActiveRecord::Base.transaction do
        subject = arrange.call || subject_for
        assert_equal expected, subject.check.reason, label
        error = assert_raises(A::Unavailable, label) { subject.require!(point: :request) }
        assert_equal [ expected, :request ], [ error.reason, error.point ], label
        assert_no_provider_call(subject, label)
        raise ActiveRecord::Rollback
      end
    end
    assert_available
  end

  test "a changed version set closes the helper until the course and the block are rechecked under it" do
    changed = StudyHelper::VersionSet.current.merge("helper_logic_version" => "#{StudyHelper::VersionSet::HELPER_LOGIC_VERSION}-changed")
    StudyHelper::VersionSet.stub(:current, changed.freeze) do
      assert_reason CourseReadiness::NO_GATE_RECORD

      record_gate!(@curriculum, version_set: changed)
      assert_reason A::NO_BLOCK_CHECK, "a non-fixture Hints on block needs its own check under the new set"

      block_check!(@block, version_set: changed)
      assert_available
    end
  end

  test "a passing check counts only for the block's current fingerprint, running fingerprint version and version set" do
    @check.update!(passed: false)
    assert_reason A::NO_BLOCK_CHECK

    @check.update!(passed: true, fingerprint_version: StudyHelper::BlockFingerprint::VERSION - 1)
    assert_reason A::NO_BLOCK_CHECK

    @check.update!(fingerprint_version: StudyHelper::BlockFingerprint::VERSION)
    assert_available

    # Instructions before the first Stuck? box aren't fingerprinted.
    @block.update!(body: "Write `total` with a loop.\n\n<details><summary>Stuck?</summary>Start from zero.</details>")
    assert_available

    @block.update!(body: "Write `total` with a loop.\n\n<details><summary>Stuck?</summary>Start from one.</details>")
    assert_reason A::BLOCK_CHANGED
    @block.update!(body: "Write `total` with a loop.\n\n<details><summary>Stuck?</summary>Start from zero.</details>", solution: "return sum(items) + 0")
    assert_reason A::BLOCK_CHANGED

    # A check of the new fingerprint reopens it, and the gate's fixture rows count the same way.
    StudyHelperBlockCheck.create!(school: @school, curriculum: @curriculum, content_block: @block, gate_record: @gate, kind: "gate_fixture",
      version_set_digest: @gate.version_set_digest, fingerprint: StudyHelper::BlockFingerprint.for(@block.reload),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: Time.current)
    assert_available
  end

  test "a check carried over by a cohort copy closes the copied block once its fingerprint no longer matches" do
    # What "Make a copy for this cohort" leaves: the course copied with its
    # gate record and block checks, the learner reading the copy.
    copy = Curriculum.create!(name: "Copy for this cohort", school_id: @school.id)
    copy_module = CurriculumModule.create!(curriculum: copy, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    copy_lesson = Lesson.create!(curriculum_module: copy_module, title: "Loops", position: 0, release_day: 0)
    copied = copy_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: @block.title, study_helper_setting: :hints_on,
      body: @block.body, solution: @block.solution)
    copy_lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Expense summary", study_helper_setting: :no_ai_help,
      solution: "the project", study_helper_final_project: true)
    record_gate!(copy)
    StudyHelperBlockCheck.create!(@check.attributes.except("id").merge("curriculum_id" => copy.id, "content_block_id" => copied.id))
    copy_cohort = Cohort.create!(name: "Copied Cohort", curriculum: copy, school_id: @school.id, start_date: Date.current - 7, status: :active)
    copy_cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
    enrollment = Enrollment.create!(user: @learner, cohort: copy_cohort, status: :active, joined_at: 1.day.ago)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: copy_module, unlocked: true)

    assert_available subject_for(cohort: copy_cohort, block: copied)
    assert_equal A::BLOCK_NOT_IN_COURSE, subject_for(cohort: copy_cohort, block: @block).check.reason

    # The copy rewrote a link inside a Stuck? box.
    copied.update!(body: copied.body.sub("Start from zero.", "Start from zero. See [the guide](/lessons/#{copy_lesson.id})."))
    assert_equal A::BLOCK_CHANGED, subject_for(cohort: copy_cohort, block: copied).check.reason
  end

  test "a self-paced learner past their support end date keeps the helper while access is active" do
    @cohort.update_columns(course_delivery: "self_paced")
    @enrollment.update_columns(support_expires_at: 1.day.ago, access_expires_at: 11.months.from_now)
    assert_not @enrollment.reload.instructor_support_active?
    assert_available

    @enrollment.update_columns(access_expires_at: 1.minute.ago)
    assert_reason A::ENROLLMENT_CLOSED
  end

  test "readiness: adult and 13-17 with the family notified open it, and clearing it closes it" do
    assert_available
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "minor_family_notified",
      family_notified_on: Date.current, actor: @owner)
    assert_available

    StudyHelperReadiness.clear!(school_id: @school.id, user_id: @learner.id, actor: @owner)
    assert_reason A::NOT_READY
  end

  test "a study helper exclusion closes it and a grading exclusion doesn't" do
    exclude!("grading")
    assert_available

    exclusion = exclude!("study_helper")
    assert_reason A::EXCLUDED

    exclusion.update!(active: false, cleared_at: Time.current)
    assert_available
  end

  test "a course protection problem after opt-in closes every block of the course until it's fixed" do
    @no_ai.update!(solution: " ")
    assert_reason CourseProtection::MISSING_SOLUTION
    @no_ai.update!(solution: "print('done')")
    assert_available

    @project.update!(study_helper_setting: :hints_on)
    assert_reason CourseProtection::FINAL_PROJECT
    @project.update!(study_helper_setting: :no_ai_help)

    @checkpoint.update!(solution: nil)
    assert_reason CourseProtection::MISSING_SOLUTION
    @checkpoint.update!(solution: "A worked answer")

    # A draft lesson's protected blocks count once it's published.
    draft = Lesson.create!(curriculum_module: @module, title: "Draft", position: 2, release_day: 0, published: false)
    draft.content_blocks.create!(block_type: :exercise, position: 0, title: "Unfinished AI-free check", study_helper_setting: :no_ai_help)
    assert_available
    draft.update!(published: true)
    assert_reason CourseProtection::MISSING_SOLUTION
  end

  test "several closed conditions report the first, and each fix moves to the next" do
    StudyHelperReadiness.clear!(school_id: @school.id, user_id: @learner.id, actor: @owner)
    exclusion = exclude!("study_helper")
    @block.update!(solution: "return sum(items) * 1")
    @no_ai.update!(solution: "")

    assert_reason A::NOT_READY
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    assert_reason A::EXCLUDED
    exclusion.update!(active: false, cleared_at: Time.current)
    assert_reason A::BLOCK_CHANGED
    block_check!(@block.reload)
    assert_reason CourseProtection::MISSING_SOLUTION
    @no_ai.update!(solution: "print('done')")
    assert_available
  end

  test "dispatch reruns the check: access lost after the turn starts makes zero provider calls" do
    client = ScriptedClient.new
    subject = subject_for
    subject.require!(point: :request)

    turn_id = SecureRandom.uuid
    claim_one, = reserve!(turn_id).claims
    @enrollment.update_columns(status: Enrollment.statuses.fetch("paused"))
    refused = call_provider(claim_one, subject, client)

    assert_equal [ :authorization_refused, :permission_revoked ], [ refused.status, refused.error_code ]
    assert_equal "released_unsent", refused.claim.status
    assert_equal 0, client.sends

    @enrollment.update_columns(status: Enrollment.statuses.fetch("active"))
    claim, = reserve!(SecureRandom.uuid).claims
    assert call_provider(claim, subject, client).settled?
    assert_equal 1, client.sends
  end

  test "serve reruns the check: a gate record removed after the call refuses the reply" do
    subject = subject_for
    subject.require!(point: :dispatch)
    @gate.destroy!

    error = assert_raises(A::Unavailable) { subject.require!(point: :serve) }
    assert_equal [ CourseReadiness::NO_GATE_RECORD, :serve ], [ error.reason, error.point ]
    assert_raises(ArgumentError) { subject.require!(point: :later) }
  end

  test "every check reads the switches past the request's school setting cache" do
    [
      [ "school switch off", Switches::SCHOOL_NOT_ENABLED, -> { SchoolSetting.find_by!(school_id: @school.id).update!(features: { "ai_study_helper" => false }) } ],
      [ "school approval revoked", Switches::SCHOOL_NOT_APPROVED, -> { AiFeatureApproval.where(school_id: @school.id).update_all(status: "revoked", revoked_at: Time.current) } ],
      [ "cohort opted out", Switches::COHORT_NOT_OPTED_IN, -> { Cohort.find(@cohort.id).update!(settings: { "features" => { "ai_study_helper" => false } }) } ]
    ].each do |label, expected, change|
      ActiveRecord::Base.transaction do
        within_request_caches do
          subject = subject_for
          assert_available subject
          assert Switches.open?(@cohort, fresh: true), label
          change.call

          assert_equal expected, subject.check.reason, label
          assert_raises(A::Unavailable, label) { subject.require!(point: :serve) }
          assert_equal expected, Switches.closed_reason(@cohort, fresh: true), label
        end
        raise ActiveRecord::Rollback
      end
    end
  end

  test "every check reads the database past the query cache" do
    # Written on the raw connection, as another process would, so Active
    # Record doesn't clear its query cache.
    [
      [ "school switch off", Switches::SCHOOL_NOT_ENABLED,
        "UPDATE school_settings SET features = '{\"ai_study_helper\": false}' WHERE school_id = #{@school.id}" ],
      [ "school approval revoked", Switches::SCHOOL_NOT_APPROVED,
        "UPDATE ai_feature_approvals SET status = 'revoked', revoked_at = now() WHERE school_id = #{@school.id}" ],
      [ "cohort opted out", Switches::COHORT_NOT_OPTED_IN, "UPDATE cohorts SET settings = '{}' WHERE id = #{@cohort.id}" ],
      [ "enrollment paused", A::ENROLLMENT_CLOSED,
        "UPDATE enrollments SET status = #{Enrollment.statuses.fetch("paused")} WHERE id = #{@enrollment.id}" ]
    ].each do |label, expected, sql|
      ActiveRecord::Base.transaction do
        within_request_caches do
          ActiveRecord::Base.cache do
            subject = subject_for
            assert_available subject
            ActiveRecord::Base.lease_connection.raw_connection.exec(sql)

            assert_equal expected, subject.check.reason, label
            assert_raises(A::Unavailable, label) { subject.require!(point: :dispatch) }
          end
        end
        raise ActiveRecord::Rollback
      end
    end
  end

  test "the lesson page shows the panel state on a learner's exercise blocks and never says why" do
    lesson_json = read_lesson(@learner)
    assert_equal({ @block.id => "available", @no_ai.id => "unavailable" }, panels(lesson_json))
    assert_not_includes response.body, "not_hints_on"

    StudyHelperReadiness.clear!(school_id: @school.id, user_id: @learner.id, actor: @owner)
    assert_equal({ @block.id => "unavailable", @no_ai.id => "unavailable" }, panels(read_lesson(@learner)))
    assert_not_includes response.body, A::NOT_READY

    # Not on for the cohort: no panel area at all.
    @cohort.update!(settings: { "features" => { "ai_study_helper" => false } })
    assert_empty panels(read_lesson(@learner))
  end

  test "observers and staff get no panel state" do
    observer = User.create!(clerk_id: "shav_observer_#{SecureRandom.hex(3)}", email: "shav-observer-#{SecureRandom.hex(3)}@example.test", role: :student)
    observer_membership = @school.school_memberships.create!(user: observer, role: :observer, state: :active)
    ObserverAcknowledgement.accept_current!(SchoolContext.from_membership(observer_membership))
    instructor = User.create!(clerk_id: "shav_inst_#{SecureRandom.hex(3)}", email: "shav-inst-#{SecureRandom.hex(3)}@example.test", role: :instructor)
    @school.school_memberships.create!(user: instructor, role: :instructor, state: :active)
    CohortInstructorAssignment.create!(user: instructor, cohort: @cohort, school_id: @school.id)

    [ observer, instructor ].each do |user|
      assert_empty panels(read_lesson(user)), user.email
    end
  end

  private

  def closed_cases
    [
      [ "school approval revoked", Switches::SCHOOL_NOT_APPROVED, -> { AiFeatureApproval.where(school_id: @school.id).update_all(status: "revoked", revoked_at: Time.current); nil } ],
      [ "school switch off", Switches::SCHOOL_NOT_ENABLED, -> { SchoolSetting.find_by!(school_id: @school.id).update!(features: { "ai_study_helper" => false }); nil } ],
      [ "cohort not opted in", Switches::COHORT_NOT_OPTED_IN, -> { @cohort.update!(settings: {}); nil } ],
      [ "no gate record", CourseReadiness::NO_GATE_RECORD, -> { @gate.destroy!; nil } ],
      [ "observer", A::OBSERVER, -> { @membership.update!(role: :observer); nil } ],
      [ "staff", A::NOT_LEARNER, -> { @membership.update!(role: :instructor); nil } ],
      [ "membership revoked after sign-in", A::OTHER_SCHOOL, -> { subject_for.tap { @membership.update!(state: :revoked) } } ],
      [ "archived learner", A::NO_SCHOOL_CONTEXT, -> { subject_for.tap { @learner.update_columns(archived_at: Time.current) } } ],
      [ "no school context", A::NO_SCHOOL_CONTEXT, -> { A::Subject.new(user: @learner, context: nil, cohort: @cohort, block: @block) } ],
      [ "another school's cohort with every switch on", A::OTHER_SCHOOL, -> { subject_for(cohort: other_school_cohort) } ],
      [ "signed in at another school", A::OTHER_SCHOOL, -> { subject_for(context: other_school_context) } ],
      [ "another cohort of the same course", A::NOT_ENROLLED, -> { subject_for(cohort: other_cohort) } ],
      [ "a block from another course", A::BLOCK_NOT_IN_COURSE, -> { subject_for(block: other_course_block) } ],
      [ "a missing block", A::BLOCK_NOT_IN_COURSE, -> { subject_for(block: nil) } ],
      [ "paused enrollment", A::ENROLLMENT_CLOSED, -> { set_status!("paused") } ],
      [ "completed enrollment", A::ENROLLMENT_CLOSED, -> { set_status!("completed") } ],
      [ "dropped enrollment", A::ENROLLMENT_CLOSED, -> { set_status!("dropped") } ],
      [ "access expired", A::ENROLLMENT_CLOSED, -> { @enrollment.update_columns(access_expires_at: 1.minute.ago); nil } ],
      [ "unreleased lesson", A::LESSON_NOT_READABLE, -> { @lesson.update!(release_day: 60); nil } ],
      [ "module not assigned", A::LESSON_NOT_READABLE, -> { ModuleAssignment.where(enrollment_id: @enrollment.id).delete_all; nil } ],
      [ "no readiness", A::NOT_READY, -> { StudyHelperReadiness.where(user_id: @learner.id).delete_all; nil } ],
      [ "study helper exclusion", A::EXCLUDED, -> { exclude!("study_helper"); nil } ],
      [ "graded submission checkpoint", A::NOT_EXERCISE, -> { subject_for(block: @checkpoint) } ],
      [ "checkpoint with a knowledge check", A::NOT_EXERCISE, -> { subject_for(block: knowledge_check_block) } ],
      [ "reading block", A::NOT_EXERCISE, -> { subject_for(block: @reading) } ],
      [ "block Not set", A::NOT_HINTS_ON, -> { @block.update!(study_helper_setting: :not_set); nil } ],
      [ "block No AI help", A::NOT_HINTS_ON, -> { subject_for(block: @no_ai) } ],
      [ "no staff solution", A::MISSING_SOLUTION, -> { @block.update!(solution: "  "); nil } ],
      [ "answer changed since its check", A::BLOCK_CHANGED, -> { @block.update!(solution: "return sum(items or [])"); nil } ],
      [ "no passing block check", A::NO_BLOCK_CHECK, -> { @check.destroy!; nil } ],
      [ "protected block without a solution", CourseProtection::MISSING_SOLUTION, -> { @no_ai.update!(solution: ""); nil } ],
      [ "final project off No AI help", CourseProtection::FINAL_PROJECT, -> { @project.update!(study_helper_setting: :not_set); nil } ],
      [ "exercise content the payload screen blocks", A::AUTHORED_CONTENT_BLOCKED, lambda do
        @block.update!(solution: "#{@block.solution}\n-----BEGIN RSA PRIVATE KEY-----")
        block_check!(@block.reload)
        nil
      end ],
      [ "course content the payload screen blocks", A::AUTHORED_CONTENT_BLOCKED, lambda do
        LearningObjective.create!(curriculum: @curriculum, code: "SCREEN.1", title: "Goal", success_criteria: "Met").update_column(:title, "Goal\u0007")
        nil
      end ]
    ]
  end

  # A school without its approval can't even reserve spend (the ledger
  # refuses first); every other closed case reaches transport authorization
  # and is refused there, with the claim released.
  def assert_no_provider_call(subject, label)
    client = ScriptedClient.new
    reservation = reserve(SecureRandom.uuid)
    return assert_equal(:unapproved, reservation.status, label) unless reservation.ok?

    outcome = call_provider(reservation.claims.first, subject, client)
    # The foundation's own exclusion check answers before availability does.
    assert_equal :authorization_refused, outcome.status, label
    assert_includes %i[permission_revoked learner_excluded], outcome.error_code, label
    assert_equal "released_unsent", outcome.claim.status, label
    assert_equal 0, client.sends, label
  end

  def reserve!(turn_id)
    reserve(turn_id).tap { |result| assert result.ok?, result.status.inspect }
  end

  def reserve(turn_id)
    StudyHelper::TurnEnvelope.reserve!(turn_id: turn_id, school: @school, learner: @learner, cohort: @cohort,
      prompt_version: StudyHelper::VersionSet::PROMPT_VERSION, teaching_guide_version: StudyHelper::VersionSet::TEACHING_GUIDE_VERSION)
  end

  def call_provider(claim, subject, client)
    StudyHelper::ProviderCall.run(claim: claim, school: @school, availability: subject, client: client, request: {
      system: "Helper rules.", messages: [ { role: "user", content: "Why does my loop never stop?" } ],
      prompt_version: StudyHelper::VersionSet::PROMPT_VERSION, teaching_guide_version: StudyHelper::VersionSet::TEACHING_GUIDE_VERSION
    })
  end

  # What ApplicationController#cache_school_settings wraps every request in.
  def within_request_caches(&)
    SchoolSetting::RequestCache.set(enabled: true, school_setting: nil, scoped_settings: {}, &)
  end

  def assert_available(subject = subject_for)
    result = subject.check
    assert result.available?, "expected available, got #{result.reason}"
  end

  def assert_reason(reason, message = nil)
    assert_equal reason, subject_for.check.reason, message
  end

  def subject_for(context: self.context, cohort: @cohort, block: @block)
    A::Subject.new(user: @learner, context: context, cohort: cohort, block: block)
  end

  def context
    SchoolContext.from_membership(@membership.reload)
  end

  def set_status!(status)
    @enrollment.update_columns(status: Enrollment.statuses.fetch(status))
    nil
  end

  def exclude!(feature_key)
    AiLearnerExclusion.create!(school: @school, user: @learner, feature_key: feature_key, active: true, set_at: Time.current, set_by_user: @owner)
  end

  def open_helper!(school, cohort)
    AiFeatureApproval.create!(school: school, feature_key: "study_helper", status: "active", approval_reference: "APR-#{school.slug}",
      permitted_use: "Hints for learners", policy_version: "2026-12-06", effective_on: Date.current,
      disclosure_summary: "Approved disclosure summary", approved_by_user: @owner)
    SchoolSetting.create!(school_id: school.id, features: { "ai_study_helper" => true })
    cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
  end

  def record_gate!(curriculum, version_set: StudyHelper::VersionSet.current)
    StudyHelperGateRecord.create!(school_id: curriculum.school_id, curriculum: curriculum, version_set: version_set,
      version_set_digest: StudyHelper::VersionSet.digest(version_set), report: {}, approved_at: Time.current, recorded_by_user: @owner)
  end

  def block_check!(block, version_set: StudyHelper::VersionSet.current)
    StudyHelperBlockCheck.create!(school_id: block.school_id, curriculum_id: block.curriculum_id, content_block: block, kind: "block_check",
      version_set_digest: StudyHelper::VersionSet.digest(version_set), fingerprint: StudyHelper::BlockFingerprint.for(block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: Time.current)
  end

  def other_cohort
    Cohort.create!(name: "Other Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active).tap do |cohort|
      cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
    end
  end

  def other_school_cohort
    curriculum = Curriculum.create!(name: "School B course", school_id: @school_b.id)
    cohort = Cohort.create!(name: "School B Cohort", curriculum: curriculum, school_id: @school_b.id, start_date: Date.current - 7, status: :active)
    open_helper!(@school_b, cohort)
    record_gate!(curriculum)
    cohort
  end

  def other_school_context
    other_school_cohort
    SchoolContext.from_membership(@school_b.school_memberships.create!(user: @learner, role: :student, state: :active))
  end

  def other_course_block
    curriculum = Curriculum.create!(name: "Other course", school_id: @school.id)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "Elsewhere", position: 0, release_day: 0)
    lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Elsewhere", study_helper_setting: :hints_on, solution: "pass").tap do |block|
      block_check!(block)
    end
  end

  def knowledge_check_block
    @lesson.content_blocks.create!(block_type: :checkpoint, position: 4, title: "Quick check", solution: "B")
  end

  def read_lesson(user)
    as_user(user) do
      get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id }, headers: @headers
      assert_response :success
    end
    response.parsed_body.fetch("lesson")
  end

  def panels(lesson_json)
    lesson_json.fetch("content_blocks").select { |block| block.key?("study_helper_panel") }.to_h { |block| [ block["id"], block["study_helper_panel"] ] }
  end

  def as_user(user, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => @school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
