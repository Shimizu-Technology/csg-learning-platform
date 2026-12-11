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
