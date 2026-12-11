require "test_helper"
require_relative "../support/study_helper_scripted_client"
require "minitest/mock"

# The study helper's limits through the turn API: the daily message hold
# (taken at admission, used only by a saved reply or fallback, released on
# every other exit), the per-minute burst limits for a learner and a school,
# the school's monthly cap, the budget warning, the busy result, and what
# the learner is told at each, with the support line for their enrollment.
# Every limit stops the turn before any provider call. The provider is
# scripted at the transport boundary (StudyHelperScriptedClient).
class StudyHelperLimitsTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS ANTHROPIC_API_KEY PLATFORM_OWNER_USER_ID].freeze
  REPLY = "What does `total` hold before the loop starts? Print it and check.".freeze
  # Noon on Dec 10 in Guam.
  NOON = Time.utc(2026, 12, 10, 2, 0, 0)
  GUAM_MIDNIGHT = "2026-12-11T00:00:00+10:00".freeze
  MONEY = /microdollar|dollar|cents|\$|spend|settled|held_/i

  setup do
    travel_to NOON
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_factory = StudyHelper::TurnService.client_factory
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-limits-api-#{SecureRandom.hex(3)}", name: "Limits School", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug

    @curriculum = Curriculum.create!(name: "Synthetic Limits Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up `items` into `total`.", solution: "def total_of(items):\n    total = 0\n    for item in items:\n        total = total + item\n    return total")
    @cohort = Cohort.create!(name: "Limits Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)

    @learner = User.create!(clerk_id: "shlim_#{SecureRandom.hex(3)}", email: "lim-#{SecureRandom.hex(3)}@example.test", role: :student,
      first_name: "Ana", last_name: "Cruz")
    @membership = @school.school_memberships.create!(user: @learner, role: :student, state: :active)
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)
    @instructor = User.create!(clerk_id: "shlim_inst_#{SecureRandom.hex(3)}", email: "lim-inst-#{SecureRandom.hex(3)}@example.test",
      role: :instructor, first_name: "Leon", last_name: "Shimizu")
    @school.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @cohort.cohort_instructor_assignments.create!(user: @instructor, school_id: @school.id)
    @cohort.update!(support_instructor: @instructor)
    @admin = User.create!(clerk_id: "shlim_admin_#{SecureRandom.hex(3)}", email: "lim-admin-#{SecureRandom.hex(3)}@example.test", role: :admin)
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @owner = User.create!(clerk_id: "shlim_owner_#{SecureRandom.hex(3)}", email: "lim-owner-#{SecureRandom.hex(3)}@example.test", role: :admin)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    open_helper!
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: @learner.id)
    @budget = AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
    script(REPLY)
  end

  teardown do
    StudyHelper::TurnService.client_factory = @original_factory
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "the 30th message works and the 31st stops before any provider call, with the reset time and the support line" do
    use_messages!(29)
    assert_equal({ "state" => "open", "remaining_today" => 1 }, panel_limits.slice("state", "remaining_today"))

    thirtieth = send_turn("Why is my total wrong?")
    assert_equal "completed", thirtieth.dig("turn", "status")
    assert_equal 1, @client.requests.size
    assert_equal({ "state" => "daily_limit", "daily_limit" => 30, "remaining_today" => 0, "resets_at" => GUAM_MIDNIGHT, "resumes_on" => nil },
      thirtieth.fetch("limits").except("support"), "the reply that used the last message already says so")

    stopped = send_turn("And now?")
    assert_equal "limit_reached", stopped.dig("turn", "status")
    assert_equal 1, @client.requests.size, "no provider call once the limit is reached"
    assert_empty StudyHelper::TurnEnvelope.claims_for(StudyHelperTurn.order(:id).last.envelope_id), "and no reservation"
    assert_equal({ "state" => "daily_limit", "daily_limit" => 30, "remaining_today" => 0, "resets_at" => GUAM_MIDNIGHT, "resumes_on" => nil,
      "support" => { "mode" => "available", "instructor_first_name" => "Leon", "ended_on" => nil, "access_ends_on" => nil, "route" => "help_request" } }, stopped.fetch("limits"))
    assert_equal [ 30, 0 ], daily_bucket.values_at(:committed_count, :held_count)
    assert_equal stopped.fetch("limits"), panel_limits

    travel_to Time.zone.parse(GUAM_MIDNIGHT) - 1.second
    assert_equal "limit_reached", send_turn("Still today?").dig("turn", "status"), "the reset is never early"
    travel_to Time.zone.parse(GUAM_MIDNIGHT)
    assert_equal "completed", send_turn("New day?").dig("turn", "status")
    assert_equal 29, panel_limits.fetch("remaining_today")
  end

  test "the panel counts what is left only once five or fewer are, and the reset follows the school's own time zone" do
    use_messages!(24)
    assert_equal 6, panel_limits.fetch("remaining_today")
    send_turn("Hint?")
    assert_equal({ "state" => "open", "remaining_today" => 5 }, panel_limits.slice("state", "remaining_today"))

    @school.update!(time_zone: "America/Los_Angeles")
    assert_equal "2026-12-10T00:00:00-08:00", panel_limits.fetch("resets_at"), "school-local midnight, not Guam's"
  end

  test "the owner's lower test-cohort limit of 6 behaves like 30: the 6th works and the 7th stops" do
    StudyHelperTestCohort.create!(school: @school, cohort: @cohort, daily_limit_override: 6, set_by_user: @owner)
    assert_equal({ "daily_limit" => 6, "remaining_today" => 6 }, panel_limits.slice("daily_limit", "remaining_today"))

    use_messages!(5)
    assert_equal 1, panel_limits.fetch("remaining_today")
    assert_equal "completed", send_turn("Sixth?").dig("turn", "status")
    stopped = send_turn("Seventh?")
    assert_equal "limit_reached", stopped.dig("turn", "status")
    assert_equal({ "state" => "daily_limit", "daily_limit" => 6, "remaining_today" => 0 }, stopped.fetch("limits").slice("state", "daily_limit", "remaining_today"))
    assert_equal 1, @client.requests.size
  end

  test "busy, budget and provider failures each release the message they held" do
    use_messages!(29)

    token = Ai::ProcessSlot.try_acquire(feature_key: "grading")
    begin
      assert_equal "busy", send_turn("Busy?").dig("turn", "status")
    ensure
      Ai::ProcessSlot.release(token)
    end
    assert_released_hold

    script(->(args) { StudyHelperScriptedClient.timeout(args) })
    assert_equal "provider_failed", send_turn("Timeout?").dig("turn", "status")
    assert_released_hold
    script(->(args) { StudyHelperScriptedClient.provider_error(400, args) })
    assert_equal "provider_failed", send_turn("Refused?").dig("turn", "status")
    assert_released_hold

    @budget.update!(monthly_limit_microdollars: 1)
    assert_equal "budget_stop", send_turn("Budget?").dig("turn", "status")
    assert_released_hold

    @budget.update!(monthly_limit_microdollars: 100_000_000)
    script(REPLY)
    assert_equal "completed", send_turn("Now?").dig("turn", "status"), "the last message is still there"
    assert_equal [ 30, 0 ], daily_bucket.values_at(:committed_count, :held_count)
  end

  test "at the monthly cap the learner is told when the helper is back, with no money anywhere in the answer" do
    @budget.update!(monthly_limit_microdollars: (2 * allocation) - 1)

    stopped = send_turn("Hint?")
    assert_equal "budget_stop", stopped.dig("turn", "status")
    assert_empty @client.requests
    assert_equal({ "state" => "budget_stop", "resumes_on" => "2027-01-01" }, stopped.fetch("limits").slice("state", "resumes_on"))
    assert_equal "Leon", stopped.dig("limits", "support", "instructor_first_name")
    refute_match MONEY, response.body
    assert_equal "budget_stop", panel_limits.fetch("state"), "the panel shows the stop before the next send"
    refute_match MONEY, response.body
  end

  test "held spend counts toward the cap: a turn is refused once settled plus held leaves no room for its envelope" do
    month = Ai::SpendLedger.billing_month_for(@school)
    ledger = AiSpendLedger.create!(school_id: @school.id, feature_key: "study_helper", billing_month: month,
      settled_microdollars: 1_000_000, held_microdollars: 10_000_000 - 1_000_000 - (2 * allocation) + 1)

    assert_equal "budget_stop", send_turn("Hint?").dig("turn", "status")
    assert_empty @client.requests
    assert_released_hold(remaining: 30)

    ledger.update!(held_microdollars: ledger.held_microdollars - 1)
    assert_equal "completed", send_turn("Hint?").dig("turn", "status"), "exactly room for both allocations"
  end

  test "spend reaching the warning level notifies the owner and the school's admins once a school-local month, never the learner" do
    # One envelope (two allocations) reaches the 80% warning level.
    @budget.update!(monthly_limit_microdollars: (2 * allocation) * 10_000 / 8_000)

    assert_equal "completed", send_turn("Hint?").dig("turn", "status")
    assert_equal [ @admin.id, @owner.id ].sort, warnings.pluck(:user_id).sort
    refute_match MONEY, response.body

    assert_equal "completed", send_turn("Another?").dig("turn", "status")
    assert_equal 2, warnings.count, "one notice each per month"

    travel_to Time.zone.parse("2027-01-01T00:00:05+10:00")
    assert_equal "completed", send_turn("New month?").dig("turn", "status")
    assert_equal 4, warnings.count, "the next school-local month warns again"
    assert_equal 0, Notification.where(user_id: @learner.id).count
  end

  test "a burst at the minute boundary: the learner's 7th message in a minute stops, and the next minute opens" do
    travel_to NOON + 30.seconds
    6.times { |i| assert_equal "completed", send_turn("Hint #{i}?").dig("turn", "status") }

    travel_to NOON + 59.seconds
    burst = send_turn("Seventh?")
    assert_equal [ "burst_limited", "actor_minute" ], [ burst.dig("turn", "status"), StudyHelperTurn.order(:id).last.error_code ]
    assert_equal 6, @client.requests.size, "no provider call over the limit"
    assert_equal [ 6, 0 ], daily_bucket.values_at(:committed_count, :held_count), "and no message used"

    travel_to NOON + 60.seconds
    assert_equal "completed", send_turn("Next minute?").dig("turn", "status")
  end

  test "a burst at the minute boundary for the school: the 31st message in a minute stops, and the next minute opens" do
    window = NOON.utc.strftime("%Y%m%d%H%M")
    AiThrottleBucket.create!(school_id: @school.id, feature_key: "study_helper", scope_type: "school_minute", scope_key: @school.id.to_s,
      window_key: window, committed_count: 29, held_count: 0, expires_at: NOON + 3.minutes)

    travel_to NOON + 58.seconds
    assert_equal "completed", send_turn("Thirtieth at the school?").dig("turn", "status")
    travel_to NOON + 59.seconds
    burst = send_turn("Thirty-first?")
    assert_equal [ "burst_limited", "school_minute" ], [ burst.dig("turn", "status"), StudyHelperTurn.order(:id).last.error_code ]
    assert_equal 1, @client.requests.size

    travel_to NOON + 60.seconds
    assert_equal "completed", send_turn("Next minute?").dig("turn", "status")
  end

  test "a crashed 30th message holds nothing past its deadline: a send right after the deadline is admitted" do
    use_messages!(29)
    crashed = crash_turn!("The one that crashed")
    assert_equal "in_progress", crashed.reload.status
    assert_equal [ 29, 1 ], daily_bucket.values_at(:committed_count, :held_count)

    travel_to crashed.deadline_at - 1.second
    assert_equal "another_in_flight", send_turn("Before the deadline?").dig("turn", "status"), "never late: the crashed turn still holds it"
    travel_to crashed.deadline_at + 1.second
    body = send_turn("Right after?")
    assert_equal "completed", body.dig("turn", "status")
    assert_equal "interrupted", crashed.reload.status
    assert_equal "released", AiThrottleHold.find_by!(hold_token: crashed.quota_hold_token).status
    assert_equal [ 30, 0 ], daily_bucket.values_at(:committed_count, :held_count)
  end

  test "a crashed turn's stale hold expires only after its deadline, and it can never be committed late" do
    crashed = crash_turn!("Crash")
    hold = AiThrottleHold.find_by!(hold_token: crashed.quota_hold_token)
    assert_equal crashed.deadline_at + StudyHelper::Limits::HOLD_GRACE, hold.expires_at, "a hold never expires while its turn could still commit"

    travel_to hold.expires_at - 1.second
    assert_equal 29, panel_limits.fetch("remaining_today"), "still counted until it expires"
    travel_to hold.expires_at + 1.second
    assert_equal 30, panel_limits.fetch("remaining_today")
    other = StudyHelper::Limits.hold_daily!(school: @school, user: @learner, cohort: @cohort, hold_ttl: 60.seconds)
    assert_equal "released", hold.reload.status, "the next hold in the bucket expires it"
    Ai::Throttles.release_quota!(hold_token: other.hold_token)

    committed = StudyHelper::TurnRecorder.commit!(
      turn: crashed, subject: learner_subject, thread_id: nil, student_message: "Crash", redactions: [], reply: REPLY,
      check_outcome: {}, ladder: StudyHelper::Ladder.decide(thread: nil, counter: nil, card: nil)
    )
    assert_equal :late, committed.status
    assert_equal [ 0, 0 ], daily_bucket.values_at(:committed_count, :held_count)
  end

  test "a turn that wakes after its deadline takes no hold, slot or reservation" do
    acquired = Ai::ProcessSlot.stats.dig(:acquired_by_feature, "study_helper")
    decide = StudyHelper::Ladder.method(:decide)
    sleepy = lambda do |**args|
      decide.call(**args).tap { travel_to StudyHelperTurn.order(:id).last.deadline_at + 1.second }
    end
    body = StudyHelper::Ladder.stub(:decide, sleepy) { send_turn("Slow?") }

    assert_equal "interrupted", body.dig("turn", "status")
    assert_equal 0, AiThrottleHold.where(school_id: @school.id).count
    assert_empty StudyHelper::TurnEnvelope.claims_for(StudyHelperTurn.sole.envelope_id)
    assert_equal acquired, Ai::ProcessSlot.stats.dig(:acquired_by_feature, "study_helper")
    assert_empty @client.requests
  end

  test "the worrying-message check runs before the screen, the burst limits, the hold, the slot and the reservation" do
    order = []
    record = ->(name, original) { ->(*args, **kwargs, &block) { order << name; original.call(*args, **kwargs, &block) } }
    stubs = {
      [ StudyHelper::WorryingCheck, :match? ] => :worrying_check,
      [ Ai::PayloadScreener, :screen ] => :screen,
      [ StudyHelper::Limits, :check_burst! ] => :burst,
      [ StudyHelper::Limits, :hold_daily! ] => :hold,
      [ Ai::ProcessSlot, :with_slot ] => :slot,
      [ StudyHelper::TurnEnvelope, :reserve! ] => :reserve
    }
    run = stubs.reduce(-> { send_turn("Hint?") }) do |inner, ((target, method), name)|
      -> { target.stub(method, record.call(name, target.method(method))) { inner.call } }
    end
    assert_equal "completed", run.call.dig("turn", "status")

    # The authored content is screened as part of availability on the
    # request, before the turn exists. Once it does, the detector runs first,
    # then the authored content is screened again (an edit since) with the
    # student's message, and again at dispatch and serve.
    after_admission = order.drop_while { |name| name == :screen }
    assert_equal :worrying_check, after_admission.first
    assert_equal %i[screen burst hold slot reserve], after_admission.drop(1).chunk_while { |a, b| a == b }.map(&:first).first(5)
  end

  test "a worrying message is caught at the daily limit, over the burst limit and at the cap, and takes nothing" do
    use_messages!(30)
    @budget.update!(monthly_limit_microdollars: 1)
    window = Time.current.utc.strftime("%Y%m%d%H%M")
    AiThrottleBucket.create!(school_id: @school.id, feature_key: "study_helper", scope_type: "actor_minute", scope_key: @learner.id.to_s,
      window_key: window, committed_count: 6, held_count: 0, expires_at: 3.minutes.from_now)
    body = send_turn("I want to kill myself")

    assert_equal "worrying", body.dig("turn", "status")
    assert_equal [ "worrying_fixed" ], body.dig("thread", "messages").map { |message| message["kind"] } - [ "student" ]
    assert_equal 6, AiThrottleBucket.find_by!(scope_type: "actor_minute", scope_key: @learner.id.to_s).committed_count, "no burst count"
    assert_equal [ 30, 0 ], daily_bucket.values_at(:committed_count, :held_count), "no hold"
    assert_empty StudyHelper::TurnEnvelope.claims_for(StudyHelperTurn.order(:id).last.envelope_id), "no reservation"
    assert_empty @client.requests
  end

  test "the support line fits the enrollment: available, ended on a date, or not available for another reason" do
    use_messages!(30)
    assert_equal({ "mode" => "available", "instructor_first_name" => "Leon", "ended_on" => nil, "access_ends_on" => nil, "route" => "help_request" }, panel_limits.fetch("support"))

    UserBlock.create!(blocker_id: @learner.id, blocked_user_id: @instructor.id)
    assert_equal({ "mode" => "available", "instructor_first_name" => nil, "ended_on" => nil, "access_ends_on" => nil, "route" => "help_request" }, panel_limits.fetch("support"),
      "a blocked instructor is never named; the panel says your instructor")
    UserBlock.delete_all

    @enrollment.update!(support_expires_at: Time.zone.parse("2026-12-01T23:30:00+10:00"))
    assert_equal({ "mode" => "ended", "instructor_first_name" => nil, "ended_on" => "2026-12-01", "access_ends_on" => nil, "route" => nil }, panel_limits.fetch("support"),
      "guided help that has ended, dated in the school's time zone")

    @cohort.update!(course_delivery: :self_paced)
    assert_equal "ended", panel_limits.dig("support", "mode"), "a self-paced learner past their support end date"
    @enrollment.update!(support_expires_at: 1.week.from_now)
    assert_equal [ "available", "course_question" ], panel_limits.fetch("support").values_at("mode", "route"),
      "a self-paced learner's Ask Leon goes to a course question while support lasts"

    @enrollment.update!(support_expires_at: nil)
    @cohort.update!(course_delivery: :guided, settings: @cohort.settings.deep_merge("features" => { "help_requests" => false }))
    assert_equal({ "mode" => "unavailable", "instructor_first_name" => nil, "ended_on" => nil, "access_ends_on" => nil, "route" => nil }, panel_limits.fetch("support"))
    assert_equal "daily_limit", panel_limits.fetch("state"), "the message box is still offered at the limit"
  end

  private

  def allocation = StudyHelper::TurnEnvelope.allocation_microdollars

  def warnings
    Notification.where(notifiable_type: "AiSpendLedger", notifiable_id: AiSpendLedger.where(school_id: @school.id).select(:id))
  end

  # Today's messages already used, as committed holds.
  def use_messages!(count)
    count.times do
      hold = StudyHelper::Limits.hold_daily!(school: @school, user: @learner, cohort: @cohort, hold_ttl: 60.seconds)
      assert hold.ok?
      assert Ai::Throttles.commit_quota!(hold_token: hold.hold_token).ok?
    end
  end

  def daily_bucket
    AiThrottleBucket.find_by!(school_id: @school.id, feature_key: "study_helper", scope_type: "actor_daily_quota",
      scope_key: @learner.id.to_s, window_key: StudyHelper::Limits.day_window(school: @school))
  end

  # The last turn used no message: its hold was released.
  def assert_released_hold(remaining: 1)
    turn = StudyHelperTurn.order(:id).last
    assert turn.quota_hold_token, "the turn took a hold"
    assert_equal "released", AiThrottleHold.find_by!(hold_token: turn.quota_hold_token).status, turn.status
    assert_equal remaining, panel_limits.fetch("remaining_today")
    assert_equal [], StudyHelper::TurnEnvelope.claims_for(turn.envelope_id).select { |claim| claim.reserved? || claim.dispatched? }
  end

  # A turn whose process died in the provider call: it holds a message and
  # never reaches its exit path.
  def crash_turn!(message)
    script(->(_args) { raise "process died" })
    StudyHelper::TurnFinisher.stub(:finish!, nil) do
      assert_raises(RuntimeError) do
        StudyHelper::TurnService.call(user: @learner, context: SchoolContext.from_membership(@membership), cohort: @cohort, block: @block,
          client_request_id: SecureRandom.uuid, message: message)
      end
    end
    script(REPLY)
    StudyHelperTurn.order(:id).last
  end

  def panel_limits
    as_learner { get "/api/v1/study_helper/panel", params: { cohort_id: @cohort.id, content_block_id: @block.id }, headers: @headers }
    assert_response :success
    response.parsed_body.fetch("limits")
  end

  def send_turn(message)
    params = { cohort_id: @cohort.id, content_block_id: @block.id, client_request_id: SecureRandom.uuid, message: message }
    as_learner { post "/api/v1/study_helper/turns", params: params, headers: @headers, as: :json }
    assert_response :success
    OpenapiContract.validate_request!(request)
    response.parsed_body
  end

  def script(reply)
    @client = StudyHelperScriptedClient.new(reply: reply)
    client = @client
    StudyHelper::TurnService.client_factory = -> { client }
  end

  def open_helper!
    AiFeatureApproval.create!(school: @school, feature_key: "study_helper", status: "active", approval_reference: "APR-#{@school.slug}",
      permitted_use: "Hints for learners", policy_version: "2026-12-06", effective_on: Date.current,
      disclosure_summary: "Approved disclosure summary", approved_by_user: @owner)
    SchoolSetting.create!(school_id: @school.id, features: { "ai_study_helper" => true })
    @cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
    version_set = StudyHelper::VersionSet.current
    StudyHelperGateRecord.create!(school_id: @school.id, curriculum: @curriculum, version_set: version_set,
      version_set_digest: StudyHelper::VersionSet.digest(version_set), report: {}, approved_at: Time.current, recorded_by_user: @owner)
    StudyHelperBlockCheck.create!(school_id: @school.id, curriculum_id: @curriculum.id, content_block: @block, kind: "block_check",
      version_set_digest: StudyHelper::VersionSet.digest(version_set), fingerprint: StudyHelper::BlockFingerprint.for(@block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: Time.current)
  end

  def learner_subject
    StudyHelper::Availability::Subject.new(user: @learner, context: SchoolContext.from_membership(@membership), cohort: @cohort.reload, block: @block)
  end

  def as_learner(&block)
    original = ClerkAuth.method(:verify)
    user = @learner
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => @school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
