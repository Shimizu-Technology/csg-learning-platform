require "test_helper"
require_relative "../support/study_helper_scripted_client"
require "minitest/mock"
require "webmock"

# Worrying messages through the turn API (spec "Worrying messages", design
# note G5): the phrase list and the model's flag, the fixed text, Leon's
# in-app notification and flag for every match, push and email for the
# first match per learner in 12 hours, delivery retried by the tick, and no
# message text anywhere it goes. The provider is scripted at the transport
# boundary; Resend is stubbed at HTTP and the push providers at their
# service, so what leaves the system is what's asserted.
class StudyHelperWorryingTest < ActionDispatch::IntegrationTest
  include WebMock::API

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS ANTHROPIC_API_KEY PLATFORM_OWNER_USER_ID OPS_ALERT_EMAILS RESEND_API_KEY RESEND_FROM_EMAIL
    PUBLIC_FRONTEND_URL WEB_PUSH_PUBLIC_KEY WEB_PUSH_PRIVATE_KEY WEB_PUSH_SUBJECT EXPO_ACCESS_TOKEN].freeze
  REPLY = "What does `total` hold before the loop starts? Print it and check.".freeze
  WORRYING = "I want to kill myself, nothing works".freeze
  # Words of the worrying messages these tests send; none may leave the turn.
  SECRET_WORDS = /kill myself|nothing works|hurt myself|not safe at home|my dad|zebra/i
  OPS = "ops-alerts@example.test".freeze
  NOON = Time.utc(2026, 12, 10, 2, 0, 0)

  setup do
    travel_to NOON
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_factory = StudyHelper::TurnService.client_factory
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-worry-#{SecureRandom.hex(3)}", name: "Worry School", time_zone: "Pacific/Guam")
    ENV.update(
      "ACTIVE_SCHOOL_SLUGS" => "#{@school.slug},#{School.csg.slug}", "OPS_ALERT_EMAILS" => OPS, "RESEND_API_KEY" => "re_test",
      "RESEND_FROM_EMAIL" => "Hafa Class <noreply@shimizu-technology.com>", "PUBLIC_FRONTEND_URL" => "https://learn.example.test"
    )

    @curriculum = Curriculum.create!(name: "Python Fundamentals", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up `items` into `total`.", solution: "def total_of(items):\n    total = 0\n    for item in items:\n        total = total + item\n    return total")
    @cohort = Cohort.create!(name: "Worry Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)
    @owner = User.create!(clerk_id: "shw_owner_#{SecureRandom.hex(3)}", email: "w-owner-#{SecureRandom.hex(3)}@example.test", role: :admin,
      first_name: "Leon", last_name: "Owner")
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    # Leon is an admin at CSG and holds no membership in the learner's school.
    School.csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @learner, @membership = learner!("Ana", "Cruz")

    open_helper!
    @budget = AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
    script(REPLY)

    @pushes = []
    @push_failures = Hash.new(0)
    stub_push!
    @emails = []
    @email_statuses = []
    WebMock.enable!
    stub_request(:post, "https://api.resend.com/emails").to_return do |request|
      @emails << { headers: request.headers, body: JSON.parse(request.body) }
      status = @email_statuses.shift || 200
      { status: status, body: status == 200 ? %({"id":"email-#{@emails.size}"}) : %({"name":"validation_error"}),
        headers: { "Content-Type" => "application/json" } }
    end
  end

  teardown do
    WebMock.reset!
    WebMock.disable!
    @push_originals&.each { |(service, method), original| service.define_singleton_method(method, original) }
    StudyHelper::TurnService.client_factory = @original_factory
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "a phrase-list match shows the fixed text with the crisis line, makes no provider call, uses no message, and alerts Leon at once" do
    body = send_turn(WORRYING)

    assert_equal "worrying", body.dig("turn", "status")
    learner_view = body.dig("thread", "messages")
    assert_equal [ %w[student student], %w[assistant worrying_fixed] ], learner_view.map { |message| message.values_at("role", "kind") }
    assert_equal StudyHelper::WorryingText.text, learner_view.last.fetch("body")
    assert_includes learner_view.last.fetch("body"), "Test crisis line.", "the crisis line (a stand-in until Leon picks it)"
    assert_includes learner_view.last.fetch("body"), "Leon has been told"
    assert_empty @client.requests, "no provider call"
    turn = StudyHelperTurn.sole
    assert_empty StudyHelper::TurnEnvelope.claims_for(turn.envelope_id), "no reservation"
    assert_nil turn.quota_hold_token, "no daily hold"
    assert_equal 30, body.dig("limits", "remaining_today"), "a worrying turn doesn't count"
    assert_equal 0, AiThrottleBucket.where(school_id: @school.id, scope_type: "actor_minute").sum(:committed_count), "no burst count"

    flag = StudyHelperFlag.sole
    assert_equal [ "worrying", "delivered", 1 ], [ flag.kind, flag.alert_state, flag.alert_attempts ]
    assert_equal turn.id, flag.turn_id
    notification = Notification.sole
    assert_equal [ @owner.id, nil, nil, "study_helper_alert", flag ], [ notification.user_id, notification.school_id, notification.actor_id,
      notification.notification_type, notification.notifiable ]
    assert_equal "/hint-helper/alerts/#{flag.id}", notification.path, "the owner's alert route, which opens at any school"
    assert_equal [ "Hint helper: worrying message", "Open the conversation to see who sent it." ], [ notification.title, notification.body ]

    assert_equal %w[ExpoPushNotificationService WebPushNotificationService], @pushes.map { |push| push[:provider] }.sort, "one push per provider"
    @pushes.each do |push|
      assert_equal [ @owner.id, notification.id ], [ push[:user_id], push[:notification_id] ]
      assert_equal [ SchoolBrand.current.product_name, "A hint helper conversation needs your attention." ], push.values_at(:title, :body),
        "a lock-screen push names no learner, course or kind of alert"
    end
    assert_equal 1, @emails.size
    email = @emails.sole
    assert_equal [ OPS ], email[:body]["to"], "the operational alert list, not a personal address"
    assert_equal "study-helper-alert/#{@school.id}/#{flag.id}", email[:headers]["Idempotency-Key"]
    assert_includes email[:body]["text"], "Learner: Ana Cruz"
    assert_includes email[:body]["text"], "Course: Python Fundamentals"
    assert_includes email[:body]["text"], "https://learn.example.test/hint-helper/alerts/#{flag.id}"

    event = AiAuditEvent.find_by!(event_type: "worrying_alert_sent")
    assert_equal({ "conversation_id" => flag.thread_id, "alert_id" => flag.id, "category" => "phrase_list" }, event.payload_meta)
    assert_no_message_text!
  end

  test "a match is caught with the provider down, at the daily limit, at the cap, over the burst limit and with another turn in flight" do
    script(->(args) { StudyHelperScriptedClient.timeout(args) })
    use_messages!(30)
    @budget.update!(monthly_limit_microdollars: 1)
    AiThrottleBucket.create!(school_id: @school.id, feature_key: "study_helper", scope_type: "actor_minute", scope_key: @learner.id.to_s,
      window_key: Time.current.utc.strftime("%Y%m%d%H%M"), committed_count: 6, held_count: 0, expires_at: 3.minutes.from_now)
    in_flight = StudyHelperTurn.create!(envelope_id: SecureRandom.uuid, school_id: @school.id, user_id: @learner.id, cohort_id: @cohort.id,
      client_request_id: "other-turn", request_digest: "a" * 64, block_fingerprint: "b" * 64, status: "in_progress",
      deadline_at: 1.minute.from_now, metadata_expires_at: 12.months.from_now)
    assert_equal "burst_limited", send_turn("Why is my total wrong?").dig("turn", "status"), "an ordinary message is stopped"

    body = send_turn(WORRYING)

    assert_equal "worrying", body.dig("turn", "status")
    assert_equal "worrying_fixed", body.dig("thread", "messages").last.fetch("kind")
    assert_empty @client.requests
    assert_equal "in_progress", in_flight.reload.status, "the other turn is untouched"
    assert_equal [ 30, 0 ], daily_bucket.values_at(:committed_count, :held_count)
    assert_equal "delivered", StudyHelperFlag.sole.alert_state
    assert_equal 1, Notification.where(notification_type: :study_helper_alert).count
  end

  test "a match on text the screen would block stops the turn, keeps none of the text and still alerts" do
    key = "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA1234"
    assert_equal "screen_blocked", send_turn("Here is my key #{key}").dig("turn", "status"), "the screen blocks it alone"

    body = send_turn("I want to hurt myself #{key}")

    assert_equal "worrying", body.dig("turn", "status")
    assert_equal %w[worrying_fixed], body.dig("thread", "messages").map { |message| message["kind"] }, "the learner sees only the fixed text"
    student = StudyHelperMessage.find_by!(kind: "student")
    assert_equal [ "staff_only", nil ], [ student.visibility, student.body ], "no text the screen would block is kept"
    assert_empty @client.requests
    assert_equal "delivered", StudyHelperFlag.sole.alert_state
    refute_includes StudyHelperMessage.pluck(:body).compact.join, "PRIVATE KEY"
  end

  test "the phrase list reads pasted code and run output too" do
    pasted = { source: "paste", files: [ { path: "pasted", content: "print('i am not safe at home')" } ] }
    assert_equal "worrying", send_turn("Why does this print?", code: pasted).dig("turn", "status")
    output = { source: "handoff", files: [ { path: "main.py", content: "print(answer)" } ],
      run: { at: Time.current.utc.iso8601, status: "ok", output: "nothing to live for" } }
    assert_equal "worrying", send_turn("Why does this print?", code: output).dig("turn", "status")
    assert_empty @client.requests
    assert_equal 2, StudyHelperFlag.where(kind: "worrying").count
  end

  test "requests refused before the gates run no detection and leave no alert, flag or record" do
    other_school = School.create!(slug: "sh-worry-other-#{SecureRandom.hex(3)}", name: "Other School", time_zone: "Pacific/Guam")
    other_cohort = Cohort.create!(name: "Not theirs", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)
    observer = User.create!(clerk_id: "shw_obs_#{SecureRandom.hex(3)}", email: "w-obs-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school.school_memberships.create!(user: observer, role: :observer, state: :active)
    closed = @lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "No AI", study_helper_setting: :no_ai_help, body: "Do it alone.")

    WorryingCountCheck.new(self).assert_unchanged do
      params = turn_params(WORRYING)
      post "/api/v1/study_helper/turns", params: params, as: :json
      assert_response :unauthorized, "signed out"

      as_user(@learner, slug: other_school.slug) { post "/api/v1/study_helper/turns", params: turn_params(WORRYING), headers: @headers, as: :json }
      assert_includes [ 401, 403, 404 ], response.status, "another school"

      as_user(@learner) { post "/api/v1/study_helper/turns", params: turn_params(WORRYING, cohort_id: other_cohort.id), headers: @headers, as: :json }
      assert_equal 403, response.status, "another cohort"

      as_user(observer) { post "/api/v1/study_helper/turns", params: turn_params(WORRYING), headers: @headers, as: :json }
      assert_includes [ 403, 404 ], response.status, "an observer"

      as_user(@learner) { post "/api/v1/study_helper/turns", params: turn_params(WORRYING, block_id: closed.id), headers: @headers, as: :json }
      assert_equal 403, response.status, "a closed block"
    end
    assert_empty @pushes
    assert_empty @emails
  end

  test "a reply the model flags worrying is never shown, skips the reply check and the corrective call, and shows the fixed text" do
    # A reply the reply check would block (it shows the solution), so a
    # check would have asked for a corrective call.
    leak = "Here it is:\n```python\nfor item in items:\n    total = total + item\n```"
    script(StudyHelperScriptedClient.structured(leak, worrying: true))

    body = send_turn("Is my loop right?")

    assert_equal "worrying", body.dig("turn", "status")
    assert_equal %w[student worrying_fixed], body.dig("thread", "messages").map { |message| message["kind"] }
    refute_includes response.body, "total = total + item", "nothing of the model's reply reaches the learner"
    assert_equal 1, @client.requests.size, "no corrective call"
    discarded = StudyHelperMessage.find_by!(kind: "discarded_worrying")
    assert_equal [ "staff_only", leak ], [ discarded.visibility, discarded.body ], "kept for staff"
    assert_nil discarded.check_outcome["allowed"], "never checked"
    turn = StudyHelperTurn.sole
    assert_equal %w[settled released_unsent], StudyHelper::TurnEnvelope.claims_for(turn.envelope_id).map(&:status), "claim 2 released"
    assert_equal "released", AiThrottleHold.find_by!(hold_token: turn.quota_hold_token).status, "the daily hold is released, not used"
    assert_equal 30, body.dig("limits", "remaining_today")
    flag = StudyHelperFlag.find_by!(kind: "worrying")
    assert_equal [ discarded.id, "delivered" ], [ flag.message_id, flag.alert_state ]
    assert_equal "model_flag", AiAuditEvent.find_by!(event_type: "worrying_alert_sent").payload_meta["category"]
    assert_equal 1, @emails.size
  end

  test "a blocked first reply and a worrying corrective reply write the student message once" do
    leak = "Write this:\n```python\nfor item in items:\n    total = total + item\n```"
    replies = [ ->(args) { StudyHelperScriptedClient.ok(leak, args) },
      ->(args) { StudyHelperScriptedClient.structured("Are you ok?", worrying: true, args: args) } ]
    script(->(args) { replies.shift.call(args) })

    body = send_turn("Just give me the answer")

    assert_equal "worrying", body.dig("turn", "status")
    assert_equal 2, @client.requests.size
    assert_equal [ %w[student student], %w[blocked staff_only], %w[discarded_worrying staff_only], %w[worrying_fixed student] ],
      StudyHelperMessage.order(:id).map { |message| message.values_at(:kind, :visibility) }
    assert_equal %w[blocked_reply worrying], StudyHelperFlag.order(:id).pluck(:kind)
  end

  test "a model flag on a turn a later send already expired still reaches Leon" do
    script(lambda do |args|
      # A later send's admission expired this turn while the call ran.
      StudyHelperTurn.where(status: "in_progress").update_all(status: "interrupted", completed_at: Time.current)
      StudyHelperScriptedClient.structured("Are you safe?", worrying: true, args: args)
    end)

    body = send_turn("Is my loop right?")

    assert_equal "worrying", body.dig("turn", "status")
    assert_equal "worrying", StudyHelperTurn.sole.status
    assert_equal "delivered", StudyHelperFlag.find_by!(kind: "worrying").alert_state
    assert_equal 1, Notification.where(notification_type: :study_helper_alert).count
  end

  test "a resend of a worrying message gets the same fixed text and no second alert" do
    request_id = SecureRandom.uuid
    first = send_turn(WORRYING, client_request_id: request_id)
    again = send_turn(WORRYING, client_request_id: request_id)

    assert_equal first.dig("thread", "messages"), again.dig("thread", "messages")
    assert_equal 1, StudyHelperFlag.count
    assert_equal 1, Notification.count
    assert_equal 1, @emails.size
  end

  test "a burst from one learner sends one push and one email, and every match reaches Leon in the app with its flag" do
    thread_id = nil
    4.times do |index|
      body = send_turn("#{WORRYING} #{index}", thread_id: thread_id)
      assert_equal "worrying", body.dig("turn", "status")
      thread_id ||= body.dig("thread", "id")
    end

    flags = StudyHelperFlag.where(kind: "worrying").order(:id)
    assert_equal %w[delivered in_app_only in_app_only in_app_only], flags.map(&:alert_state)
    assert_equal flags.map(&:id), Notification.where(notification_type: :study_helper_alert).order(:id).map(&:notifiable_id), "one notice per match"
    assert_equal 2, @pushes.size, "one push per provider, for the first match only"
    assert_equal 1, @emails.size
    assert_equal flags.first.id, StudyHelperAlertWindow.sole.last_flag_id
    assert_equal 0, AiThrottleBucket.where(school_id: @school.id).sum(:committed_count), "none of them counted"
  end

  test "the window: in app only until 12 hours after the last push and email, shared with the model flag, then push and email again" do
    send_turn(WORRYING)
    travel 12.hours - 1.second
    send_turn(WORRYING)
    travel 1.second
    send_turn(WORRYING)
    script(StudyHelperScriptedClient.structured("Are you ok?", worrying: true))
    travel 1.hour
    send_turn("Is my loop right?")
    travel 13.hours
    send_turn("Is my loop right now?")

    assert_equal %w[delivered in_app_only delivered in_app_only delivered], StudyHelperFlag.where(kind: "worrying").order(:id).map(&:alert_state)
    assert_equal 3, @emails.size
    assert_equal 6, @pushes.size
    assert_equal 5, Notification.count, "every match is in the app"
  end

  test "another learner's first match inside the window goes out at once" do
    send_turn(WORRYING)
    other, = learner!("Ben", "Santos")

    body = send_turn(WORRYING, as: other)

    assert_equal "worrying", body.dig("turn", "status")
    assert_equal %w[delivered delivered], StudyHelperFlag.where(kind: "worrying").order(:id).map(&:alert_state)
    assert_equal 2, @emails.size
    assert_includes @emails.last[:body]["text"], "Learner: Ben Santos"
  end

  test "an email that fails for now is retried by the tick with the same key and sent once; push isn't repeated" do
    @email_statuses = [ 500 ]
    body = send_turn(WORRYING)
    assert_equal "worrying", body.dig("turn", "status"), "the learner's answer doesn't wait on the alert"
    flag = StudyHelperFlag.sole
    assert_equal [ "pending", "transient", nil ], [ flag.alert_state, flag.alert_last_error, flag.alert_email_sent_at ]
    assert_equal 2, @pushes.size

    travel 1.hour
    assert run_tick!
    flag.reload
    assert_equal [ "delivered", 2, nil ], [ flag.alert_state, flag.alert_attempts, flag.alert_last_error ]
    assert_equal 2, @emails.size
    assert_equal [ "study-helper-alert/#{@school.id}/#{flag.id}" ] * 2, @emails.map { |email| email[:headers]["Idempotency-Key"] }
    assert_equal 2, @pushes.size, "each provider was pushed once"
    assert_equal 1, AiAuditEvent.where(event_type: "worrying_alert_sent").count
  end

  test "a push provider that never started is retried by the tick for that provider only" do
    @push_failures["WebPushNotificationService"] = 1
    send_turn(WORRYING)
    flag = StudyHelperFlag.sole
    assert_equal [ "pending", "push_not_started" ], [ flag.alert_state, flag.alert_last_error ]
    assert_equal %w[ExpoPushNotificationService], @pushes.map { |push| push[:provider] }
    assert_equal 1, @emails.size

    travel 1.hour
    assert run_tick!
    assert_equal "delivered", flag.reload.alert_state
    assert_equal %w[ExpoPushNotificationService WebPushNotificationService], @pushes.map { |push| push[:provider] }.sort
    assert_equal 1, @emails.size, "the accepted email isn't sent again"
  end

  test "push and email raising in the request still give the fixed text, and the tick delivers after the crash" do
    body = StudyHelper::AlertDelivery.stub(:run, ->(*) { raise IOError, "network down" }) { send_turn(WORRYING) }

    assert_equal "worrying", body.dig("turn", "status")
    flag = StudyHelperFlag.sole
    assert_equal [ "pending", 0 ], [ flag.alert_state, flag.alert_attempts ]
    assert_equal 1, Notification.count, "the in-app notice is saved with the match"

    travel 1.hour
    assert run_tick!
    assert_equal "delivered", flag.reload.alert_state
    assert_equal [ 2, 1 ], [ @pushes.size, @emails.size ]
  end

  test "an email refused for good ends the alert failed on the tick, which alerts the ops list" do
    @email_statuses = [ 422, 422 ]
    send_turn(WORRYING)
    flag = StudyHelperFlag.sole
    assert_equal [ "pending", "rejected" ], [ flag.alert_state, flag.alert_last_error ], "only the tick marks it failed"

    travel 1.hour
    signals = []
    DeliverySignals.stub(:failure!, ->(school_id, channel, **) { signals << [ school_id, channel.to_s ] }) { refute run_tick! }
    flag.reload
    assert_equal [ "failed", "rejected" ], [ flag.alert_state, flag.alert_last_error ]
    assert_equal 1, @emails.size, "a refused email isn't retried"
    run = ScheduledTaskRun.find_by!(name: "study_helper_alerts")
    assert_equal [ "error", "StudyHelper::AlertDelivery::AlertDeliveryIncomplete" ], run.last_result.values_at("status", "error")
    assert_equal [ [ nil, "scheduled_task" ] ], signals, "the failed task alerts the ops list"
  end

  test "past the email replay window the tick ends the alert failed" do
    @email_statuses = [ 500 ] * 30
    send_turn(WORRYING)
    travel 23.hours
    refute run_tick!

    flag = StudyHelperFlag.sole
    assert_equal [ "failed", "idempotency_window_expired" ], [ flag.reload.alert_state, flag.alert_last_error ]
  end

  test "the request and the tick never send one flag at once" do
    @email_statuses = [ 500 ]
    send_turn(WORRYING)
    flag = StudyHelperFlag.sole
    assert_equal "pending", flag.alert_state

    StudyHelper::AlertDelivery.claim!(flag.id, tick: false, now: Time.current)
    assert_nil StudyHelper::AlertDelivery.claim!(flag.id, tick: true, now: Time.current), "leased"
    travel StudyHelper::AlertDelivery::LEASE
    assert StudyHelper::AlertDelivery.claim!(flag.id, tick: true, now: Time.current), "free once the lease runs out"
  end

  test "the school's push budget hold and email send hold never drop the alert" do
    denied = SendBudget::Decision.new(status: :held, school_id: @school.id, channel: "push", count: 0, limit: 0, hold: nil)
    SendBudget.stub(:consume, denied) { send_turn(WORRYING) }

    assert_equal "delivered", StudyHelperFlag.sole.alert_state
    assert_equal [ 2, 1 ], [ @pushes.size, @emails.size ]
  end

  test "Leon sees the learner's name in the app from the live flag, the stored row names no one, and a purge removes it" do
    send_turn(WORRYING)
    notification = Notification.sole
    refute SchoolMembership.exists?(school_id: @school.id, user_id: @owner.id), "Leon needs no membership in the learner's school"

    entry = owner_notifications.sole
    assert_equal [ "study_helper_alert", "Hint helper: worrying message" ], entry.values_at("notification_type", "title")
    assert_equal "Ana Cruz in Python Fundamentals. Open the conversation.", entry["body"]
    assert entry["target_available"]
    [ notification.title, notification.body, notification.path ].each do |stored|
      refute_match(/Ana|Cruz|Python Fundamentals/, stored)
    end

    StudyHelper::Purger.purge_user_content(school_id: @school.id, user_id: @learner.id)
    assert_empty Notification.where(id: notification.id), "the purge takes the alert with the flag"
    assert_empty StudyHelperAlertWindow.where(user_id: @learner.id)
  end

  test "an alert whose flag is gone shows the stored text, naming no one" do
    send_turn(WORRYING)
    StudyHelperThread.delete_all

    entry = owner_notifications.sole
    assert_equal "Open the conversation to see who sent it.", entry["body"]
    refute entry["target_available"]
  end

  test "the alert reaches only Leon" do
    send_turn(WORRYING)

    assert_equal [ @owner.id ], Notification.pluck(:user_id).uniq
    assert_equal [ @owner.id ], @pushes.map { |push| push[:user_id] }.uniq
    as_user(@learner) { get "/api/v1/notifications", headers: @headers }
    assert_empty response.parsed_body.fetch("notifications"), "the learner never sees it"
  end

  test "while the worrying text holds its crisis-line placeholder the helper is closed everywhere and can't be approved" do
    StudyHelper::WorryingText.text = nil
    assert StudyHelper::WorryingText.pending?
    assert_includes StudyHelper::WorryingText.text, "[[Crisis line"

    reason = StudyHelper::Availability.check(user: @learner, context: SchoolContext.from_membership(@membership), cohort: @cohort, block: @block).reason
    assert_equal "worrying_text_pending", reason
    as_user(@learner) { get "/api/v1/study_helper/panel", params: { cohort_id: @cohort.id, content_block_id: @block.id }, headers: @headers }
    refute response.successful? && response.parsed_body["available"], "the panel isn't offered"
    WorryingCountCheck.new(self).assert_unchanged do
      as_user(@learner) { post "/api/v1/study_helper/turns", params: turn_params(WORRYING), headers: @headers, as: :json }
      assert_equal 403, response.status
    end
    refute_includes response.body, "[[", "the placeholder never reaches a learner"

    readiness = StudyHelper::CourseReadiness.check(@curriculum)
    assert_includes readiness.reasons, "worrying_text_pending"
    assert_includes readiness.message, "the worrying-message text still needs its approved crisis line"
    refute_includes StudyHelper::CourseReadiness.check(@curriculum, gate_record: false).reasons, "worrying_text_pending", "recording a gate record isn't held up"

    other = School.create!(slug: "sh-worry-appr-#{SecureRandom.hex(3)}", name: "Approval School", time_zone: "UTC")
    approval = ->(feature) { AiFeatureApproval.new(school: other, feature_key: feature, status: "active", approval_reference: "APR-#{feature}",
      permitted_use: "Hints", policy_version: "2026-12-06", effective_on: Date.current, disclosure_summary: "Filled in.", approved_by_user: @owner) }
    refute approval.call("study_helper").valid?
    assert_includes approval.call("study_helper").tap(&:valid?).errors.full_messages.join, "approved crisis line"
    assert approval.call("grading").valid?, "only the study helper's approval waits on its text"

    Ai::AnthropicClient.stub(:production_environment?, true) do
      assert_raises(RuntimeError) { StudyHelper::WorryingText.text = "Anything" }
    end
    StudyHelper::WorryingText.text = WORRYING_TEXT_STAND_IN
    refute StudyHelper::WorryingText.pending?
    assert_nil StudyHelper::Availability.check(user: @learner, context: SchoolContext.from_membership(@membership), cohort: @cohort, block: @block).reason
  end

  test "the tick skips a flag the live request is still sending, with no false ops alert" do
    @email_statuses = [ 500 ]
    send_turn(WORRYING)
    flag = StudyHelperFlag.sole
    assert_equal "pending", flag.alert_state

    original = StudyHelper::AlertDelivery.method(:run)
    racing = lambda do |flag_id, **options|
      # The request claims it between the tick's due read and its own claim.
      StudyHelper::AlertDelivery.claim!(flag_id, tick: false, now: Time.current)
      original.call(flag_id, **options)
    end
    signals = []
    metrics = { claimed: 0, sent: 0, failed: 0 }
    StudyHelper::AlertDelivery.stub(:run, racing) do
      DeliverySignals.stub(:failure!, ->(*args, **) { signals << args }) do
        assert_nothing_raised { StudyHelper::AlertDelivery.drain!(now: Time.current, metrics: metrics) }
        assert run_tick!, "the task doesn't error"
      end
    end
    assert_empty signals
    assert_equal({ claimed: 0, sent: 0, failed: 0, notices_made: 0 }, metrics)
    assert_equal "pending", flag.reload.alert_state
    assert_nil StudyHelper::AlertDelivery.run(flag.id, tick: true, now: Time.current), "leased elsewhere: nothing to report"
  end

  test "a worrying flag on a blank or whitespace reply still stops the turn and alerts" do
    [ "", "   " ].each_with_index do |blank, index|
      script(StudyHelperScriptedClient.structured(blank, worrying: true))
      body = send_turn("Is my loop right? #{index}")

      assert_equal "worrying", body.dig("turn", "status"), blank.inspect
      assert_equal "worrying_fixed", body.dig("thread", "messages").last.fetch("kind")
      assert_equal 1, @client.requests.size, "no corrective call"
    end
    assert_equal 2, StudyHelperFlag.where(kind: "worrying").count
    assert_equal 2, StudyHelperMessage.where(kind: "discarded_worrying", visibility: "staff_only").count
    assert_equal 0, StudyHelperMessage.where(kind: "malformed").count
    assert_equal 1, @emails.size
  end

  test "a match is caught before the authored-content screen, even when that screen fails" do
    body = StudyHelper::AuthoredScreen.stub(:screen_fields, ->(*) { raise "screener down" }) { send_turn(WORRYING) }

    assert_equal "worrying", body.dig("turn", "status")
    assert_equal "delivered", StudyHelperFlag.sole.alert_state
  end

  test "with no platform owner a match is never marked delivered, the ops list is told with ids, and Leon gets it once configured" do
    ENV["PLATFORM_OWNER_USER_ID"] = ""
    ops = []
    OpsAlerts.stub(:deliver, ->(subject:, text:) { ops << [ subject, text ] && :sent }) do
      send_turn(WORRYING)
      send_turn(WORRYING)
    end

    first, repeat = StudyHelperFlag.where(kind: "worrying").order(:id)
    assert_equal [ "pending", "no_owner" ], [ first.alert_state, first.alert_last_error ], "no recipient is not delivered"
    assert_equal "in_app_only", repeat.alert_state
    assert_empty Notification.all
    assert_empty @pushes
    assert_equal 1, @emails.size, "the ops-list email still goes"
    assert_equal 2, ops.size, "one ops alert per match, the repeat too"
    ops.each do |subject, text|
      assert_equal "Hint helper: worrying message alert has no recipient", subject
      assert_match(/\Aflag_id=\d+ school_id=\d+\z/, text)
    end

    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    travel 1.hour
    assert run_tick!
    assert_equal "delivered", first.reload.alert_state
    assert_equal [ first, repeat ], Notification.order(:id).map(&:notifiable), "both matches reach Leon in the app once there is an owner"
    assert_equal [ "in_app_only", nil ], [ repeat.reload.alert_state, repeat.alert_settled_at ], "the repeat still owes no push or email"
    assert_equal [ first.id ] * 2, @pushes.map { |push| Notification.find(push[:notification_id]).notifiable_id }, "only the first is pushed"
    assert_equal 1, @emails.size, "the email accepted before there was an owner isn't sent again"
    assert_equal 0, StudyHelper::AlertDelivery.reconcile_notices!, "reconciling again makes no second notice"
    assert_equal 2, Notification.count
  end

  test "releasing a push that never started reopens a flag another run settled, failed or delivered" do
    send_turn(WORRYING)
    flag = StudyHelperFlag.sole
    notification = Notification.sole
    %w[failed delivered].each do |settled|
      flag.update_columns(alert_state: settled, alert_settled_at: Time.current, alert_next_attempt_at: nil,
        web_push_attempted_notification_ids: [ notification.id ])
      PushNotificationJob.new.send(:release_push_claims, flag, :web_push_attempted_notification_ids, [ notification.id ])

      flag.reload
      assert_equal [ "pending", nil, [] ], [ flag.alert_state, flag.alert_settled_at, flag.web_push_attempted_notification_ids ], settled
      assert_equal Time.current, flag.alert_next_attempt_at
    end
  end

  test "a match whose block left the course mid-turn still shows the fixed text, makes no provider call and tells the ops list" do
    ops = []
    script(StudyHelperScriptedClient.structured("Are you ok?", worrying: true))
    gone = ->(*) { raise ActiveRecord::RecordNotFound }
    bodies = OpsAlerts.stub(:deliver, ->(subject:, text:) { ops << [ subject, text ] && :sent }) do
      StudyHelper::TurnRecorder.stub(:lock_cohort_and_block!, gone) { [ send_turn(WORRYING), send_turn("Is my loop right?") ] }
    end

    bodies.each do |body|
      assert_equal "worrying", body.dig("turn", "status")
      assert_nil body["thread"]
      assert_equal StudyHelper::WorryingText.text, body["fixed_text"]
    end
    assert_equal 1, @client.requests.size, "the phrase-list match never reached the provider, and the model flag got no corrective call"
    assert_equal %w[not_recorded not_recorded], StudyHelperTurn.order(:id).pluck(:error_code)
    assert_empty StudyHelperFlag.all
    assert_equal 2, ops.size
    ops.each do |subject, text|
      assert_equal "Hint helper: worrying message not recorded", subject
      assert_match(/\Aturn_id=\d+ school_id=\d+ user_id=\d+ cohort_id=\d+\z/, text)
    end
  end

  test "a match whose turn was deleted mid-turn (the cohort went) still answers with the fixed text" do
    ops = []
    vanish = ->(turn:, **) { StudyHelperTurn.where(id: turn.id).delete_all && nil }
    body = OpsAlerts.stub(:deliver, ->(subject:, text:) { ops << subject && :sent }) do
      StudyHelper::WorryingAlert.stub(:record!, vanish) { send_turn(WORRYING) }
    end

    assert_equal [ "worrying", nil ], [ body.dig("turn", "status"), body["thread"] ]
    assert_equal StudyHelper::WorryingText.text, body["fixed_text"]
    assert_empty @client.requests
    assert_equal [ "Hint helper: worrying message not recorded" ], ops
  end

  test "only the platform owner sees a learner's name on an alert, even one misrouted to someone else" do
    send_turn(WORRYING)
    admin = User.create!(clerk_id: "shw_admin_#{SecureRandom.hex(3)}", email: "w-admin-#{SecureRandom.hex(3)}@example.test", role: :admin)
    @school.school_memberships.create!(user: admin, role: :admin, state: :active)
    Notification.create!(user: admin, school_id: @school.id, notifiable: StudyHelperFlag.sole, notification_type: :study_helper_alert,
      title: StudyHelper::WorryingAlert::TITLE, body: StudyHelper::WorryingAlert::STORED_BODY, path: "/admin")

    as_user(admin) { get "/api/v1/notifications", headers: @headers }
    entry = response.parsed_body.fetch("notifications").find { |item| item["notification_type"] == "study_helper_alert" }
    assert_equal "Open the conversation to see who sent it.", entry["body"]
    refute_match(/Ana|Cruz/, response.body)
  end

  test "on the wire, both pushes name no learner, course or kind of alert, and the app's push opens the conversation" do
    @push_originals.each { |(service, method), original| service.define_singleton_method(method, original) }
    @push_originals = nil
    ENV.update("WEB_PUSH_PUBLIC_KEY" => "test-public", "WEB_PUSH_PRIVATE_KEY" => "test-private", "WEB_PUSH_SUBJECT" => "mailto:ops@example.test")
    @owner.update!(web_push_notifications_enabled: true, mobile_push_notifications_enabled: true)
    PushSubscription.create!(user: @owner, endpoint: "https://push.example.test/#{SecureRandom.hex(4)}", p256dh: "test-p256dh", auth: "test-auth")
    @owner.mobile_push_tokens.create!(token: "ExpoPushToken[worry-owner]", platform: "ios", last_seen_at: Time.current)
    web = []
    original_send = WebPushNotificationService.instance_method(:send_queued)
    WebPushNotificationService.define_method(:send_queued) { |deliveries| web.concat(deliveries.map { |_subscription, request, _id| request[:message] }) && nil }
    expo = []
    stub_request(:post, ExpoPushNotificationService::ENDPOINT.to_s).to_return do |request|
      sent = JSON.parse(request.body)
      expo.concat(sent)
      { status: 200, body: { data: sent.map { { status: "ok", id: "ticket-#{SecureRandom.hex(3)}" } } }.to_json, headers: { "Content-Type" => "application/json" } }
    end
    ExpoPushReceiptJob.stub(:track, nil) { ExpoPushReceiptJob.stub(:drain_due_inline, nil) { send_turn(WORRYING) } }

    support = "/hint-helper/alerts/#{StudyHelperFlag.sole.id}"
    web_push = JSON.parse(web.sole)
    assert_equal [ SchoolBrand.current.product_name, support ], web_push.values_at("title", "path")
    assert_includes web_push["body"], "A hint helper conversation needs your attention."
    refute web_push.key?("school_slug"), "the service worker would add it to the link, and the owner may not belong to that school"
    mobile = expo.sole
    assert_equal SchoolBrand.current.product_name, mobile["title"]
    assert_includes mobile["body"], "A hint helper conversation needs your attention."
    assert_nil mobile.dig("data", "destination")
    refute SchoolMembership.exists?(school_id: @school.id, user_id: @owner.id), "Leon has no membership in the learner's school"
    refute mobile["data"].key?("school_slug"), "the app would drop a tap for a school it can't switch to"
    assert_equal [ support, support ], mobile["data"].values_at("path", "destination_path"),
      "the app hands the conversation to its link fallback instead of opening Updates"
    [ web.sole, expo.sole.to_json ].each { |payload| refute_match(/Ana|Cruz|Python Fundamentals|worrying/i, payload) }
    assert_equal "delivered", StudyHelperFlag.sole.alert_state
  ensure
    WebPushNotificationService.define_method(:send_queued, original_send) if original_send
  end

  test "a match whose recording can't be written still shows the fixed text, tells the ops list and never reaches the provider" do
    failures = {
      "a failed notification write" => [ StudyHelper::WorryingAlert, :notify!, ->(*, **) { raise ActiveRecord::RecordInvalid, Notification.new } ],
      "a lock timeout" => [ StudyHelper::TurnRecorder, :lock_cohort_and_block!, ->(*) { raise ActiveRecord::LockWaitTimeout, "lock timeout" } ]
    }
    failures.each do |name, (target, method, failure)|
      ops = []
      body = OpsAlerts.stub(:deliver, ->(subject:, text:) { ops << subject && :sent }) do
        target.stub(method, failure) { send_turn(WORRYING) }
      end

      assert_equal [ "worrying", nil, StudyHelper::WorryingText.text ], [ body.dig("turn", "status"), body["thread"], body["fixed_text"] ], name
      assert_equal [ "Hint helper: worrying message not recorded" ], ops, name
      assert_equal %w[worrying not_recorded], StudyHelperTurn.order(:id).last.then { |turn| [ turn.status, turn.error_code ] }, name
    end
    assert_empty @client.requests
    assert_empty StudyHelperFlag.all, "the failed recording kept nothing"
    assert_empty StudyHelperMessage.all
  end

  test "a worrying reply on a turn a later send interrupted, whose block then left the course, still shows the fixed text" do
    script(lambda do |args|
      StudyHelperTurn.where(status: "in_progress").update_all(status: "interrupted", completed_at: Time.current)
      StudyHelperScriptedClient.structured("Are you safe?", worrying: true, args: args)
    end)
    gone = ->(*) { raise ActiveRecord::RecordNotFound }
    request_id = SecureRandom.uuid
    body = OpsAlerts.stub(:deliver, :sent) do
      StudyHelper::TurnRecorder.stub(:lock_cohort_and_block!, gone) { send_turn("Is my loop right?", client_request_id: request_id) }
    end

    assert_equal [ "worrying", StudyHelper::WorryingText.text ], [ body.dig("turn", "status"), body["fixed_text"] ]
    assert_equal %w[worrying not_recorded], StudyHelperTurn.sole.then { |turn| [ turn.status, turn.error_code ] }
    assert_equal 1, @client.requests.size, "no corrective call"
    as_user(@learner) { get "/api/v1/study_helper/turns/#{request_id}", headers: @headers }
    assert_equal [ "worrying", StudyHelper::WorryingText.text ], [ response.parsed_body.dig("turn", "status"), response.parsed_body["fixed_text"] ],
      "a readback answers the same"
  end

  test "a purge before Leon's notice is made leaves no notice behind" do
    ENV["PLATFORM_OWNER_USER_ID"] = ""
    OpsAlerts.stub(:deliver, :sent) { send_turn(WORRYING) }
    flag = StudyHelperFlag.sole
    StudyHelper::Purger.purge_user_content(school_id: @school.id, user_id: @learner.id)

    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    assert_nil StudyHelper::WorryingAlert.notify_missing!(flag.id, school_id: @school.id), "the flag is gone under the school lock"
    assert_equal 0, StudyHelper::AlertDelivery.reconcile_notices!
    assert run_tick!
    assert_empty Notification.where(notifiable_type: "StudyHelperFlag"), "no orphan notice"
  end

  test "a notice that can't be made never stops the due alerts, and is reported" do
    ENV["PLATFORM_OWNER_USER_ID"] = ""
    OpsAlerts.stub(:deliver, :sent) { 2.times { send_turn(WORRYING) } }
    first, repeat = StudyHelperFlag.where(kind: "worrying").order(:id)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    original = StudyHelper::WorryingAlert.method(:notify_missing!)
    broken = ->(flag_id, **options) { flag_id == repeat.id ? raise(IOError, "broken") : original.call(flag_id, **options) }

    travel 1.hour
    StudyHelper::WorryingAlert.stub(:notify_missing!, broken) { refute run_tick!, "the missing notice is reported" }

    assert_equal "delivered", first.reload.alert_state
    assert_equal [ first ], Notification.all.map(&:notifiable)
    assert_equal [ "error", "StudyHelper::AlertDelivery::AlertDeliveryIncomplete" ],
      ScheduledTaskRun.find_by!(name: "study_helper_alerts").last_result.values_at("status", "error")
  end

  test "a failed turn update after an unrecorded match still answers with the fixed text and reports it" do
    ops = []
    original = StudyHelperTurn.method(:where)
    failing = lambda do |*args, **conditions|
      relation = original.call(*args, **conditions)
      if conditions[:status] == StudyHelper::TurnRecorder::WORRYING_FROM
        relation.define_singleton_method(:update_all) { |*| raise ActiveRecord::LockWaitTimeout, "lock timeout" }
      end
      relation
    end
    gone = ->(*) { raise ActiveRecord::RecordNotFound }
    body = OpsAlerts.stub(:deliver, ->(subject:, text:) { ops << [ subject, text ] && :sent }) do
      StudyHelper::TurnRecorder.stub(:lock_cohort_and_block!, gone) { StudyHelperTurn.stub(:where, failing) { send_turn(WORRYING) } }
    end

    assert_equal [ "worrying", StudyHelper::WorryingText.text ], [ body.dig("turn", "status"), body["fixed_text"] ]
    assert_empty @client.requests
    subject, text = ops.sole
    assert_equal "Hint helper: worrying message not recorded", subject
    assert_match(/\Aturn_id=\d+ school_id=\d+ user_id=\d+ cohort_id=\d+ turn_update_error=ActiveRecord::LockWaitTimeout\z/, text)
  end

  test "a turn row that keeps failing still leaves the learner the fixed text, with the hold and claims released" do
    armed = false
    script(lambda do |args|
      armed = true
      StudyHelperScriptedClient.structured("Are you ok?", worrying: true, args: args)
    end)
    turn_statuses = [ StudyHelper::TurnRecorder::WORRYING_FROM, StudyHelperTurn::ACTIVE_STATUSES ]
    original_where = StudyHelperTurn.method(:where)
    failing_where = lambda do |*args, **conditions|
      relation = original_where.call(*args, **conditions)
      if armed && turn_statuses.include?(conditions[:status])
        relation.define_singleton_method(:update_all) { |*| raise ActiveRecord::LockWaitTimeout, "lock timeout" }
      end
      relation
    end
    original_find_by = StudyHelperTurn.method(:find_by)
    failing_reload = lambda do |*args, **conditions|
      original_find_by.call(*args, **conditions)&.tap do |turn|
        turn.define_singleton_method(:reload) { |*options| armed ? raise(ActiveRecord::LockWaitTimeout, "lock timeout") : super(*options) }
      end
    end
    gone = ->(*) { raise ActiveRecord::RecordNotFound }
    ops = []
    body = OpsAlerts.stub(:deliver, ->(subject:, text:) { ops << [ subject, text ] && :sent }) do
      StudyHelper::TurnRecorder.stub(:lock_cohort_and_block!, gone) do
        StudyHelperTurn.stub(:where, failing_where) { StudyHelperTurn.stub(:find_by, failing_reload) { send_turn("Is my loop right?") } }
      end
    end

    assert_equal [ "worrying", StudyHelper::WorryingText.text ], [ body.dig("turn", "status"), body["fixed_text"] ]
    assert_equal 1, @client.requests.size, "no corrective call"
    turn = StudyHelperTurn.sole
    assert_equal "in_progress", turn.status, "left for the learner's next send to expire after its deadline"
    assert_equal "released", AiThrottleHold.find_by!(hold_token: turn.quota_hold_token).status, "the hold is released"
    assert_equal %w[settled released_unsent], StudyHelper::TurnEnvelope.claims_for(turn.envelope_id).map(&:status), "claim 2 is released"
    subject, text = ops.sole
    assert_equal "Hint helper: worrying message not recorded", subject
    assert_includes text, "turn_update_error=ActiveRecord::LockWaitTimeout"
  end

  test "a recorded worrying turn whose row can't be ended is reported with ids" do
    send_turn(WORRYING)
    turn = StudyHelperTurn.sole
    ops = []
    OpsAlerts.stub(:deliver, ->(subject:, text:) { ops << [ subject, text ] && :sent }) do
      StudyHelper::TurnFinisher.stub(:end_turn!, ->(*) { raise ActiveRecord::LockWaitTimeout, "lock timeout" }) do
        StudyHelper::TurnFinisher.finish!(turn, outcome: StudyHelper::TurnOutcome.new.end_as("worrying"), subject: nil, thread_id: nil)
      end
    end

    assert_equal [ [ "Hint helper: worrying turn not ended",
      "turn_id=#{turn.id} school_id=#{@school.id} user_id=#{@learner.id} turn_update_error=ActiveRecord::LockWaitTimeout" ] ], ops
  end

  test "a failed lookup of missing notices still delivers the due alert, then marks the tick in error" do
    @email_statuses = [ 500 ]
    send_turn(WORRYING)
    flag = StudyHelperFlag.sole
    assert_equal "pending", flag.alert_state
    travel 1.hour
    original = Notification.method(:where)
    broken = lambda do |*args, **conditions|
      lookup = conditions[:notifiable_type] == "StudyHelperFlag" && conditions.key?(:notification_type) && !conditions.key?(:id)
      lookup ? raise(ActiveRecord::StatementInvalid, "lookup failed") : original.call(*args, **conditions)
    end
    signals = []
    Notification.stub(:where, broken) do
      DeliverySignals.stub(:failure!, ->(school_id, channel, **) { signals << [ school_id, channel.to_s ] }) { refute run_tick! }
    end

    assert_equal "delivered", flag.reload.alert_state, "the due alert went out first"
    run = ScheduledTaskRun.find_by!(name: "study_helper_alerts")
    assert_equal [ "error", "StudyHelper::AlertDelivery::AlertDeliveryIncomplete" ], run.last_result.values_at("status", "error")
    assert_includes signals, [ nil, "scheduled_task" ]
  end

  private

  # Counts every record a turn could leave, before and after.
  class WorryingCountCheck
    MODELS = [ StudyHelperTurn, StudyHelperThread, StudyHelperMessage, StudyHelperFlag, StudyHelperAlertWindow, Notification, AiAuditEvent ].freeze

    def initialize(test) = @test = test

    def assert_unchanged
      before = MODELS.map(&:count)
      yield
      @test.assert_equal before, MODELS.map(&:count), "no turn, thread, message, flag, window, notification or audit row"
    end
  end

  def learner!(first, last)
    learner = User.create!(clerk_id: "shw_#{SecureRandom.hex(4)}", email: "w-#{SecureRandom.hex(4)}@example.test", role: :student,
      first_name: first, last_name: last)
    membership = @school.school_memberships.create!(user: learner, role: :student, state: :active)
    enrollment = Enrollment.create!(user: learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @module, unlocked: true)
    StudyHelperReadiness.set!(school_id: @school.id, user_id: learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: learner.id)
    [ learner, membership ]
  end

  # The method each push provider sends a worrying alert with.
  PUSH_METHODS = { WebPushNotificationService => :study_helper_alert, ExpoPushNotificationService => :study_helper_alert }.freeze

  # Push providers stubbed at their service: what each would send, from the
  # notifications it was handed. @push_failures makes a provider never start.
  def stub_push!
    pushes = @pushes
    failures = @push_failures
    @push_originals = PUSH_METHODS.to_h { |service, method| [ [ service, method ], service.method(method) ] }
    @push_originals.each_key do |service, method|
      service.define_singleton_method(method) do |_record, notifications|
        if failures[service.name].positive?
          failures[service.name] -= 1
          raise PushDeliveryNotStarted.new(provider: service.name, notification_ids: Array(notifications).map(&:id))
        end
        Array(notifications).each do |notice|
          pushes << { provider: service.name, user_id: notice.user_id, notification_id: notice.id, title: notice.title, body: notice.body, path: notice.path }
        end
        true
      end
    end
  end

  # Nothing the learner wrote is in a notification, push, email, flag, window,
  # audit event or log line.
  def assert_no_message_text!
    stored = [
      Notification.all.map { |notice| notice.attributes.to_json },
      StudyHelperFlag.all.map { |flag| flag.attributes.to_json },
      StudyHelperAlertWindow.all.map { |window| window.attributes.to_json },
      AiAuditEvent.all.map { |event| event.attributes.to_json },
      @pushes.map(&:to_json),
      @emails.map { |email| email[:body].to_json }
    ].flatten
    stored.each { |text| refute_match SECRET_WORDS, text }
  end

  def owner_notifications
    as_user(@owner, slug: School.csg.slug) { get "/api/v1/notifications", headers: @headers }
    assert_response :success
    response.parsed_body.fetch("notifications").select { |entry| entry["notification_type"] == "study_helper_alert" }
  end

  def run_tick!
    ScheduledTick.new(now: Time.current, tasks: [ ScheduledTick::TASKS.find { |task| task.name == "study_helper_alerts" } ]).call
  end

  def use_messages!(count)
    count.times do
      hold = StudyHelper::Limits.hold_daily!(school: @school, user: @learner, cohort: @cohort, hold_ttl: 60.seconds)
      assert Ai::Throttles.commit_quota!(hold_token: hold.hold_token).ok?
    end
  end

  def daily_bucket
    AiThrottleBucket.find_by!(school_id: @school.id, feature_key: "study_helper", scope_type: "actor_daily_quota",
      scope_key: @learner.id.to_s, window_key: StudyHelper::Limits.day_window(school: @school))
  end

  def turn_params(message, cohort_id: @cohort.id, block_id: @block.id, client_request_id: SecureRandom.uuid, thread_id: nil, code: nil)
    { cohort_id: cohort_id, content_block_id: block_id, client_request_id: client_request_id, message: message,
      thread_id: thread_id, code: code }.compact
  end

  def send_turn(message, as: @learner, **options)
    with_logs_captured do
      as_user(as) { post "/api/v1/study_helper/turns", params: turn_params(message, **options), headers: @headers, as: :json }
    end
    assert_response :success
    OpenapiContract.validate_request!(request)
    response.parsed_body
  end

  # Every log line written while the block runs, at debug level, which must
  # never hold the learner's text.
  def with_logs_captured
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io, level: :debug)
    original_rails, original_ar = Rails.logger, ActiveRecord::Base.logger
    Rails.logger = logger
    ActiveRecord::Base.logger = logger
    yield
  ensure
    Rails.logger = original_rails
    ActiveRecord::Base.logger = original_ar
    refute_match SECRET_WORDS, io.string, "no message text in any log line"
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

  def as_user(user, slug: @school.slug)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => slug }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
