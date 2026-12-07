require "test_helper"
require_relative "../../support/non_transactional_test_cleanup"
require_relative "../../support/row_lock_race_helpers"
require_relative "../../support/study_helper_scripted_client"
require "minitest/mock"

# One learner's sends racing each other, an operator purge and a readiness
# clear, each on its own database connection, as concurrent requests are.
class StudyHelper::TurnConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  REPLY = "What does `total` hold before the loop starts? Print it and check.".freeze

  setup do
    @threads = []
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_factory = StudyHelper::TurnService.client_factory
    @school = School.create!(slug: "sh-turn-race-#{SecureRandom.hex(3)}", name: "Turn Race School", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @curriculum = Curriculum.create!(name: "Synthetic Race Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up `items` into `total`.", solution: "total = sum(items)")
    @cohort = Cohort.create!(name: "Race Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)
    @learner = User.create!(clerk_id: "shrace_#{SecureRandom.hex(3)}", email: "race-#{SecureRandom.hex(3)}@example.test", role: :student)
    @owner = User.create!(clerk_id: "shrace_owner_#{SecureRandom.hex(3)}", email: "race-owner-#{SecureRandom.hex(3)}@example.test", role: :admin)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    @membership = @school.school_memberships.create!(user: @learner, role: :student, state: :active)
    @school.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)

    AiFeatureApproval.create!(school: @school, feature_key: "study_helper", status: "active", approval_reference: "APR-#{@school.slug}",
      permitted_use: "Hints for learners", policy_version: "2026-12-06", effective_on: Date.current,
      disclosure_summary: "Approved disclosure summary", approved_by_user: @owner)
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
    SchoolSetting.create!(school_id: @school.id, features: { "ai_study_helper" => true })
    @cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
    version_set = StudyHelper::VersionSet.current
    StudyHelperGateRecord.create!(school_id: @school.id, curriculum: @curriculum, version_set: version_set,
      version_set_digest: StudyHelper::VersionSet.digest(version_set), report: {}, approved_at: Time.current, recorded_by_user: @owner)
    StudyHelperBlockCheck.create!(school_id: @school.id, curriculum_id: @curriculum.id, content_block: @block, kind: "block_check",
      version_set_digest: StudyHelper::VersionSet.digest(version_set), fingerprint: StudyHelper::BlockFingerprint.for(@block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: Time.current)
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: @learner.id)
    script(REPLY)
  end

  teardown do
    finish_test_threads(@threads)
    Ai::OperatorPurger.reset_user_content_purgers!
    StudyHelper::Purger.register!
    StudyHelper::TurnService.client_factory = @original_factory
    if @school
      school_id = @school.id
      StudyHelperMessage.where(school_id: school_id).delete_all
      StudyHelperTurn.where(school_id: school_id).delete_all
      StudyHelperThread.where(school_id: school_id).delete_all
      [ StudyHelperDisclosureAck, StudyHelperReadiness, StudyHelperBlockCheck, StudyHelperGateRecord, AiDispatchClaim, AiAuditEvent,
        SchoolAuditEvent, AiFeatureBudget, AiFeatureApproval, SchoolSetting ].each { |model| model.where(school_id: school_id).delete_all }
      ledger_ids = AiSpendLedger.where(school_id: school_id).select(:id)
      Notification.where(notifiable_type: "AiSpendLedger", notifiable_id: ledger_ids).delete_all
      AiSpendLedger.where(school_id: school_id).delete_all
      ModuleAssignment.where(enrollment_id: @enrollment.id).delete_all
      Enrollment.where(id: @enrollment.id).delete_all
      Cohort.where(id: @cohort.id).delete_all
      ContentBlock.where(id: @block.id).delete_all
      Lesson.where(id: @lesson.id).delete_all
      CurriculumModule.where(id: @module.id).delete_all
      Curriculum.where(id: @curriculum.id).delete_all
      SchoolMembership.where(school_id: school_id).delete_all
      School.where(id: school_id).delete_all
    end
    delete_test_users(@learner, @owner)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "two copies of one request sent at once make one turn, one envelope and one provider call" do
    request_id = SecureRandom.uuid
    ready = Queue.new
    go = Queue.new
    workers = 2.times.map do
      in_thread do
        ready << true
        go.pop(timeout: 10)
        send_turn("Why is my total wrong?", client_request_id: request_id)
      end
    end
    2.times { ready.pop(timeout: 10) }
    2.times { go << true }
    results = workers.map { |worker| Timeout.timeout(60) { worker.value } }

    assert_equal [ nil, nil ], results.map(&:error)
    turn = StudyHelperTurn.sole
    assert_equal [ turn.id, turn.id ], results.map { |result| result.turn.id }
    assert_includes results.map { |result| result.turn.status }, "completed"
    assert_equal 1, @client.requests.size
    assert_equal [ 1, 2 ], StudyHelper::TurnEnvelope.claims_for(turn.envelope_id).map(&:allocation_index)
    assert_equal 1, AiDispatchClaim.where(school_id: @school.id).distinct.count(:turn_envelope_id)
    assert_equal 2, StudyHelperMessage.where(school_id: @school.id).count

    again = send_turn("Why is my total wrong?", client_request_id: request_id)
    assert_equal [ turn.id, "completed" ], [ again.turn.id, again.turn.status ]
    assert_equal 1, @client.requests.size
  end

  test "a resend while the turn runs gets it in progress, and a different message meanwhile is another_in_flight" do
    request_id = SecureRandom.uuid
    calling = Queue.new
    answer = Queue.new
    script(lambda do |_args|
      calling << true
      answer.pop(timeout: 30)
      REPLY
    end)
    first = in_thread { send_turn("Why is my total wrong?", client_request_id: request_id) }
    calling.pop(timeout: 30)

    resent = send_turn("Why is my total wrong?", client_request_id: request_id)
    other = send_turn("And another thing?")
    answer << true
    done = Timeout.timeout(60) { first.value }

    assert_equal "completed", done.turn.status
    assert_equal [ done.turn.id, "in_progress" ], [ resent.turn.id, resent.turn.status ]
    assert_equal "another_in_flight", other.turn.status
    assert_equal 1, @client.requests.size
    assert_empty StudyHelper::TurnEnvelope.claims_for(other.turn.envelope_id), "the refused message reserves nothing"
    assert_equal [ "completed", "another_in_flight" ], StudyHelperTurn.order(:id).pluck(:status)
  end

  test "a send that waits on an operator purge's school lock is refused once the purge commits" do
    purge = hold_purge_open
    sender = in_thread { send_turn("Why is my total wrong?") }
    wait_until_blocked_or_done(sender)
    assert sender.alive?, "admission waits for the purge's school lock"

    purge.commit!
    result = Timeout.timeout(60) { sender.value }

    assert purge.result.ok?
    assert_equal [ "disclosure_required", :conflict ], [ result.error, result.http_status ]
    assert_equal [ 0, 0, 0, 0 ], [ StudyHelperTurn, StudyHelperThread, StudyHelperMessage, AiDispatchClaim ].map { |model| model.where(school_id: @school.id).count }
    assert_empty @client.requests
  end

  test "a send admitted before a purge reserves nothing once the purge commits, so no claim keeps the learner" do
    at_slot = Queue.new
    resume = Queue.new
    original = Ai::ProcessSlot.method(:with_slot)
    pause_at_slot = lambda do |**args, &block|
      at_slot << true
      resume.pop(timeout: 30)
      original.call(**args, &block)
    end
    Ai::ProcessSlot.stub(:with_slot, pause_at_slot) do
      sender = in_thread { send_turn("Why is my total wrong?") }
      at_slot.pop(timeout: 30)
      purge = hold_purge_open
      resume << true
      wait_until_blocked_or_done(sender)
      purge.commit!
      result = Timeout.timeout(60) { sender.value }

      assert_equal [ "unavailable", :forbidden ], [ result.error, result.http_status ]
    end

    assert_equal 0, AiDispatchClaim.where(school_id: @school.id, subject_user_id: @learner.id).count
    assert_equal 0, AiDispatchClaim.where(school_id: @school.id).where.not(status: "released_unsent").count
    assert_empty @client.requests
    assert_equal 0, StudyHelperTurn.where(school_id: @school.id).count
  end

  test "a readiness clear that commits while the reply is being saved is seen by the serve check" do
    calling = Queue.new
    answer = Queue.new
    script(lambda do |_args|
      calling << true
      answer.pop(timeout: 30)
      REPLY
    end)
    sender = in_thread { send_turn("Why is my total wrong?") }
    calling.pop(timeout: 30)

    cleared = Queue.new
    commit = Queue.new
    clearer = in_thread do
      StudyHelperReadiness.transaction do
        StudyHelperReadiness.clear!(school_id: @school.id, user_id: @learner.id, actor: @owner)
        cleared << true
        commit.pop(timeout: 30)
      end
    end
    cleared.pop(timeout: 30)
    answer << true
    wait_until_blocked_or_done(sender)
    commit << true
    Timeout.timeout(60) { clearer.value }
    result = Timeout.timeout(60) { sender.value }

    turn = StudyHelperTurn.sole
    assert_equal [ "unavailable", "unavailable" ], [ result.turn.status, turn.status ]
    refute StudyHelperThread.where(school_id: @school.id).learner_visible.exists?, "no reply is shown after readiness was cleared"
    assert_equal %w[staff_only staff_only], turn.messages.pluck(:visibility), "the reply is kept for staff"
  end

  private

  # Ai::OperatorPurger for the learner, stopped inside its transaction right
  # after the helper's records are deleted, while it holds the school row.
  PurgeInFlight = Struct.new(:worker, :go, :result) do
    def commit!
      go << true
      self.result = Timeout.timeout(60) { worker.value }
    end
  end

  def hold_purge_open
    purged = Queue.new
    go = Queue.new
    Ai::OperatorPurger.reset_user_content_purgers!
    Ai::OperatorPurger.register_user_content_purger("study_helper") do |school_id:, user_id:|
      count = StudyHelper::Purger.purge_user_content(school_id: school_id, user_id: user_id)
      purged << true
      go.pop(timeout: 30)
      count
    end
    worker = in_thread { Ai::OperatorPurger.new.call(school: @school, target_user_id: @learner.id, actor: @owner, feature_key: "study_helper") }
    purged.pop(timeout: 30)
    PurgeInFlight.new(worker, go, nil)
  end

  def send_turn(message, client_request_id: SecureRandom.uuid)
    StudyHelper::TurnService.call(
      user: User.find(@learner.id), context: SchoolContext.from_membership(SchoolMembership.find(@membership.id)),
      cohort: Cohort.find(@cohort.id), block: ContentBlock.find(@block.id), client_request_id: client_request_id, message: message
    )
  end

  def script(reply)
    @client = StudyHelperScriptedClient.new(reply: reply)
    client = @client
    StudyHelper::TurnService.client_factory = -> { client }
  end
end
