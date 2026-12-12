require "test_helper"

# Deletion invariants for study helper tables (p1.37; #707; design note section 12):
# - Every study_helper_* FK into users is disposable (never blocks User hard-delete).
# - No study_helper_* constraint is in Cohort::RETAINED_HISTORY_CONSTRAINTS.
# - User hard-delete and Cohort delete succeed with every helper table populated
#   and an open unsettled study_helper spend hold, removing all learner/cohort
#   helper rows and worrying flag notifications, leaving DM source cards as
#   "Shared item unavailable", and never cascading away an unsettled spend hold.
# - Deleting a ContentBlock whose threads have purged succeeds even while an
#   exercise counter still references it (R3-2).
class StudyHelperDeletionTest < ActiveSupport::TestCase
  EXPECTED_DISPOSABLE_USER_REFS = %w[
    study_helper_alert_windows.user_id
    study_helper_block_checks.recorded_by_user_id
    study_helper_disclosure_acks.user_id
    study_helper_exercise_counters.user_id
    study_helper_gate_records.recorded_by_user_id
    study_helper_readiness.set_by_user_id
    study_helper_readiness.user_id
    study_helper_review_marks.reviewer_user_id
    study_helper_test_cohorts.set_by_user_id
    study_helper_threads.user_id
    study_helper_turns.user_id
  ].freeze

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @school = School.create!(slug: "sh-del-#{SecureRandom.hex(4)}", name: "Deletion School", time_zone: "UTC")
    @owner = User.create!(clerk_id: "shdel_owner_#{SecureRandom.hex(4)}", email: "owner-#{SecureRandom.hex(4)}@example.test", role: :admin)
    @staff = User.create!(clerk_id: "shdel_staff_#{SecureRandom.hex(4)}", email: "staff-#{SecureRandom.hex(4)}@example.test", role: :admin)
    @school.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @school.school_memberships.create!(user: @staff, role: :admin, state: :active)
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic Deletion Cur")
    @mod = CurriculumModule.create!(curriculum: @curriculum, name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @mod, title: "Variables", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Total", study_helper_setting: :hints_on,
      body: "Compute total.", solution: "total = 1"
    )
    @cohort = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Synthetic Del Cohort",
      start_date: Date.current, status: :active
    )
    @workspace = @cohort.workspace || Workspace.create!(
      name: "Del WS", slug: "del-ws-#{@cohort.id}", workspace_type: :cohort, cohort: @cohort, school_id: @school.id
    )
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "all 11 study helper user FKs are disposable and no study helper constraint blocks cohort deletion" do
    blocking = User.hard_delete_blocking_references
    EXPECTED_DISPOSABLE_USER_REFS.each do |ref|
      assert_includes User::HARD_DELETE_DISPOSABLE_REFERENCES, ref
      refute_includes blocking, ref, "#{ref} must never block user hard deletion"
    end

    cohort_constraints = Cohort.const_get(:RETAINED_HISTORY_CONSTRAINTS)
    assert cohort_constraints.none? { |name| name.include?("study_helper") }
  end

  test "hard-deleting a user removes all helper records and worrying notifications, leaves DM cards unavailable, nulls staff refs, and preserves open spend holds" do
    now = Time.current
    target = User.create!(clerk_id: "pending_#{SecureRandom.uuid}", email: "shdel-u-#{SecureRandom.hex(4)}@example.test", role: :student)
    other_learner = User.create!(clerk_id: "shdel_other_#{SecureRandom.hex(4)}", email: "shdel-other-#{SecureRandom.hex(4)}@example.test", role: :student)

    # Learner helper rows across every learner-scoped table.
    thread = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: target, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 2, last_message_at: now, metadata_expires_at: now + 12.months
    )
    turn = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: target, cohort: @cohort, thread: thread,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "completed", deadline_at: now + 1.minute, completed_at: now, metadata_expires_at: now + 12.months
    )
    messages = StudyHelperMessage.create_quietly!([
      {
        school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "student", kind: "student",
        visibility: "student", body: "Synthetic learner message", content_expires_at: now + 90.days, created_at: now,
        **StudyHelper::VersionSet.current.transform_keys(&:to_sym)
      },
      {
        school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "assistant", kind: "worrying_fixed",
        visibility: "student", body: StudyHelper::WorryingText.text, content_expires_at: now + 90.days, created_at: now,
        **StudyHelper::VersionSet.current.transform_keys(&:to_sym)
      }
    ])
    worrying_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "worrying", turn: turn, message: messages[1],
      alert_state: "delivered", alert_attempts: 1, alert_settled_at: now, created_at: now,
      metadata_expires_at: now + 12.months
    )
    notification = StudyHelper::WorryingAlert.notify!(worrying_flag, owner: @owner, path: StudyHelper::WorryingAlert.path(worrying_flag.id))
    alert_window = StudyHelperAlertWindow.create!(
      school: @school, user: target, last_claimed_at: now - 1.hour, last_flag: worrying_flag
    )
    counter = StudyHelperExerciseCounter.create!(
      school: @school, cohort: @cohort, user: target, curriculum: @curriculum, content_block: @block,
      examples_used: 1, read_error_digests: [ "c" * 64 ], metadata_expires_at: now + 12.months
    )
    readiness = StudyHelperReadiness.create!(
      school: @school, user: target, status: "adult", set_by_user: @staff
    )
    ack = StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: target.id, now: now)
    own_mark = StudyHelperReviewMark.create!(
      school: @school, thread: thread, reviewer: @owner,
      sample_week: now.to_date.beginning_of_week(:monday), verdict: "fine",
      marked_at: now, content_expires_at: now + 90.days, metadata_expires_at: now + 12.months
    )

    # Staff-authored DM message referencing target's thread (target authored no messages, so hard-delete is allowed).
    dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ @staff, @owner ])
    dm_message = dm.messages.new(
      school_id: @school.id, author: @staff, body: "Reviewing thread.",
      source_type: "StudyHelperThread", source_id: thread.id
    )
    dm_message.save!(validate: false)
    dm_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "ask_leon", dm_message: dm_message,
      created_at: now, metadata_expires_at: now + 12.months
    )

    # Staff attribution on other records (must nullify, never delete those records).
    other_thread = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: other_learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 1, last_message_at: now, metadata_expires_at: now + 12.months
    )
    other_mark = StudyHelperReviewMark.create!(
      school: @school, thread: other_thread, reviewer: target,
      sample_week: now.to_date.beginning_of_week(:monday), verdict: "fine",
      marked_at: now, content_expires_at: now + 90.days, metadata_expires_at: now + 12.months
    )
    other_readiness = StudyHelperReadiness.create!(
      school: @school, user: other_learner, status: "adult", set_by_user: target
    )
    test_cohort = StudyHelperTestCohort.create!(
      school: @school, cohort: @cohort, daily_limit_override: 6, set_by_user: target
    )
    gate_record = StudyHelperGateRecord.create!(
      school: @school, curriculum: @curriculum, version_set: StudyHelper::VersionSet.current,
      version_set_digest: StudyHelper::VersionSet.digest(StudyHelper::VersionSet.current),
      report: { "ok" => true }, approved_at: now, recorded_by_user: target
    )
    block_check = StudyHelperBlockCheck.create!(
      school: @school, curriculum: @curriculum, content_block: @block, gate_record: gate_record,
      kind: "gate_fixture", version_set_digest: gate_record.version_set_digest,
      fingerprint: "d" * 64, fingerprint_version: 1, passed: true, report: {},
      recorded_by_user: target, recorded_at: now
    )

    # Open unsettled study_helper spend hold referencing target.
    ledger = AiSpendLedger.create!(
      school: @school, feature_key: "study_helper", billing_month: "2026-12",
      settled_microdollars: 0, held_microdollars: 64_000
    )
    open_hold = AiDispatchClaim.create!(
      school: @school, feature_key: "study_helper", turn_envelope_id: turn.envelope_id,
      allocation_index: 1, claim_token: SecureRandom.uuid, billing_month: "2026-12",
      status: "ambiguous_hold", requester_user: target, subject_user: target, cohort: @cohort,
      model_id: Ai::AnthropicClient::MODEL_ID, prompt_version: "v1",
      price_schedule_version: Ai::Pricing::CURRENT_VERSION, reserved_microdollars: 64_000,
      metadata_expires_at: now + 12.months
    )

    assert_empty target.hard_delete_blockers
    assert target.safe_to_hard_delete?
    target.destroy!

    assert_not User.exists?(target.id)
    assert_not StudyHelperThread.exists?(thread.id)
    assert_not StudyHelperTurn.exists?(turn.id)
    assert_empty StudyHelperMessage.where(id: messages.map(&:id))
    assert_not StudyHelperFlag.exists?(worrying_flag.id)
    assert_not StudyHelperFlag.exists?(dm_flag.id)
    assert_not Notification.exists?(notification.id), "worrying notification must not remain orphaned"
    assert_not StudyHelperAlertWindow.exists?(alert_window.id)
    assert_not StudyHelperExerciseCounter.exists?(counter.id)
    assert_not StudyHelperReadiness.exists?(readiness.id)
    assert_not StudyHelperDisclosureAck.exists?(ack.id)
    assert_not StudyHelperReviewMark.exists?(own_mark.id)

    # Staff-authored DM stays and renders "Shared item unavailable" (not dangling).
    assert Message.exists?(dm_message.id)
    staff_context = SchoolContext.from_membership(@school.school_memberships.find_by!(user: @staff))
    card = MessageSource.json(dm_message.reload, viewer: @staff, context: staff_context)
    assert_equal "study_helper_thread", card[:type]
    assert_nil card[:id]
    assert_equal MessageSource::UNAVAILABLE_TITLE, card[:title]
    assert_equal true, card[:unavailable]

    # Staff attribution columns nulled on surviving rows.
    assert_nil other_mark.reload.reviewer_user_id
    assert_nil other_readiness.reload.set_by_user_id
    assert_nil test_cohort.reload.set_by_user_id
    assert_nil gate_record.reload.recorded_by_user_id
    assert_nil block_check.reload.recorded_by_user_id

    # Open spend hold and ledger held_microdollars survive intact.
    open_hold.reload
    assert_equal "ambiguous_hold", open_hold.status
    assert_equal 64_000, open_hold.reserved_microdollars
    assert_nil open_hold.requester_user_id
    assert_nil open_hold.subject_user_id
    assert_equal 64_000, ledger.reload.held_microdollars
  end

  test "deleting a cohort removes all cohort helper records and worrying notifications while preserving school records and open spend holds" do
    now = Time.current
    learner = User.create!(clerk_id: "shdel_clrn_#{SecureRandom.hex(4)}", email: "clrn-#{SecureRandom.hex(4)}@example.test", role: :student)
    @school.school_memberships.create!(user: learner, role: :student, state: :active)
    Enrollment.create!(user: learner, cohort: @cohort, status: :active)

    thread = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 2, last_message_at: now, metadata_expires_at: now + 12.months
    )
    turn = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: learner, cohort: @cohort, thread: thread,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "completed", deadline_at: now + 1.minute, completed_at: now, metadata_expires_at: now + 12.months
    )
    messages = StudyHelperMessage.create_quietly!([
      {
        school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "student", kind: "student",
        visibility: "student", body: "Cohort learner text", content_expires_at: now + 90.days, created_at: now,
        **StudyHelper::VersionSet.current.transform_keys(&:to_sym)
      },
      {
        school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "assistant", kind: "worrying_fixed",
        visibility: "student", body: StudyHelper::WorryingText.text, content_expires_at: now + 90.days, created_at: now,
        **StudyHelper::VersionSet.current.transform_keys(&:to_sym)
      }
    ])
    worrying_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "worrying", turn: turn, message: messages[1],
      alert_state: "delivered", alert_attempts: 1, alert_settled_at: now, created_at: now,
      metadata_expires_at: now + 12.months
    )
    notification = StudyHelper::WorryingAlert.notify!(worrying_flag, owner: @owner, path: StudyHelper::WorryingAlert.path(worrying_flag.id))
    # Alert window < 24h old pointing at the worrying flag must not block cohort delete.
    alert_window = StudyHelperAlertWindow.create!(
      school: @school, user: learner, last_claimed_at: now - 30.minutes, last_flag: worrying_flag
    )
    counter = StudyHelperExerciseCounter.create!(
      school: @school, cohort: @cohort, user: learner, curriculum: @curriculum, content_block: @block,
      examples_used: 2, read_error_digests: [ "c" * 64 ], metadata_expires_at: now + 12.months
    )
    review_mark = StudyHelperReviewMark.create!(
      school: @school, thread: thread, reviewer: @owner,
      sample_week: now.to_date.beginning_of_week(:monday), verdict: "problem", note: "Synthetic note",
      marked_at: now, content_expires_at: now + 90.days, metadata_expires_at: now + 12.months
    )
    test_cohort = StudyHelperTestCohort.create!(
      school: @school, cohort: @cohort, daily_limit_override: 6, set_by_user: @owner
    )

    # Help request with reply and link + Ask Leon flag.
    help_request = HelpRequest.create!(
      student: learner, cohort: @cohort, context_type: :exercise, context_source: :primary,
      context_id: @block.id, context_label: "Total", context_path: "/lessons/#{@lesson.id}",
      category: :concept, message: "Still stuck."
    )
    reply = HelpRequestReply.create!(
      help_request: help_request, author: learner, body: "Follow up.", client_request_id: SecureRandom.hex(8)
    )
    link = StudyHelperHelpRequestLink.create!(
      school: @school, help_request: help_request, thread: thread, help_request_reply: reply, created_at: now
    )
    hr_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "ask_leon", help_request: help_request,
      created_at: now, metadata_expires_at: now + 12.months
    )

    # Direct conversation message sourcing the thread + Ask Leon DM flag.
    dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ learner, @staff ])
    dm_message = dm.messages.new(
      school_id: @school.id, author: learner, body: "DM question",
      source_type: "StudyHelperThread", source_id: thread.id
    )
    dm_message.save!(validate: false)
    dm_flag = StudyHelperFlag.create!(
      school: @school, thread: thread, kind: "ask_leon", dm_message: dm_message,
      created_at: now, metadata_expires_at: now + 12.months
    )

    # School-scoped records (must survive cohort deletion).
    readiness = StudyHelperReadiness.create!(school: @school, user: learner, status: "adult", set_by_user: @staff)
    ack = StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: learner.id, now: now)
    exclusion = AiLearnerExclusion.create!(
      school: @school, feature_key: "study_helper", user: learner, active: true, set_at: now
    )

    # Open unsettled spend hold on study_helper referencing the cohort.
    ledger = AiSpendLedger.create!(
      school: @school, feature_key: "study_helper", billing_month: "2026-12",
      settled_microdollars: 0, held_microdollars: 50_000
    )
    open_hold = AiDispatchClaim.create!(
      school: @school, feature_key: "study_helper", turn_envelope_id: turn.envelope_id,
      allocation_index: 1, claim_token: SecureRandom.uuid, billing_month: "2026-12",
      status: "ambiguous_hold", requester_user: learner, subject_user: learner, cohort: @cohort,
      model_id: Ai::AnthropicClient::MODEL_ID, prompt_version: "v1",
      price_schedule_version: Ai::Pricing::CURRENT_VERSION, reserved_microdollars: 50_000,
      metadata_expires_at: now + 12.months
    )

    assert @cohort.destroy, @cohort.errors.full_messages.inspect
    assert_not Cohort.exists?(@cohort.id)

    assert_not StudyHelperThread.exists?(thread.id)
    assert_not StudyHelperTurn.exists?(turn.id)
    assert_empty StudyHelperMessage.where(id: messages.map(&:id))
    assert_not StudyHelperFlag.exists?(worrying_flag.id)
    assert_not StudyHelperFlag.exists?(hr_flag.id)
    assert_not StudyHelperFlag.exists?(dm_flag.id)
    assert_not Notification.exists?(notification.id), "worrying notification removed with cohort"
    assert_not StudyHelperExerciseCounter.exists?(counter.id)
    assert_not StudyHelperReviewMark.exists?(review_mark.id)
    assert_not StudyHelperTestCohort.exists?(test_cohort.id)
    assert_not StudyHelperHelpRequestLink.exists?(link.id)

    # School-level records stay intact; alert window keeps null last_flag_id.
    assert_nil alert_window.reload.last_flag_id
    assert StudyHelperReadiness.exists?(readiness.id)
    assert StudyHelperDisclosureAck.exists?(ack.id)
    assert exclusion.reload.active?

    # Open spend hold and ledger held_microdollars survive intact with cohort_id nulled.
    open_hold.reload
    assert_equal "ambiguous_hold", open_hold.status
    assert_equal 50_000, open_hold.reserved_microdollars
    assert_nil open_hold.cohort_id
    assert_equal 50_000, ledger.reload.held_microdollars
  end

  test "a counter row never blocks deleting a content block once its threads have purged" do
    now = Time.current
    learner = User.create!(clerk_id: "shdel_blk_#{SecureRandom.hex(4)}", email: "blk-#{SecureRandom.hex(4)}@example.test", role: :student)
    thread = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 1, last_message_at: now, metadata_expires_at: now - 1.minute
    )
    counter = StudyHelperExerciseCounter.create!(
      school: @school, cohort: @cohort, user: learner, curriculum: @curriculum, content_block: @block,
      examples_used: 1, metadata_expires_at: now + 12.months
    )

    assert_not @block.destroy, "block with an existing thread cannot be deleted"
    assert_equal 1, StudyHelper::Purger.purge_expired_metadata(now: now)
    assert_not StudyHelperThread.exists?(thread.id)
    assert StudyHelperExerciseCounter.exists?(counter.id)

    assert @block.reload.destroy, @block.errors.full_messages.inspect
    assert_not ContentBlock.exists?(@block.id)
    assert_not StudyHelperExerciseCounter.exists?(counter.id)
  end
end
