require "test_helper"
require "minitest/mock"
require "stringio"
require_relative "../support/study_helper_scripted_client"

# End-to-end scheduled retention purge for study helper records (p1.37; #707).
#
# Covers:
# - Boot registration of content (with retained_probe) and metadata purgers.
# - Content expiry (90 days, honouring each row's content_expires_at): unreadable
#   at content_expires_at before the purge runs, then body, code_card and review
#   note nulled by ScheduledTick's ai_retention_purge with zero text in SQL logs.
# - Metadata expiry (12 months, honouring each row's metadata_expires_at; 24
#   hours for alert windows): unreadable at metadata_expires_at before the purge
#   runs, then deleted in turn -> review_mark -> thread -> flag -> counter ->
#   alert_window order (flags before counters), deleting worrying flag
#   notifications without touching unsettled spend holds.
# - After purge: help-request links show state "expired" ("Conversation
#   expired"), DM message cards show "Shared item unavailable", endpoints return
#   404 instead of erroring, and /privacy's retained_probe clears once content
#   is gone.
# Verifies config/initializers/ai_study_helper_purgers.rb registers the study
# helper purgers and retained probe on boot, without calling register! in setup.
# Snapshotting the registries at file load time (after Rails boot + initializers
# and before any test mutates global registries) keeps this deterministic under
# random test ordering and parallel workers.
class StudyHelperPurgerBootRegistrationTest < ActiveSupport::TestCase
  BOOT_OPERATOR_PURGERS = Ai::OperatorPurger.registered_user_content_purgers.dup.freeze
  BOOT_CONTENT_PURGERS = Ai::RetentionPurger.registered_content_purgers.dup.freeze
  BOOT_METADATA_PURGERS = Ai::RetentionPurger.registered_metadata_purgers.dup.freeze

  test "config/initializers/ai_study_helper_purgers.rb registers study helper purgers and retained probe on boot" do
    assert BOOT_OPERATOR_PURGERS.key?("study_helper"),
      "expected study_helper operator purger to be registered on boot"
    content_entry = BOOT_CONTENT_PURGERS["study_helper"]
    assert_not_nil content_entry,
      "expected study_helper content purger to be registered on boot"
    assert_not_nil content_entry.retained_probe,
      "expected study_helper content purger retained_probe to be registered on boot"
    assert BOOT_METADATA_PURGERS.key?("study_helper"),
      "expected study_helper metadata purger to be registered on boot"
  end
end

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
    @original_factory = StudyHelper::TurnService.client_factory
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
    StudyHelper::TurnService.client_factory = @original_factory
    travel_back
    restore_purger_registries(@registries)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "end-to-end scheduled purge with time travel enforces 24h, 90d content, and 12m metadata expiry while keeping tidy links and unsettled holds" do
    data = build_full_conversation!(at: NOW)
    # A second alert window claimed 12 hours after NOW is still within 24 hours at the 24h+1m check.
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

  test "honours per-row expiry" do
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

  test "exact boundary: rows survive at expires_at - 1s and are purged at exact expires_at" do
    data = build_full_conversation!(at: NOW)
    content_cutoff = NOW + 90.days
    window_cutoff = NOW + 24.hours
    meta_cutoff = NOW + 12.months

    # Alert window: survives at +24h - 1s, purged at exact +24h.
    Ai::RetentionPurger.new.call(now: window_cutoff - 1.second)
    assert StudyHelperAlertWindow.exists?(data[:alert_window].id), "alert window must survive 1s before 24h"
    Ai::RetentionPurger.new.call(now: window_cutoff)
    assert_not StudyHelperAlertWindow.exists?(data[:alert_window].id), "alert window must purge at exact 24h"

    # Content: survives at content_expires_at - 1s, nulled at exact content_expires_at.
    Ai::RetentionPurger.new.call(now: content_cutoff - 1.second)
    assert data[:messages].all? { |m| m.reload.body.present? }, "message content must survive 1s before expiry"
    assert data[:messages].first.code_card.present?, "code_card must survive 1s before expiry"
    assert_equal SECRET_NOTE, data[:review_mark].reload.note, "review note must survive 1s before expiry"

    Ai::RetentionPurger.new.call(now: content_cutoff)
    assert data[:messages].all? { |m| m.reload.body.nil? && m.code_card.nil? }, "message content must purge at exact expiry"
    assert_nil data[:review_mark].reload.note, "review note must purge at exact expiry"

    # Metadata: survives at metadata_expires_at - 1s, deleted at exact metadata_expires_at.
    Ai::RetentionPurger.new.call(now: meta_cutoff - 1.second)
    assert StudyHelperTurn.exists?(data[:turn].id)
    assert StudyHelperReviewMark.exists?(data[:review_mark].id)
    assert StudyHelperThread.exists?(data[:thread].id)
    assert StudyHelperFlag.exists?(data[:worrying_flag].id)
    assert Notification.exists?(data[:notification].id)
    assert StudyHelperExerciseCounter.exists?(data[:counter].id)

    Ai::RetentionPurger.new.call(now: meta_cutoff)
    assert_not StudyHelperTurn.exists?(data[:turn].id)
    assert_not StudyHelperReviewMark.exists?(data[:review_mark].id)
    assert_not StudyHelperThread.exists?(data[:thread].id)
    assert_not StudyHelperFlag.exists?(data[:worrying_flag].id)
    assert_not Notification.exists?(data[:notification].id)
    assert_not StudyHelperExerciseCounter.exists?(data[:counter].id)
  end

  test "unexpired rows at another school survive both content and metadata purges" do
    expired = build_full_conversation!(at: NOW)

    other_curriculum = Curriculum.create!(name: "Other Python", school_id: @other_school.id)
    other_mod = CurriculumModule.create!(curriculum: other_curriculum, name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    other_lesson = Lesson.create!(curriculum_module: other_mod, title: "Lists", position: 0, release_day: 0)
    other_block = other_lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Count", study_helper_setting: :hints_on,
      body: "Count items.", solution: "len(items)"
    )
    other_cohort = Cohort.create!(
      name: "Other Cohort", curriculum: other_curriculum, school_id: @other_school.id,
      start_date: NOW.to_date - 7, status: :active
    )
    other_learner = member!(:student, @other_school, first_name: "Other")
    Enrollment.create!(user: other_learner, cohort: other_cohort, status: :active)
    future = NOW + 18.months
    other_thread = StudyHelperThread.create!(
      school: @other_school, cohort: other_cohort, user: other_learner, curriculum: other_curriculum, content_block: other_block,
      learner_visible: true, message_count: 1, last_message_at: NOW, created_at: NOW, metadata_expires_at: future
    )
    other_turn = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @other_school, user: other_learner, cohort: other_cohort, thread: other_thread,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "completed", deadline_at: NOW + 1.minute, completed_at: NOW, metadata_expires_at: future
    )
    other_msg = StudyHelperMessage.create_quietly!([ {
      school_id: @other_school.id, thread_id: other_thread.id, turn_id: other_turn.id, role: "student", kind: "student",
      visibility: "student", body: "Other school body", code_card: { "source" => "paste", "files" => [] },
      content_expires_at: future, created_at: NOW, **StudyHelper::VersionSet.current.transform_keys(&:to_sym)
    } ]).sole
    other_flag = StudyHelperFlag.create!(
      school: @other_school, thread: other_thread, kind: "worrying", turn: other_turn, message: other_msg,
      alert_state: "delivered", alert_attempts: 1, alert_settled_at: NOW, created_at: NOW, metadata_expires_at: future
    )
    other_notification = StudyHelper::WorryingAlert.notify!(other_flag, owner: @owner, path: StudyHelper::WorryingAlert.path(other_flag.id))
    other_counter = StudyHelperExerciseCounter.create!(
      school: @other_school, cohort: other_cohort, user: other_learner, curriculum: other_curriculum, content_block: other_block,
      examples_used: 1, metadata_expires_at: future
    )
    other_mark = StudyHelperReviewMark.create!(
      school: @other_school, thread: other_thread, reviewer: @owner,
      sample_week: NOW.to_date.beginning_of_week(:monday), verdict: "fine", note: "Other school note",
      marked_at: NOW, content_expires_at: future, metadata_expires_at: future
    )
    other_window = StudyHelperAlertWindow.create!(
      school: @other_school, user: other_learner, last_claimed_at: NOW + 12.months, last_flag: other_flag
    )

    travel_to NOW + 12.months + 1.minute
    Ai::RetentionPurger.new.call(now: Time.current)

    assert_not StudyHelperThread.exists?(expired[:thread].id)
    assert_not StudyHelperTurn.exists?(expired[:turn].id)
    assert_not StudyHelperExerciseCounter.exists?(expired[:counter].id)

    assert StudyHelperThread.exists?(other_thread.id)
    assert StudyHelperTurn.exists?(other_turn.id)
    assert_equal "Other school body", other_msg.reload.body
    assert other_msg.code_card.present?
    assert StudyHelperFlag.exists?(other_flag.id)
    assert Notification.exists?(other_notification.id)
    assert StudyHelperExerciseCounter.exists?(other_counter.id)
    assert_equal "Other school note", other_mark.reload.note
    assert StudyHelperAlertWindow.exists?(other_window.id)
  end

  test "expired exercise counters are ignored by LaddersController and TurnService and stay reset after a non-example send before purge runs" do
    expired_counter = StudyHelperExerciseCounter.create!(
      school: @school, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      examples_used: StudyHelperExerciseCounter::EXAMPLE_BUDGET,
      read_error_digests: [ "a" * 64 ],
      shown_raw_digests: [ "b" * 64 ],
      shown_structural_digests: [ "c" * 64 ],
      ladder_reset_at: NOW - 1.day,
      metadata_expires_at: NOW - 1.minute
    )

    # Create the live thread BEFORE reading /ladders so LaddersController returns
    # a ladder entry for @block and we verify it ignores the expired counter.
    live_thread = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, ladder_step: StudyHelper::Ladder::BIGGER_HINT, highest_step: StudyHelper::Ladder::BIGGER_HINT,
      message_count: 4, last_message_at: NOW, created_at: NOW, metadata_expires_at: NOW + 12.months
    )

    as_user(@instructor) { get "/api/v1/study_helper/ladders", params: { cohort_id: @cohort.id, user_id: @learner.id }, headers: @headers }
    assert_response :success
    ladders = response.parsed_body.fetch("ladders")
    assert_equal 1, ladders.size
    assert_equal @block.id, ladders.sole.fetch("content_block_id")
    assert_equal 0, ladders.sole.fetch("examples_used")
    assert_nil ladders.sole.fetch("ladder_reset_at")

    # Open the helper and complete a real turn on live_thread without a code
    # example. Because TurnService#decide_ladder ignores expired_counter, a
    # thread at BIGGER_HINT advances to step 3 (EXAMPLE) instead of HAND_OFF;
    # because TurnRecorder wipes expired_counter under lock before writing, the
    # non-example reply leaves examples_used at 0 rather than resurrecting 2.
    AiFeatureApproval.create!(
      school: @school, feature_key: "study_helper", status: "active", approval_reference: "APR-#{@school.slug}",
      permitted_use: "Hints for learners", policy_version: "2026-12-06", effective_on: NOW.to_date,
      disclosure_summary: "Approved disclosure summary", approved_by_user: @owner
    )
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
    SchoolSetting.create!(school_id: @school.id, features: { "ai_study_helper" => true })
    @cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
    version_set = StudyHelper::VersionSet.current
    StudyHelperGateRecord.create!(
      school_id: @school.id, curriculum: @curriculum, version_set: version_set,
      version_set_digest: StudyHelper::VersionSet.digest(version_set), report: {},
      approved_at: NOW, recorded_by_user: @owner
    )
    StudyHelperBlockCheck.create!(
      school_id: @school.id, curriculum_id: @curriculum.id, content_block: @block, kind: "block_check",
      version_set_digest: StudyHelper::VersionSet.digest(version_set),
      fingerprint: StudyHelper::BlockFingerprint.for(@block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: NOW
    )
    enrollment = Enrollment.find_by!(user: @learner, cohort: @cohort)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @mod, unlocked: true)
    StudyHelperReadiness.set!(school_id: @school.id, user_id: @learner.id, status: "adult", family_notified_on: nil, actor: @owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: @learner.id, now: NOW)

    client = StudyHelperScriptedClient.new(reply: "What does total hold after the first pass of the loop?")
    StudyHelper::TurnService.client_factory = -> { client }

    as_user(@learner) do
      post "/api/v1/study_helper/turns",
        params: {
          cohort_id: @cohort.id, content_block_id: @block.id, thread_id: live_thread.id,
          client_request_id: SecureRandom.uuid, message: "Give me another hint"
        },
        headers: @headers, as: :json
    end
    assert_response :success
    assert_equal "completed", response.parsed_body.dig("turn", "status")
    told_step = client.requests.sole[:messages].sole[:content][/ladder_step="(\d)"/, 1].to_i
    assert_equal StudyHelper::Ladder::EXAMPLE, told_step

    # After the non-example send, /ladders still reports examples_used: 0 and
    # the counter row has fresh defaults and an extended metadata_expires_at.
    as_user(@instructor) { get "/api/v1/study_helper/ladders", params: { cohort_id: @cohort.id, user_id: @learner.id }, headers: @headers }
    assert_response :success
    ladders_after = response.parsed_body.fetch("ladders")
    assert_equal 1, ladders_after.size
    assert_equal 0, ladders_after.sole.fetch("examples_used")
    assert_nil ladders_after.sole.fetch("ladder_reset_at")

    expired_counter.reload
    assert_equal 0, expired_counter.examples_used
    assert_empty expired_counter.read_error_digests
    assert_empty expired_counter.shown_raw_digests
    assert_empty expired_counter.shown_structural_digests
    assert_nil expired_counter.ladder_reset_at
    assert_equal NOW + StudyHelperExerciseCounter::METADATA_RETENTION, expired_counter.metadata_expires_at
  end

  test "replaying a POST for an expired screen_blocked turn returns turn_not_found before purge runs" do
    client_request_id = SecureRandom.uuid
    expired_turn = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: @learner, cohort: @cohort,
      client_request_id: client_request_id, request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "screen_blocked", error_code: "unredactable_secret_structure",
      deadline_at: NOW - 12.months, completed_at: NOW - 12.months, metadata_expires_at: NOW - 1.minute
    )
    StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: @learner.id, now: NOW)
    learner_context = SchoolContext.from_membership(@school.school_memberships.find_by!(user: @learner))
    service = StudyHelper::TurnService.new(
      user: @learner, context: learner_context, cohort: @cohort, block: @block,
      client_request_id: client_request_id, message: "Replay message", now: NOW
    )
    expired_turn.update_columns(request_digest: service.send(:request_digest))

    result = StudyHelper::Availability.stub(:check, StudyHelper::Availability::Result.available) { service.call }
    assert_equal "turn_not_found", result.error
    assert_equal :not_found, result.http_status
    assert_nil result.turn
    assert_empty result.screen_found
  end

  test "metadata purge executes deletes in turn -> review_mark -> thread -> flag -> counter -> alert_window order, deletes expired flags on live threads with their notifications, and batches cleanly" do
    # Expired thread + expired rows in every metadata table, plus a second live thread
    # with an older expired worrying flag so the dedicated flags step executes too.
    expired = build_full_conversation!(at: NOW)
    live_learner = member!(:student, @school, first_name: "Live")
    Enrollment.create!(user: live_learner, cohort: @cohort, status: :active)
    live_data = build_full_conversation!(at: NOW, learner: live_learner)
    live_data[:thread].update_columns(metadata_expires_at: NOW + 18.months)
    live_data[:worrying_flag].update_columns(metadata_expires_at: NOW + 12.months)
    live_data[:counter].update_columns(metadata_expires_at: NOW + 12.months)

    # Observe actual SQL DELETE table order executed during metadata purge.
    deleted_tables = []
    callback = lambda do |_name, _started, _finished, _id, payload|
      sql = payload[:sql].to_s
      if (match = sql.match(/\ADELETE FROM "(study_helper_\w+)"/))
        table = match[1]
        deleted_tables << table unless deleted_tables.last == table
      end
    end

    travel_to NOW + 12.months + 1.minute
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      Ai::RetentionPurger.new.call(now: Time.current, batch_size: 1)
    end

    assert_equal %w[
      study_helper_turns
      study_helper_review_marks
      study_helper_threads
      study_helper_flags
      study_helper_exercise_counters
      study_helper_alert_windows
    ], deleted_tables
    assert_operator deleted_tables.index("study_helper_turns"), :<, deleted_tables.index("study_helper_threads")
    assert_operator deleted_tables.index("study_helper_threads"), :<, deleted_tables.index("study_helper_exercise_counters")
    assert_operator deleted_tables.index("study_helper_flags"), :<, deleted_tables.index("study_helper_exercise_counters")

    assert_not StudyHelperThread.exists?(expired[:thread].id)
    assert StudyHelperThread.exists?(live_data[:thread].id), "live thread stays"
    assert_not StudyHelperFlag.exists?(live_data[:worrying_flag].id), "expired flag on live thread is deleted"
    assert_not Notification.exists?(live_data[:notification].id), "expired flag's notification is deleted"
    assert_not StudyHelperExerciseCounter.exists?(live_data[:counter].id), "expired counter is deleted"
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
