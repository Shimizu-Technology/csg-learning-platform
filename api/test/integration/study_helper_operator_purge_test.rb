require "test_helper"

# The study helper's registered Ai::OperatorPurger handler: one learner's
# helper records at one school, and nothing else.
class StudyHelperOperatorPurgeTest < ActionDispatch::IntegrationTest
  include PurgerRegistrySnapshot

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  SECRET = "otter-lantern-purge".freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-purge-#{SecureRandom.hex(3)}", name: "Purge School", time_zone: "America/Chicago")
    @other_school = School.create!(slug: "sh-purge-b-#{SecureRandom.hex(3)}", name: "Other Purge School", time_zone: "America/Chicago")
    @owner = User.create!(clerk_id: "shpurge_owner_#{SecureRandom.hex(3)}", email: "owner-#{SecureRandom.hex(3)}@example.test", role: :admin)
    @learner = User.create!(clerk_id: "shpurge_a_#{SecureRandom.hex(3)}", email: "a-#{SecureRandom.hex(3)}@example.test", role: :student)
    @classmate = User.create!(clerk_id: "shpurge_b_#{SecureRandom.hex(3)}", email: "b-#{SecureRandom.hex(3)}@example.test", role: :student)
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other_school.slug ].join(",")
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    @school.school_memberships.create!(user: @owner, role: :admin, state: :active)

    @registries = purger_registries
    Ai::OperatorPurger.reset_user_content_purgers!
    StudyHelper::Purger.register!
    @mine = records_for(@school, @learner)
    @classmates = records_for(@school, @classmate)
    @elsewhere = records_for(@other_school, @learner)
  end

  teardown do
    # Every feature's purgers go back exactly as they were, the grading
    # purger's included, so no later test runs without them.
    restore_purger_registries(@registries)
    assert_equal @registries, purger_registries
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "a single-feature request deletes the learner's helper records at that school and no one else's" do
    result = purge(feature_key: "study_helper")

    assert result.ok?
    assert_equal [ "study_helper" ], result.feature_keys
    assert_equal 11, result.counts[:user_content_purged],
      "three messages (one staff-only), three flags (worrying, Ask Leon request, Ask Leon DM), a review mark, a turn, a thread, an exercise counter and an acknowledgement"
    assert_purged @mine
    assert_untouched @classmates
    assert_untouched @elsewhere
  end

  test "an all-feature request purges the helper's records too" do
    result = purge

    assert result.ok?
    assert_includes result.feature_keys, "study_helper"
    assert_purged @mine
    assert_untouched @classmates
    assert_untouched @elsewhere
  end

  test "a request for another feature leaves the helper's records alone" do
    purge(feature_key: "grading")

    assert_untouched @mine
    assert_untouched @classmates
    assert_untouched @elsewhere
  end

  test "the operator purge endpoint reaches the helper handler" do
    original = ClerkAuth.method(:verify)
    owner = @owner
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => owner.clerk_id, "email" => owner.email, "iss" => "https://test.clerk.invalid" } }
    post "/api/v1/ai_foundation/operator_purges", headers: { "Authorization" => "Bearer test_token", "X-School-Slug" => @school.slug },
      params: { user_id: @learner.id, feature_key: "study_helper" }, as: :json
    assert_response :success
    assert_purged @mine
    assert_untouched @classmates
    assert_untouched @elsewhere
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end

  test "purging the reviewer clears them from the school's review marks and leaves the marks" do
    Ai::OperatorPurger.new.call(school: @school, target_user_id: @owner.id, actor: @owner, feature_key: "study_helper")
    assert_nil StudyHelperReviewMark.find(@classmates[:mark].id).reviewer_user_id
    assert_equal @owner.id, StudyHelperReviewMark.find(@elsewhere[:mark].id).reviewer_user_id, "another school's marks are untouched"
    assert_untouched @classmates
  end

  test "operator purge removes readiness, alert windows, and worrying notifications, clears all staff refs at that school, keeps unsettled holds, and closes DM card reads" do
    now = Time.current
    readiness = StudyHelperReadiness.create!(school: @school, user: @learner, status: "adult", set_by_user: @owner)
    other_school_readiness = StudyHelperReadiness.create!(school: @other_school, user: @learner, status: "adult", set_by_user: @owner)

    worrying_flag = StudyHelperFlag.create!(
      school: @school, thread: @mine[:thread], kind: "worrying", turn: @mine[:turn],
      alert_state: "delivered", alert_attempts: 1, alert_settled_at: now, created_at: now,
      metadata_expires_at: now + 12.months
    )
    worrying_notification = StudyHelper::WorryingAlert.notify!(worrying_flag, owner: @owner, path: StudyHelper::WorryingAlert.path(worrying_flag.id))
    alert_window = StudyHelperAlertWindow.create!(school: @school, user: @learner, last_claimed_at: now, last_flag: worrying_flag)
    other_window = StudyHelperAlertWindow.create!(school: @other_school, user: @learner, last_claimed_at: now)

    ledger = AiSpendLedger.create!(
      school: @school, feature_key: "study_helper", billing_month: "2026-12",
      settled_microdollars: 0, held_microdollars: 48_000
    )
    open_hold = AiDispatchClaim.create!(
      school: @school, feature_key: "study_helper", turn_envelope_id: @mine[:turn].envelope_id,
      allocation_index: 1, claim_token: SecureRandom.uuid, billing_month: "2026-12",
      status: "ambiguous_hold", requester_user: @learner, subject_user: @learner, cohort: @mine[:thread].cohort,
      model_id: Ai::AnthropicClient::MODEL_ID, prompt_version: "v1",
      price_schedule_version: Ai::Pricing::CURRENT_VERSION, reserved_microdollars: 48_000,
      metadata_expires_at: now + 12.months
    )

    result = purge(feature_key: "study_helper")
    assert result.ok?

    assert_not StudyHelperReadiness.exists?(readiness.id)
    assert StudyHelperReadiness.exists?(other_school_readiness.id)
    assert_not StudyHelperFlag.exists?(worrying_flag.id)
    assert_not Notification.exists?(worrying_notification.id)
    assert_not StudyHelperAlertWindow.exists?(alert_window.id)
    assert StudyHelperAlertWindow.exists?(other_window.id)

    # Unsettled spend hold survives intact with personal fields scrubbed.
    open_hold.reload
    assert_equal "ambiguous_hold", open_hold.status
    assert_equal 48_000, open_hold.reserved_microdollars
    assert_nil open_hold.requester_user_id
    assert_nil open_hold.subject_user_id
    assert_nil open_hold.cohort_id
    assert_equal 48_000, ledger.reload.held_microdollars

    # Staff DM card endpoint returns 404 once the thread is purged.
    staff = @mine[:staff]
    staff_context = SchoolContext.from_membership(@school.school_memberships.find_by!(user: staff))
    assert_nil StudyHelper::ConversationAccess.dm_card_thread(staff, staff_context, @mine[:dm_message].id)

    # Purging a staff user nulls set_by_user_id and recorded_by_user_id across helper tables at that school only.
    classmate_readiness = StudyHelperReadiness.create!(school: @school, user: @classmate, status: "adult", set_by_user: @owner)
    test_cohort = StudyHelperTestCohort.create!(school: @school, cohort: @classmates[:thread].cohort, daily_limit_override: 6, set_by_user: @owner)
    other_test_cohort = StudyHelperTestCohort.create!(school: @other_school, cohort: @elsewhere[:thread].cohort, daily_limit_override: 6, set_by_user: @owner)
    gate_record = StudyHelperGateRecord.create!(
      school: @school, curriculum: @classmates[:thread].curriculum, version_set: StudyHelper::VersionSet.current,
      version_set_digest: StudyHelper::VersionSet.digest(StudyHelper::VersionSet.current),
      report: { "ok" => true }, approved_at: now, recorded_by_user: @owner
    )
    other_gate_record = StudyHelperGateRecord.create!(
      school: @other_school, curriculum: @elsewhere[:thread].curriculum, version_set: StudyHelper::VersionSet.current,
      version_set_digest: StudyHelper::VersionSet.digest(StudyHelper::VersionSet.current),
      report: { "ok" => true }, approved_at: now, recorded_by_user: @owner
    )
    block_check = StudyHelperBlockCheck.create!(
      school: @school, curriculum: @classmates[:thread].curriculum, content_block: @classmates[:thread].content_block,
      gate_record: gate_record, kind: "gate_fixture", version_set_digest: gate_record.version_set_digest,
      fingerprint: "d" * 64, fingerprint_version: 1, passed: true, report: {}, recorded_by_user: @owner, recorded_at: now
    )
    other_block_check = StudyHelperBlockCheck.create!(
      school: @other_school, curriculum: @elsewhere[:thread].curriculum, content_block: @elsewhere[:thread].content_block,
      gate_record: other_gate_record, kind: "gate_fixture", version_set_digest: other_gate_record.version_set_digest,
      fingerprint: "e" * 64, fingerprint_version: 1, passed: true, report: {}, recorded_by_user: @owner, recorded_at: now
    )

    staff_result = Ai::OperatorPurger.new.call(school: @school, target_user_id: @owner.id, actor: @owner, feature_key: "study_helper")
    assert staff_result.ok?

    assert_nil classmate_readiness.reload.set_by_user_id
    assert_nil test_cohort.reload.set_by_user_id
    assert_nil gate_record.reload.recorded_by_user_id
    assert_nil block_check.reload.recorded_by_user_id

    assert_equal @owner.id, other_school_readiness.reload.set_by_user_id
    assert_equal @owner.id, other_test_cohort.reload.set_by_user_id
    assert_equal @owner.id, other_gate_record.reload.recorded_by_user_id
    assert_equal @owner.id, other_block_check.reload.recorded_by_user_id
  end

  test "message text stays out of the logs while the helper's rows are purged" do
    io = StringIO.new
    original = ActiveRecord::Base.logger
    ActiveRecord::Base.logger = ActiveSupport::Logger.new(io)
    ActiveRecord::Base.connection.unprepared_statement { purge(feature_key: "study_helper") }
    ActiveRecord::Base.logger = original

    refute_includes io.string, SECRET
  ensure
    ActiveRecord::Base.logger = original
  end

  private

  def purge(feature_key: nil)
    Ai::OperatorPurger.new.call(school: @school, target_user_id: @learner.id, actor: @owner, feature_key: feature_key)
  end

  def records_for(school, user)
    curriculum = Curriculum.create!(name: "Purge #{SecureRandom.hex(3)}", school_id: school.id)
    cohort = Cohort.create!(name: "Cohort #{SecureRandom.hex(3)}", curriculum: curriculum, school_id: school.id, start_date: Date.current, status: :active)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "Loops", position: 0, release_day: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum", body: "Add up items.", solution: "total")
    now = Time.current
    thread = StudyHelperThread.create!(school: school, cohort: cohort, user: user, curriculum: curriculum, content_block: block,
      learner_visible: true, message_count: 3, last_message_at: now, metadata_expires_at: now + 1.year)
    turn = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: school, user: user, cohort: cohort, thread: thread, client_request_id: SecureRandom.hex(8),
      request_digest: "a" * 64, block_fingerprint: "b" * 64, status: "completed", deadline_at: now + 1.minute, completed_at: now,
      metadata_expires_at: now + 1.year
    )
    rows = [ [ "student", "student", "student" ], [ "assistant", "reply", "student" ], [ "assistant", "blocked", "staff_only" ] ].map do |role, kind, visibility|
      { school_id: school.id, thread_id: thread.id, turn_id: turn.id, role: role, kind: kind, visibility: visibility,
        body: "#{SECRET} #{kind}", content_expires_at: now + 90.days, created_at: now, **StudyHelper::VersionSet.current.transform_keys(&:to_sym) }
    end
    messages = StudyHelperMessage.create_quietly!(rows)
    flag = StudyHelperFlag.create!(school: school, thread: thread, kind: "reached_step_4", turn: turn, message: messages[1], created_at: now,
      metadata_expires_at: now + 1.year)
    counter = StudyHelperExerciseCounter.create!(school: school, cohort: cohort, user: user, curriculum: curriculum, content_block: block,
      examples_used: 1, read_error_digests: [ "c" * 64 ], metadata_expires_at: now + 1.year)
    ack = StudyHelperDisclosureAck.acknowledge!(school_id: school.id, user_id: user.id)
    mark = StudyHelperReviewMark.create!(school: school, thread: thread, reviewer: @owner, sample_week: now.to_date.beginning_of_week(:monday),
      verdict: "problem", note: "#{SECRET} note", marked_at: now, content_expires_at: now + 90.days, metadata_expires_at: now + 1.year)
    # Ask Leon: a help request linking the thread, with its flag.
    school.school_memberships.find_or_create_by!(user: user) { |membership| membership.assign_attributes(role: :student, state: :active) }
    Enrollment.create!(user: user, cohort: cohort, status: :active)
    request = HelpRequest.create!(student: user, cohort: cohort, context_type: :exercise, context_source: :primary, context_id: block.id,
      context_label: "Sum", context_path: "/lessons/#{lesson.id}", category: :concept, message: "Still stuck.")
    link = StudyHelperHelpRequestLink.create!(school: school, help_request: request, thread: thread, created_at: now)
    StudyHelperFlag.create!(school: school, thread: thread, kind: "ask_leon", help_request: request, created_at: now, metadata_expires_at: now + 1.year)
    workspace = cohort.workspace || Workspace.create!(name: "Purge WS #{cohort.id}", slug: "purge-ws-#{cohort.id}", workspace_type: :cohort, cohort: cohort, school_id: school.id)
    staff = User.create!(clerk_id: "shpurge_staff_#{SecureRandom.hex(3)}", email: "staff-#{SecureRandom.hex(3)}@example.test", role: :admin)
    school.school_memberships.create!(user: staff, role: :admin, state: :active)
    dm = DirectConversation.find_or_create_for!(workspace: workspace, users: [ user, staff ])
    dm_message = dm.messages.new(school_id: school.id, author: user, body: "Still stuck.", source_type: "StudyHelperThread", source_id: thread.id)
    dm_message.save!(validate: false)
    StudyHelperFlag.create!(school: school, thread: thread, kind: "ask_leon", dm_message: dm_message, created_at: now, metadata_expires_at: now + 1.year)
    { thread: thread, turn: turn, ack: ack, message_ids: thread.messages.pluck(:id), flag: flag, counter: counter, mark: mark, request: request, link: link, dm_message: dm_message, staff: staff }
  end

  def assert_purged(records)
    assert_nil StudyHelperThread.find_by(id: records[:thread].id)
    assert_nil StudyHelperTurn.find_by(id: records[:turn].id)
    assert_nil StudyHelperDisclosureAck.find_by(id: records[:ack].id)
    assert_nil StudyHelperFlag.find_by(id: records[:flag].id)
    assert_nil StudyHelperExerciseCounter.find_by(id: records[:counter].id)
    assert_nil StudyHelperReviewMark.find_by(id: records[:mark].id)
    assert_empty StudyHelperMessage.where(id: records[:message_ids])
    assert_empty StudyHelperFlag.where(thread_id: records[:thread].id)
    assert HelpRequest.exists?(records[:request].id), "the help request is the Support queue's, not the helper's"
    assert_nil records[:link].reload.thread_id, "the link stays, with no conversation: staff see Conversation expired"
    assert Message.exists?(records[:dm_message].id), "the DM stays, and its source card reads as Shared item unavailable"
    membership = SchoolMembership.find_by!(school_id: records[:dm_message].school_id, user_id: records[:staff].id)
    card = MessageSource.json(records[:dm_message].reload, viewer: records[:staff], context: SchoolContext.from_membership(membership))
    assert_equal MessageSource::UNAVAILABLE_TITLE, card[:title]
    assert_equal true, card[:unavailable]
  end

  def assert_untouched(records)
    assert StudyHelperThread.exists?(records[:thread].id)
    assert StudyHelperTurn.exists?(records[:turn].id)
    assert StudyHelperDisclosureAck.exists?(records[:ack].id)
    assert StudyHelperFlag.exists?(records[:flag].id)
    assert StudyHelperExerciseCounter.exists?(records[:counter].id)
    assert_equal "#{SECRET} note", StudyHelperReviewMark.find(records[:mark].id).note
    assert_equal records[:message_ids].sort, StudyHelperMessage.where(id: records[:message_ids]).pluck(:id).sort
    assert_equal 3, StudyHelperMessage.where(id: records[:message_ids]).where("body LIKE ?", "#{SECRET}%").count, "message content is intact"
    assert_equal records[:thread].id, records[:link].reload.thread_id
  end
end
