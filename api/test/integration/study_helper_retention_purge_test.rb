require "test_helper"
require "stringio"

# End-to-end scheduled retention purge for study helper records (p1.37; #707).
#
# Covers:
# - Boot registration of content (with retained_probe) and metadata purgers.
# - Content expiry (90 days, or a shorter school expiry): unreadable at
#   content_expires_at before the purge runs, then body, code_card and review
#   note nulled by ScheduledTick's ai_retention_purge with zero text in SQL logs.
# - Metadata expiry (12 months, or a shorter school expiry; 24 hours for alert
#   windows): unreadable at metadata_expires_at before the purge runs, then
#   deleted in turn -> review_mark -> thread -> flag -> counter -> alert_window
#   order (flags before counters), deleting worrying flag notifications without
#   touching unsettled spend holds.
# - After purge: help-request links show state "expired" ("Conversation
#   expired"), DM message cards show "Shared item unavailable", endpoints return
#   404 instead of erroring, and /privacy's retained_probe clears once content
#   is gone.
class StudyHelperRetentionPurgeTest < ActionDispatch::IntegrationTest
  include PurgerRegistrySnapshot

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  NOW = Time.utc(2026, 12, 10, 12, 0, 0)
  SECRET_BODY = "synthetic-canary-question-707".freeze
  SECRET_REPLY = "synthetic-canary-hint-707".freeze
  SECRET_BLOCKED = "synthetic-canary-blocked-707".freeze
  SECRET_CODE = "synthetic_canary_code_707 = 42".freeze
  SECRET_NOTE = "synthetic-canary-review-note-707".freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-ret-#{SecureRandom.hex(3)}", name: "Retention School", time_zone: "America/Chicago")
    @other_school = School.create!(slug: "sh-ret-b-#{SecureRandom.hex(3)}", name: "Other Retention School", time_zone: "Asia/Tokyo")
    [ @school, @other_school ].each do |school|
      SchoolCommunityPolicy.create!(
        school: school,
        version: "2026-12-01",
        privacy_url: "https://#{school.slug}.example.test/privacy",
        terms_url: "https://#{school.slug}.example.test/terms",
        deletion_url: "https://#{school.slug}.example.test/deletion"
      )
    end
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@other_school.slug}"

    @owner = member!(:admin, @school, first_name: "Owner")
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    @instructor = member!(:instructor, @school, first_name: "Instructor")
    @learner = member!(:student, @school, first_name: "Synthetic", last_name: "Learner")

    @curriculum = Curriculum.create!(name: "Synthetic Python", school_id: @school.id)
    @mod = CurriculumModule.create!(curriculum: @curriculum, name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @mod, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up items.", solution: "total = sum(items)"
    )
    @cohort = Cohort.create!(
      name: "Synthetic Cohort", curriculum: @curriculum, school_id: @school.id,
      start_date: NOW.to_date - 7, status: :active
    )
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @school.id)
    Enrollment.create!(user: @learner, cohort: @cohort, status: :active)
    @workspace = @cohort.workspace || Workspace.create!(
      name: "Ret WS", slug: "ret-ws-#{@cohort.id}", workspace_type: :cohort, cohort: @cohort, school_id: @school.id
    )

    @registries = purger_registries
    StudyHelper::Purger.register!
    travel_to NOW
  end

  teardown do
    travel_back
    restore_purger_registries(@registries)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "study helper purgers and retained probe are registered on boot" do
    assert Ai::OperatorPurger.registered_user_content_purgers.key?("study_helper")
    entry = Ai::RetentionPurger.registered_content_purgers["study_helper"]
    assert_not_nil entry
    assert_not_nil entry.retained_probe
    assert Ai::RetentionPurger.registered_metadata_purgers.key?("study_helper")
  end

  test "end-to-end scheduled purge with time travel enforces 24h, 90d content, and 12m metadata expiry while keeping tidy links and unsettled holds" do
    data = build_full_conversation!(at: NOW)
    # A second alert window created 10 minutes before the 24h check stays alive.
    other_learner = member!(:student, @school, first_name: "Recent")
    recent_window = StudyHelperAlertWindow.create!(
      school: @school, user: other_learner, last_claimed_at: NOW + 12.hours, last_flag: nil
    )

    # Unsettled spend hold on study_helper MUST survive every retention purge pass.
    ledger = AiSpendLedger.create!(
      school: @school, feature_key: "study_helper", billing_month: "2026-12",
      settled_microdollars: 0, held_microdollars: 64_000
    )
    open_hold = AiDispatchClaim.create!(
      school: @school, feature_key: "study_helper", turn_envelope_id: data[:turn].envelope_id,
      allocation_index: 1, claim_token: SecureRandom.uuid, billing_month: "2026-12",
      status: "ambiguous_hold", requester_user: @learner, subject_user: @learner, cohort: @cohort,
      model_id: Ai::AnthropicClient::MODEL_ID, prompt_version: "v1",
      price_schedule_version: Ai::Pricing::CURRENT_VERSION, reserved_microdollars: 64_000,
      metadata_expires_at: NOW + 12.months
    )

    # Revoked approval to verify /privacy retained_probe reflects unpurged content.
    AiFeatureApproval.create!(
      school: @school, feature_key: "study_helper", status: "revoked",
      approval_reference: "RET-1", permitted_use: "Study helper", policy_version: "v1",
      effective_on: NOW.to_date - 10, revoked_at: NOW - 1.day,
      disclosure_summary: "Retired study helper disclosure."
    )

    # --- T0: live content and metadata ---
    assert Ai::RetentionPurger.has_retained_content?(school_id: @school.id, feature_key: "study_helper", now: NOW)
    assert_not Ai::RetentionPurger.has_retained_content?(school_id: @other_school.id, feature_key: "study_helper", now: NOW)

    as_user(@instructor) { get "/api/v1/study_helper/conversations/#{data[:thread].id}", headers: @headers }
    assert_response :success
    assert_includes response.body, SECRET_BODY
    assert_includes response.body, SECRET_CODE

    as_user(@instructor) { get "/api/v1/help_requests/#{data[:help_request].id}", headers: @headers }
    assert_response :success
    assert_equal [ "available" ], response.parsed_body.dig("help_request", "conversation_links").map { |l| l["state"] }

    as_user(@instructor) { get "/api/v1/direct_conversations/#{data[:dm].id}", headers: @headers }
    assert_response :success
    dm_source = response.parsed_body.fetch("messages").first.fetch("source")
    assert_equal data[:thread].id, dm_source["id"]
    assert_equal "Sum a list", dm_source["title"]

    # --- T + 24h + 1m: alert window expires and is purged; recent window stays ---
    travel_to NOW + 24.hours + 1.minute
    assert run_retention_tick!(Time.current)
    assert_not StudyHelperAlertWindow.exists?(data[:alert_window].id), "24h alert window purged"
    assert StudyHelperAlertWindow.exists?(recent_window.id), "alert window under 24h stays"
    assert StudyHelperThread.exists?(data[:thread].id), "thread stays live"

    # --- T + 90d + 1m: content unreadable BEFORE purge, then nulled BY purge with zero text in SQL logs ---
    travel_to NOW + 90.days + 1.minute

    # Before purge: learner view, staff view, transcript, and weekly review hide expired content.
    as_user(@learner) { get "/api/v1/study_helper/threads/#{data[:thread].id}", headers: @headers }
    assert_response :success
    learner_msgs = response.parsed_body.dig("thread", "messages")
    assert learner_msgs.all? { |m| m["body"].nil? && m["expired"] == true }
    refute_includes response.body, SECRET_BODY
    refute_includes response.body, SECRET_REPLY

    as_user(@instructor) { get "/api/v1/study_helper/conversations/#{data[:thread].id}", headers: @headers }
    assert_response :success
    staff_msgs = response.parsed_body.dig("conversation", "messages")
    assert staff_msgs.all? { |m| m["body"].nil? && m["code_card"].nil? && m["expired"] == true }
    refute_includes response.body, SECRET_BODY
    refute_includes response.body, SECRET_BLOCKED
    refute_includes response.body, SECRET_CODE

    as_user(@instructor) { get "/api/v1/study_helper/conversations/#{data[:thread].id}/transcript", headers: @headers }
    assert_response :success
    assert_includes response.parsed_body.fetch("transcript"), StudyHelper::ConversationView::EXPIRED_TEXT
    refute_includes response.body, SECRET_BODY

    as_user(@owner) { get "/api/v1/study_helper/review/problems", headers: @headers }
    assert_response :success
    assert_nil response.parsed_body.fetch("marks").first["note"]

    # Content is still in DB before purge, so retained_probe stays true.
    assert Ai::RetentionPurger.has_retained_content?(school_id: @school.id, feature_key: "study_helper", now: Time.current)

    # Run scheduled purge with unprepared statements and capture SQL logs.
    sql_log = capture_ar_logs do
      ActiveRecord::Base.connection.unprepared_statement do
        assert run_retention_tick!(Time.current)
      end
    end
    [ SECRET_BODY, SECRET_REPLY, SECRET_BLOCKED, SECRET_CODE, SECRET_NOTE ].each do |secret|
      refute_includes sql_log, secret, "purge must never log content text"
    end

    # Message bodies, code_cards, and review notes are NULL in DB; metadata rows remain.
    data[:messages].each do |msg|
      msg.reload
      assert_nil msg.body
      assert_nil msg.code_card
    end
    assert_nil data[:review_mark].reload.note
    assert_equal "problem", data[:review_mark].verdict
    assert StudyHelperThread.exists?(data[:thread].id)
    assert StudyHelperTurn.exists?(data[:turn].id)
    assert StudyHelperExerciseCounter.exists?(data[:counter].id)
    assert StudyHelperFlag.exists?(data[:worrying_flag].id)
    assert Notification.exists?(data[:notification].id)
    assert_not Ai::RetentionPurger.has_retained_content?(school_id: @school.id, feature_key: "study_helper", now: Time.current)

    # Staff view still renders cleanly after content purge (no errors).
    as_user(@instructor) { get "/api/v1/study_helper/conversations/#{data[:thread].id}", headers: @headers }
    assert_response :success
    assert response.parsed_body.dig("conversation", "messages").all? { |m| m["body"].nil? && m["code_card"].nil? && m["expired"] == true }

    # --- T + 12m + 1m: metadata unreadable BEFORE purge, then deleted BY purge ---
    travel_to NOW + 12.months + 1.minute

    # Before purge: live scopes hide expired metadata immediately.
    as_user(@learner) { get "/api/v1/study_helper/threads/#{data[:thread].id}", headers: @headers }
    assert_response :not_found
    as_user(@learner) { get "/api/v1/study_helper/turns/#{data[:turn].client_request_id}", headers: @headers }
    assert_response :not_found
    as_user(@instructor) { get "/api/v1/study_helper/conversations/#{data[:thread].id}", headers: @headers }
    assert_response :not_found
    as_user(@instructor) { get "/api/v1/study_helper/ladders", params: { cohort_id: @cohort.id, user_id: @learner.id }, headers: @headers }
    assert_response :success
    assert_empty response.parsed_body.fetch("ladders")
    as_user(@owner) { get "/api/v1/study_helper/alert_conversations/#{data[:worrying_flag].id}", headers: @headers }
    assert_response :not_found
    assert_nil StudyHelper::WorryingAlert.copy(data[:worrying_flag]), "expired worrying flag hides learner name before purge"

    # Help-request link already reports expired; DM card already reports Shared item unavailable.
    as_user(@instructor) { get "/api/v1/help_requests/#{data[:help_request].id}", headers: @headers }
    assert_response :success
    assert_equal [ "expired" ], response.parsed_body.dig("help_request", "conversation_links").map { |l| l["state"] }

    as_user(@instructor) { get "/api/v1/direct_conversations/#{data[:dm].id}", headers: @headers }
    assert_response :success
    pre_purge_card = response.parsed_body.fetch("messages").first.fetch("source")
    assert_equal MessageSource::UNAVAILABLE_TITLE, pre_purge_card["title"]
    assert_equal true, pre_purge_card["unavailable"]

    # Run scheduled metadata purge.
    assert run_retention_tick!(Time.current)

    # All expired study helper metadata rows and worrying flag notifications are deleted.
    assert_not StudyHelperTurn.exists?(data[:turn].id)
    assert_not StudyHelperThread.exists?(data[:thread].id)
    assert_empty StudyHelperMessage.where(id: data[:messages].map(&:id))
    assert_not StudyHelperReviewMark.exists?(data[:review_mark].id)
    assert_not StudyHelperFlag.exists?(data[:worrying_flag].id)
    assert_not StudyHelperFlag.exists?(data[:step_flag].id)
    assert_not StudyHelperFlag.exists?(data[:ask_hr_flag].id)
    assert_not StudyHelperFlag.exists?(data[:ask_dm_flag].id)
    assert_not Notification.exists?(data[:notification].id), "worrying flag notification deleted on metadata purge"
    assert_not StudyHelperExerciseCounter.exists?(data[:counter].id)
    assert_not StudyHelperAlertWindow.exists?(recent_window.id)

    # Help-request link stays with thread_id nil -> shows "expired" ("Conversation expired"), link endpoint returns 404.
    assert HelpRequest.exists?(data[:help_request].id)
    assert_nil data[:help_request_link].reload.thread_id
    as_user(@instructor) { get "/api/v1/help_requests/#{data[:help_request].id}", headers: @headers }
    assert_response :success
    assert_equal [ "expired" ], response.parsed_body.dig("help_request", "conversation_links").map { |l| l["state"] }
    as_user(@instructor) { get "/api/v1/study_helper/help_request_links/#{data[:help_request_link].id}", headers: @headers }
    assert_response :not_found

    # DM message stays -> source card shows "Shared item unavailable", dm_cards endpoint returns 404.
    assert Message.exists?(data[:dm_message].id)
    as_user(@instructor) { get "/api/v1/direct_conversations/#{data[:dm].id}", headers: @headers }
    assert_response :success
    post_purge_card = response.parsed_body.fetch("messages").first.fetch("source")
    assert_equal "study_helper_thread", post_purge_card["type"]
    assert_nil post_purge_card["id"]
    assert_equal MessageSource::UNAVAILABLE_TITLE, post_purge_card["title"]
    assert_equal true, post_purge_card["unavailable"]
    as_user(@instructor) { get "/api/v1/study_helper/dm_cards/#{data[:dm_message].id}", headers: @headers }
    assert_response :not_found

    # Unsettled spend hold survived intact with held_microdollars preserved and personal fields scrubbed.
    open_hold.reload
    assert_equal "ambiguous_hold", open_hold.status
    assert_equal 64_000, open_hold.reserved_microdollars
    assert_nil open_hold.requester_user_id
    assert_nil open_hold.subject_user_id
    assert_nil open_hold.cohort_id
    assert_equal 64_000, ledger.reload.held_microdollars

    # Next hourly tick is an idempotent no-op.
    travel_to NOW + 12.months + 2.hours
    assert run_retention_tick!(Time.current)
    run_state = ScheduledTaskRun.find_by!(name: "ai_retention_purge")
    assert_equal 0, run_state.last_result["claimed"]

    # Staff reads at 90d wrote conversation_read audit events (12m retention), so
    # /privacy keeps the retired entry until those audit events also expire.
    as_user(@learner) { get "/api/v1/public/ai_disclosures", headers: @headers }
    assert_response :success
    assert_equal [ "retired" ], response.parsed_body.fetch("disclosures").map { |d| d["status"] }

    travel_to NOW + 90.days + 12.months + 2.minutes
    assert run_retention_tick!(Time.current)
    as_user(@learner) { get "/api/v1/public/ai_disclosures", headers: @headers }
    assert_response :success
    assert_empty response.parsed_body.fetch("disclosures")
  end

  test "shorter school retention timestamps expire and purge before default 90-day and 12-month rows" do
    short = build_full_conversation!(at: NOW, content_retention: 30.days, metadata_retention: 180.days)
    standard_learner = member!(:student, @school, first_name: "Standard")
    Enrollment.create!(user: standard_learner, cohort: @cohort, status: :active)
    standard = build_full_conversation!(at: NOW, learner: standard_learner, content_retention: 90.days, metadata_retention: 12.months)

    travel_to NOW + 30.days + 1.minute
    Ai::RetentionPurger.new.call(now: Time.current)
    assert short[:messages].all? { |m| m.reload.body.nil? && m.code_card.nil? }
    assert_nil short[:review_mark].reload.note
    assert standard[:messages].all? { |m| m.reload.body.present? }
    assert_equal SECRET_NOTE, standard[:review_mark].reload.note

    travel_to NOW + 180.days + 1.minute
    Ai::RetentionPurger.new.call(now: Time.current)
    assert_not StudyHelperThread.exists?(short[:thread].id)
    assert_not StudyHelperTurn.exists?(short[:turn].id)
    assert_not StudyHelperExerciseCounter.exists?(short[:counter].id)
    assert_not StudyHelperFlag.exists?(short[:worrying_flag].id)
    assert_not Notification.exists?(short[:notification].id)

    assert StudyHelperThread.exists?(standard[:thread].id)
    assert StudyHelperTurn.exists?(standard[:turn].id)
    assert StudyHelperExerciseCounter.exists?(standard[:counter].id)
    assert StudyHelperFlag.exists?(standard[:worrying_flag].id)
    assert Notification.exists?(standard[:notification].id)
  end

  test "metadata purge deletes expired flags on still-live threads together with their notifications, runs flags before counters, and batches cleanly" do
    # Live thread with an older expired worrying flag (e.g., multi-day thread extended thread.metadata_expires_at).
    data = build_full_conversation!(at: NOW)
    data[:thread].update_columns(metadata_expires_at: NOW + 18.months)
    data[:worrying_flag].update_columns(metadata_expires_at: NOW + 12.months)
    data[:counter].update_columns(metadata_expires_at: NOW + 12.months)

    # Track exact step execution order in purge_expired_metadata.
    step_order = []
    original_run_steps = StudyHelper::Purger.method(:run_steps)
    StudyHelper::Purger.define_singleton_method(:run_steps) do |kind, steps|
      step_order.concat(steps.keys) if kind == "metadata"
      original_run_steps.call(kind, steps)
    end

    travel_to NOW + 12.months + 1.minute
    Ai::RetentionPurger.new.call(now: Time.current, batch_size: 1)

    assert_equal %i[turns review_marks threads flags counters alert_windows], step_order
    assert_operator step_order.index(:turns), :<, step_order.index(:threads)
    assert_operator step_order.index(:threads), :<, step_order.index(:counters)
    assert_operator step_order.index(:flags), :<, step_order.index(:counters)

    assert StudyHelperThread.exists?(data[:thread].id), "live thread stays"
    assert_not StudyHelperFlag.exists?(data[:worrying_flag].id), "expired flag on live thread is deleted"
    assert_not Notification.exists?(data[:notification].id), "expired flag's notification is deleted"
    assert_not StudyHelperExerciseCounter.exists?(data[:counter].id), "expired counter is deleted"
  ensure
    StudyHelper::Purger.define_singleton_method(:run_steps, original_run_steps) if original_run_steps
  end

  test "a failing purge step is reported without blocking remaining content or metadata steps" do
    calls = []
    failing = -> { calls << :boom; raise ActiveRecord::StatementInvalid, "simulated lock timeout" }
    reported = []
    orig_report = Rails.error.method(:report)
    Rails.error.define_singleton_method(:report) { |error, **kwargs| reported << [ error.message, kwargs[:context] ] }

    error = assert_raises(ActiveRecord::StatementInvalid) do
      StudyHelper::Purger.run_steps("metadata", flags: failing, counters: -> { calls << :counters; 3 })
    end
    assert_equal "simulated lock timeout", error.message
    assert_equal %i[boom counters], calls
    assert_equal [ [ "simulated lock timeout", { task: "ai_retention_purge", step: "study_helper_metadata:flags" } ] ], reported
  ensure
    Rails.error.define_singleton_method(:report, orig_report) if orig_report
  end

  private

  def run_retention_tick!(now)
    task = ScheduledTick::TASKS.find { |entry| entry.name == "ai_retention_purge" }
    ScheduledTick.new(now: now, tasks: [ task ], logger: ActiveSupport::Logger.new(StringIO.new)).call
  end

  def capture_ar_logs
    io = StringIO.new
    original = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    ActiveRecord::Base.logger = original
  end

  def build_full_conversation!(at:, learner: @learner, content_retention: 90.days, metadata_retention: 12.months)
    thread = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, ladder_step: 2, highest_step: 2, message_count: 3,
      last_message_at: at, created_at: at, metadata_expires_at: at + metadata_retention
    )
    turn = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: learner, cohort: @cohort, thread: thread,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "completed", deadline_at: at + 1.minute, completed_at: at,
      metadata_expires_at: at + metadata_retention
    )
    code_card = {
      "source" => "paste",
      "files" => [ { "path" => "main.py", "content" => SECRET_CODE } ],
      "run" => { "at" => at.iso8601, "status" => "error", "output" => "NameError: #{SECRET_CODE}" }
    }
    messages = StudyHelperMessage.create_quietly!([
      {
        school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "student", kind: "student",
        visibility: "student", body: SECRET_BODY, code_card: code_card,
        content_expires_at: at + content_retention, created_at: at,
        **StudyHelper::VersionSet.current.transform_keys(&:to_sym)
      },
      {
        school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "assistant", kind: "reply",
        visibility: "student", body: SECRET_REPLY,
        content_expires_at: at + content_retention, created_at: at,
        **StudyHelper::VersionSet.current.transform_keys(&:to_sym)
      },
      {
        school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "assistant", kind: "blocked",
        visibility: "staff_only", body: SECRET_BLOCKED,
        content_expires_at: at + content_retention, created_at: at,
        **StudyHelper::VersionSet.current.transform_keys(&:to_sym)
      }
    ])
    worrying_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "worrying", turn: turn, message: messages[1],
      alert_state: "delivered", alert_attempts: 1, alert_settled_at: at, created_at: at,
      metadata_expires_at: at + metadata_retention
    )
    notification = StudyHelper::WorryingAlert.notify!(worrying_flag, owner: @owner, path: StudyHelper::WorryingAlert.path(worrying_flag.id))
    alert_window = StudyHelperAlertWindow.create!(
      school: @school, user: learner, last_claimed_at: at, last_flag: worrying_flag
    )
    step_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "reached_step_4", turn: turn, message: messages[1],
      created_at: at, metadata_expires_at: at + metadata_retention
    )
    counter = StudyHelperExerciseCounter.create!(
      school: @school, cohort: @cohort, user: learner, curriculum: @curriculum, content_block: @block,
      examples_used: 1, read_error_digests: [ "c" * 64 ], metadata_expires_at: at + metadata_retention
    )
    review_mark = StudyHelperReviewMark.create!(
      school: @school, thread: thread, reviewer: @owner,
      sample_week: at.to_date.beginning_of_week(:monday), verdict: "problem", note: SECRET_NOTE,
      marked_at: at, content_expires_at: at + content_retention, metadata_expires_at: at + metadata_retention
    )
    help_request = HelpRequest.create!(
      student: learner, cohort: @cohort, context_type: :exercise, context_source: :primary,
      context_id: @block.id, context_label: "Sum a list", context_path: "/lessons/#{@lesson.id}",
      category: :concept, message: "Still stuck."
    )
    help_request_link = StudyHelperHelpRequestLink.create!(
      school: @school, help_request: help_request, thread: thread, created_at: at
    )
    ask_hr_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "ask_leon", help_request: help_request,
      created_at: at, metadata_expires_at: at + metadata_retention
    )
    dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ learner, @instructor ])
    dm_message = dm.messages.new(
      school_id: @school.id, author: learner, body: "Question about Sum a list.",
      source_type: "StudyHelperThread", source_id: thread.id
    )
    dm_message.save!(validate: false)
    ask_dm_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "ask_leon", dm_message: dm_message,
      created_at: at, metadata_expires_at: at + metadata_retention
    )

    {
      thread: thread, turn: turn, messages: messages, worrying_flag: worrying_flag,
      notification: notification, alert_window: alert_window, step_flag: step_flag,
      counter: counter, review_mark: review_mark, help_request: help_request,
      help_request_link: help_request_link, ask_hr_flag: ask_hr_flag,
      dm: dm, dm_message: dm_message, ask_dm_flag: ask_dm_flag
    }
  end

  def member!(role, school, first_name: "Member", last_name: "Synthetic")
    user = User.create!(
      clerk_id: "shret_#{role}_#{SecureRandom.hex(3)}",
      email: "#{role}-#{SecureRandom.hex(3)}@example.test",
      role: role,
      first_name: first_name,
      last_name: last_name
    )
    school.school_memberships.create!(user: user, role: role, state: :active)
    CommunityPolicyAcceptance.create!(school_id: school.id, user_id: user.id, version: "2026-12-01", accepted_at: NOW)
    user
  end

  def as_user(user, school: @school, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |_token|
      { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
