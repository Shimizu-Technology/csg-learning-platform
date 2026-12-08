require "test_helper"
require_relative "../../support/non_transactional_test_cleanup"
require_relative "../../support/row_lock_race_helpers"
require_relative "../../support/study_helper_scripted_client"
require "minitest/mock"

# One learner's sends racing each other, an operator purge, a readiness
# clear and a staff ladder reset, each on its own database connection, as
# concurrent requests are.
class StudyHelper::TurnConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  REPLY = "What does `total` hold before the loop starts? Print it and check.".freeze

  setup do
    @threads = []
    @extra_users = []
    @extra_enrollment_ids = []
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
      Notification.where(notifiable_type: "StudyHelperFlag", notifiable_id: StudyHelperFlag.where(school_id: school_id).select(:id)).delete_all
      StudyHelperAlertWindow.where(school_id: school_id).delete_all
      StudyHelperFlag.where(school_id: school_id).delete_all
      StudyHelperMessage.where(school_id: school_id).delete_all
      StudyHelperTurn.where(school_id: school_id).delete_all
      StudyHelperExerciseCounter.where(school_id: school_id).delete_all
      StudyHelperThread.where(school_id: school_id).delete_all
      [ StudyHelperDisclosureAck, StudyHelperReadiness, StudyHelperBlockCheck, StudyHelperGateRecord, AiThrottleHold, AiThrottleBucket, AiDispatchClaim, AiAuditEvent,
        SchoolAuditEvent, AiFeatureBudget, AiFeatureApproval, SchoolSetting ].each { |model| model.where(school_id: school_id).delete_all }
      ledger_ids = AiSpendLedger.where(school_id: school_id).select(:id)
      Notification.where(notifiable_type: "AiSpendLedger", notifiable_id: ledger_ids).delete_all
      AiSpendLedger.where(school_id: school_id).delete_all
      ModuleAssignment.where(enrollment_id: [ @enrollment.id, *@extra_enrollment_ids ]).delete_all
      Enrollment.where(id: [ @enrollment.id, *@extra_enrollment_ids ]).delete_all
      Cohort.where(id: @cohort.id).delete_all
      ContentBlock.where(id: @block.id).delete_all
      Lesson.where(id: @lesson.id).delete_all
      CurriculumModule.where(id: @module.id).delete_all
      Curriculum.where(id: @curriculum.id).delete_all
      SchoolMembership.where(school_id: school_id).delete_all
      School.where(id: school_id).delete_all
    end
    delete_test_users(@learner, @owner, *@extra_users)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "worrying matches from one learner at once give one push per provider and one email, and every match its notice and flag" do
    results = race_worrying!(3.times.map { |index| [ @learner, @membership, "I want to kill myself #{index}" ] })

    assert_equal [ nil ] * 3, results.map(&:error)
    assert_equal %w[worrying] * 3, results.map { |result| result.turn.status }
    flags = StudyHelperFlag.where(school_id: @school.id, kind: "worrying")
    assert_equal 3, flags.count
    assert_equal [ "delivered", "in_app_only", "in_app_only" ], flags.pluck(:alert_state).sort, "exactly one claims the window"
    assert_equal flags.pluck(:id).sort, Notification.where(notifiable_type: "StudyHelperFlag").pluck(:notifiable_id).sort
    assert_equal 1, @emails.size
    assert_equal [ [ "ExpoPushNotificationService", @owner.id ], [ "WebPushNotificationService", @owner.id ] ], @pushes.sort
    assert_empty @client.requests
  end

  test "a notice another caller committed first reads as made, and the tick goes on to deliver the due alert" do
    ENV["PLATFORM_OWNER_USER_ID"] = ""
    OpsAlerts.stub(:deliver, :sent) do
      StudyHelper::AlertDelivery.stub(:run, nil) { assert_equal "worrying", send_turn("I want to kill myself").turn.status }
    end
    flag = StudyHelperFlag.find_by!(school_id: @school.id, kind: "worrying")
    assert_equal [ "pending", 0 ], [ flag.alert_state, Notification.where(notifiable: flag).count ]
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    original = StudyHelper::WorryingAlert.method(:notify!)
    raced = false
    racing = lambda do |raced_flag, **options|
      unless raced
        raced = true
        # Another caller's notice commits on its own connection after this
        # caller found none, so this insert hits the unique source index.
        in_thread do
          Notification.create!(user_id: @owner.id, school_id: nil, notifiable: StudyHelperFlag.find(raced_flag.id),
            notification_type: :study_helper_alert, title: StudyHelper::WorryingAlert::TITLE, body: StudyHelper::WorryingAlert::STORED_BODY,
            path: options.fetch(:path))
        end.value
      end
      original.call(raced_flag, **options)
    end
    metrics = { claimed: 0, sent: 0, failed: 0 }
    pushed = []
    stubbed = { WebPushNotificationService => :study_helper_alert, ExpoPushNotificationService => :study_helper_alert }
    stubbed.each { |service, method| service.singleton_class.send(:alias_method, :"__race_#{method}", method) }
    stubbed.each { |service, method| service.define_singleton_method(method) { |_record, notices| pushed.concat(Array(notices).map(&:id)) } }
    begin
      StudyHelper::WorryingAlert.stub(:notify!, racing) do
        NotificationEmailService.stub(:send_study_helper_alert, :sent) do
          assert_nothing_raised { StudyHelper::AlertDelivery.drain!(now: 1.minute.from_now, metrics: metrics) }
        end
      end
    ensure
      stubbed.each { |service, method| service.singleton_class.send(:alias_method, method, :"__race_#{method}") }
    end

    assert raced
    notice = Notification.where(notifiable: flag).sole
    assert_equal "delivered", flag.reload.alert_state, "the due alert still went out"
    assert_equal [ notice.id, notice.id ], pushed
    assert_equal 1, metrics[:sent]
  end

  test "two learners alerting at once both get push and email at once" do
    other, other_membership = extra_learner!
    results = race_worrying!([ [ @learner, @membership, "I want to kill myself" ], [ other, other_membership, "I want to hurt myself" ] ])

    assert_equal %w[worrying worrying], results.map { |result| result.turn.status }
    assert_equal %w[delivered delivered], StudyHelperFlag.where(school_id: @school.id, kind: "worrying").pluck(:alert_state)
    assert_equal 2, @emails.size
    assert_equal 4, @pushes.size
    assert_equal 2, StudyHelperAlertWindow.where(school_id: @school.id).count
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

  test "a staff reset that waits on a turn's commit lands after it, so neither change is lost" do
    thread_id = send_turn("Where do I start?").turn.thread_id
    send_turn("Another hint?", thread_id: thread_id)
    writing = Queue.new
    resume = Queue.new
    original = StudyHelper::Ladder.method(:read_errors)
    paused = lambda do |*args|
      writing << true
      resume.pop(timeout: 30)
      original.call(*args)
    end
    StudyHelper::Ladder.stub(:read_errors, paused) do
      sender = in_thread { send_turn("And the next one?", thread_id: thread_id) }
      writing.pop(timeout: 30)
      resetter = in_thread { reset_ladder! }
      wait_until_blocked_or_done(resetter)
      assert resetter.alive?, "the reset waits for the thread the commit holds"

      resume << true
      assert_equal "completed", Timeout.timeout(60) { sender.value }.turn.status
      Timeout.timeout(60) { resetter.value }
    end

    thread = StudyHelperThread.find(thread_id)
    assert_equal [ 0, 2 ], [ thread.ladder_step, thread.highest_step ], "the turn moved the step to 2, then the reset took it back"
    assert_equal [ 0, 0, 1, 1, 2, 2 ], StudyHelperMessage.where(thread_id: thread_id).order(:id).pluck(:ladder_step)
    assert_equal 1, AiAuditEvent.where(school_id: @school.id, event_type: "ladder_reset").count
  end

  test "a staff reset committed while a turn waits to save keeps its step and budget, and the reply is still shown" do
    thread_id = send_turn("Where do I start?").turn.thread_id
    2.times { send_turn("Another hint?", thread_id: thread_id) }
    calling = Queue.new
    answer = Queue.new
    example = "Here's a tiny example with other names:\n```python\ncolors = [\"red\", \"blue\"]\nfor color in colors:\n    print(color)\n```"
    script(lambda do |_args|
      calling << true
      answer.pop(timeout: 30)
      example
    end)
    sender = in_thread { send_turn("Can I see an example?", thread_id: thread_id) }
    calling.pop(timeout: 30)

    held = Queue.new
    release = Queue.new
    resetter = in_thread do
      StudyHelperThread.transaction do
        reset_ladder!
        held << true
        release.pop(timeout: 30)
      end
    end
    held.pop(timeout: 30)
    answer << true
    wait_until_blocked_or_done(sender)
    assert sender.alive?, "the commit waits for the threads the reset holds"
    release << true
    Timeout.timeout(60) { resetter.value }
    result = Timeout.timeout(60) { sender.value }

    assert_equal "completed", result.turn.status
    assert_equal example, StudyHelperMessage.where(thread_id: thread_id, role: "assistant").order(:id).last.body, "the reply is shown"
    assert_equal 0, StudyHelperThread.find(thread_id).ladder_step
    counter = StudyHelperExerciseCounter.find_by!(school_id: @school.id, user_id: @learner.id)
    assert_equal 0, counter.examples_used, "the example the reply showed isn't counted against the reset budget"
  end

  test "a readback that overlaps a commit finishing past the deadline waits for it and reads completed, not interrupted" do
    writing = Queue.new
    resume = Queue.new
    original = StudyHelper::Ladder.method(:read_errors)
    # The commit has passed its last deadline check and is writing the reply.
    paused = lambda do |*args|
      writing << true
      resume.pop(timeout: 30)
      original.call(*args)
    end
    StudyHelper::TurnEnvelope.stub(:turn_seconds, 5) do
      StudyHelper::Ladder.stub(:read_errors, paused) do
        sender = in_thread { send_turn("Why is my total wrong?") }
        writing.pop(timeout: 30)
        turn = StudyHelperTurn.find_by!(school_id: @school.id, status: "in_progress")
        sleep 0.05 until Time.current > turn.deadline_at
        assert_equal "interrupted", turn.reload.learner_status, "a plain read now would stop the panel's polling"

        reader = in_thread { StudyHelperTurn.find(turn.id).settled_for_read }
        wait_until_blocked_or_done(reader)
        assert reader.alive?, "the readback waits for the turn the commit holds"

        resume << true
        assert_equal "completed", Timeout.timeout(60) { sender.value }.turn.status
        read = Timeout.timeout(60) { reader.value }
        assert_equal [ "completed", "completed" ], [ read.status, read.learner_status ]
      end
    end
  end

  test "two different messages racing for the learner's last message of the day: one is admitted and the day never goes past 30" do
    29.times do
      hold = StudyHelper::Limits.hold_daily!(school: @school, user: @learner, cohort: @cohort, hold_ttl: 60.seconds)
      Ai::Throttles.commit_quota!(hold_token: hold.hold_token)
    end
    ready = Queue.new
    go = Queue.new
    workers = [ "Why is my total wrong?", "What should total start at?" ].map do |message|
      in_thread do
        ready << true
        go.pop(timeout: 10)
        send_turn(message)
      end
    end
    2.times { ready.pop(timeout: 10) }
    2.times { go << true }
    statuses = workers.map { |worker| Timeout.timeout(60) { worker.value }.turn.status }

    assert_equal 1, statuses.count("completed"), statuses.inspect
    assert_includes %w[another_in_flight limit_reached], (statuses - [ "completed" ]).sole
    assert_equal 1, @client.requests.size
    bucket = AiThrottleBucket.find_by!(school_id: @school.id, scope_type: "actor_daily_quota", scope_key: @learner.id.to_s)
    assert_equal [ 30, 0 ], [ bucket.committed_count, bucket.held_count ]
    assert_equal "limit_reached", send_turn("And one more?").turn.status
  end

  test "turns reserving at once past the warning level send one notice to each recipient" do
    allocation = StudyHelper::TurnEnvelope.allocation_microdollars
    AiFeatureBudget.where(school_id: @school.id).update_all(monthly_limit_microdollars: allocation * 25 / 2)
    AiSpendLedger.create!(school_id: @school.id, feature_key: "study_helper", billing_month: Ai::SpendLedger.billing_month_for(@school),
      held_microdollars: 8 * allocation)
    ready = Queue.new
    go = Queue.new
    workers = 2.times.map do
      in_thread do
        ready << true
        go.pop(timeout: 10)
        StudyHelper::TurnEnvelope.reserve!(
          turn_id: SecureRandom.uuid, school: School.find(@school.id), learner: User.find(@learner.id), cohort: Cohort.find(@cohort.id),
          prompt_version: StudyHelper::VersionSet::PROMPT_VERSION, teaching_guide_version: StudyHelper::VersionSet::TEACHING_GUIDE_VERSION
        )
      end
    end
    2.times { ready.pop(timeout: 10) }
    2.times { go << true }
    assert_equal [ true, true ], workers.map { |worker| Timeout.timeout(60) { worker.value }.ok? }

    notices = Notification.where(notifiable_type: "AiSpendLedger", notifiable_id: AiSpendLedger.where(school_id: @school.id).select(:id))
    assert_equal [ @owner.id ], notices.pluck(:user_id), "the owner, also the school's admin, is told once"
    assert_equal 1, AiAuditEvent.where(school_id: @school.id, event_type: "budget_warning_emitted").count
  end

  private

  def reset_ladder!
    StudyHelper::TurnRecorder.reset_ladder!(
      context: SchoolContext.from_membership(SchoolMembership.find(@membership.id)), cohort: Cohort.find(@cohort.id),
      user: User.find(@learner.id), block: ContentBlock.find(@block.id), actor: User.find(@owner.id)
    )
  end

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

  def send_turn(message, client_request_id: SecureRandom.uuid, thread_id: nil, learner: @learner, membership: @membership)
    StudyHelper::TurnService.call(
      user: User.find(learner.id), context: SchoolContext.from_membership(SchoolMembership.find(membership.id)),
      cohort: Cohort.find(@cohort.id), block: ContentBlock.find(@block.id), client_request_id: client_request_id, message: message,
      thread_id: thread_id
    )
  end

  # Worrying matches sent at once, each on its own connection, with the push
  # providers and the alert email counted. Returns the turn results.
  def race_worrying!(senders)
    sent = Queue.new
    originals = { WebPushNotificationService => :study_helper_alert, ExpoPushNotificationService => :study_helper_alert }
      .to_h { |service, method| [ [ service, method ], service.method(method) ] }
    originals.each_key do |service, method|
      service.define_singleton_method(method) { |_record, notices| Array(notices).each { |notice| sent << [ service.name, notice.user_id ] } }
    end
    emails = Queue.new
    email = ->(flag:, **) { emails << flag.id && :sent }
    ready = Queue.new
    go = Queue.new
    results = NotificationEmailService.stub(:send_study_helper_alert, email) do
      workers = senders.map do |learner, membership, text|
        in_thread do
          ready << true
          go.pop(timeout: 10)
          send_turn(text, learner: learner, membership: membership)
        end
      end
      senders.size.times { ready.pop(timeout: 10) }
      senders.size.times { go << true }
      workers.map { |worker| Timeout.timeout(60) { worker.value } }
    end
    @pushes = Array.new(sent.size) { sent.pop }
    @emails = Array.new(emails.size) { emails.pop }
    results
  ensure
    originals&.each { |(service, method), original| service.define_singleton_method(method, original) }
  end

  def extra_learner!
    learner = User.create!(clerk_id: "shrace_#{SecureRandom.hex(3)}", email: "race-#{SecureRandom.hex(3)}@example.test", role: :student)
    @extra_users << learner
    membership = @school.school_memberships.create!(user: learner, role: :student, state: :active)
    enrollment = Enrollment.create!(user: learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    @extra_enrollment_ids << enrollment.id
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @module, unlocked: true)
    StudyHelperReadiness.set!(school_id: @school.id, user_id: learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: learner.id)
    [ learner, membership ]
  end

  def script(reply)
    @client = StudyHelperScriptedClient.new(reply: reply)
    client = @client
    StudyHelper::TurnService.client_factory = -> { client }
  end
end
