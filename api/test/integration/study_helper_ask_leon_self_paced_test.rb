require "test_helper"
require "minitest/mock"

# Still stuck? Ask Leon for self-paced courses, DM source cards and
# support-ended / no-support states (p1.24; spec "Hand-off", design note G6/G7).
class StudyHelperAskLeonSelfPacedTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  PLACEHOLDER = MessageSource::UNAVAILABLE_TITLE

  setup do
    travel_to Time.utc(2026, 12, 11, 2, 0, 0)
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-sp-ask-#{SecureRandom.hex(3)}", name: "Self Paced School", time_zone: School.csg.time_zone)
    @other_school = School.create!(slug: "sh-sp-other-#{SecureRandom.hex(3)}", name: "Other School", time_zone: School.csg.time_zone)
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

    @owner = member!(:admin, @school)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    @admin = member!(:admin, @school)
    @instructor = member!(:instructor, @school, first_name: "Leon")
    @other_instructor = member!(:instructor, @school, first_name: "Sam")
    @other_admin = member!(:admin, @other_school)
    @observer = User.create!(clerk_id: "shsp_obs_#{SecureRandom.hex(3)}", email: "obs-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school.school_memberships.create!(user: @observer, role: :observer, state: :active)
    CommunityPolicyAcceptance.create!(school_id: @school.id, user_id: @observer.id, version: "2026-12-01", accepted_at: Time.current)
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)

    @curriculum = Curriculum.create!(name: "Python Self-Paced", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up `items` into `total`.", solution: "total = sum(items)")

    @cohort = Cohort.create!(name: "Python Self-Paced", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7,
      status: :active, course_delivery: :self_paced)
    @other_cohort = Cohort.create!(name: "Other Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7,
      status: :active, course_delivery: :self_paced)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @school.id)
    CohortInstructorAssignment.create!(user: @other_instructor, cohort: @other_cohort, school_id: @school.id)
    @cohort.update!(support_instructor: @instructor)
    @other_cohort.update!(support_instructor: @other_instructor)

    @workspace = @cohort.workspace || Workspace.create!(name: "SP WS", slug: "sp-ws-#{@cohort.id}", workspace_type: :cohort, cohort: @cohort, school_id: @school.id)
    @learner = learner!("ana", @cohort, support_expires_at: 2.weeks.from_now, access_expires_at: 10.months.from_now)
    @classmate = learner!("ben", @cohort, support_expires_at: 2.weeks.from_now, access_expires_at: 10.months.from_now)

    open_helper!(@cohort)
    @thread = thread!(@learner, @cohort)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
    travel_back
  end

  # Panel states: self-paced active, support ended (with and without access end date), and unavailable.

  test "self-paced panel returns course_question support and prefill with exercise path and support instructor" do
    panel(@learner, @block)
    assert_response :success
    body = response.parsed_body
    assert_equal true, body["available"]
    assert_equal({
      "mode" => "available",
      "instructor_first_name" => "Leon",
      "ended_on" => nil,
      "access_ends_on" => nil,
      "route" => "course_question"
    }, body.dig("limits", "support"))
    assert_equal({
      "exercise_label" => "Sum a list",
      "exercise_path" => "/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}#block-#{@block.id}",
      "open_help_request_id" => nil,
      "support_instructor_id" => @instructor.id
    }, body["ask_leon"])
  end

  test "self-paced panel with support ended keeps the helper on and returns ended_on and access_ends_on" do
    enrollment = @learner.enrollments.find_by!(cohort: @cohort)
    ended = Time.utc(2026, 12, 1, 2, 0, 0)
    access_end = Time.utc(2027, 10, 15, 2, 0, 0)
    enrollment.update!(support_expires_at: ended, access_expires_at: access_end)

    panel(@learner, @block)
    assert_response :success
    body = response.parsed_body
    assert_equal true, body["available"], "helper stays on after instructor support ends"
    assert_equal({
      "mode" => "ended",
      "instructor_first_name" => nil,
      "ended_on" => ended.in_time_zone(@school.time_zone).to_date.iso8601,
      "access_ends_on" => access_end.in_time_zone(@school.time_zone).to_date.iso8601,
      "route" => nil
    }, body.dig("limits", "support"))
    assert_nil body["ask_leon"]

    # Without an access end date, access_ends_on is null.
    enrollment.update!(access_expires_at: nil)
    panel(@learner, @block)
    assert_response :success
    assert_equal true, response.parsed_body["available"]
    assert_nil response.parsed_body.dig("limits", "support", "access_ends_on")
    assert_equal ended.in_time_zone(@school.time_zone).to_date.iso8601, response.parsed_body.dig("limits", "support", "ended_on")
  end

  test "self-paced panel with help requests disabled or instructor blocked reports unavailable support and nil ask_leon" do
    @cohort.update!(settings: (@cohort.settings || {}).merge("features" => { "help_requests" => false }))
    panel(@learner, @block)
    assert_response :success
    assert_equal({
      "mode" => "unavailable",
      "instructor_first_name" => nil,
      "ended_on" => nil,
      "access_ends_on" => nil,
      "route" => nil
    }, response.parsed_body.dig("limits", "support"))
    assert_nil response.parsed_body["ask_leon"]

    @cohort.update!(settings: (@cohort.settings || {}).merge("features" => { "help_requests" => true }))
    UserBlock.create!(blocker: @learner, blocked_user: @instructor)
    panel(@learner, @block)
    assert_response :success
    assert_equal "unavailable", response.parsed_body.dig("limits", "support", "mode")
    assert_nil response.parsed_body["ask_leon"]
  end

  test "self-paced panel gives no ask_leon prefill for unreadable or non-exercise blocks" do
    unpublished = Lesson.create!(curriculum_module: @module, title: "Draft", position: 1, release_day: 0, published: false)
    draft_block = unpublished.content_blocks.create!(block_type: :exercise, position: 0, title: "SECRET-DRAFT", body: "x")
    reading = @lesson.content_blocks.create!(block_type: :text, position: 1, title: "SECRET-TEXT", body: "x")

    [ draft_block, reading ].each do |block|
      panel(@learner, block)
      assert_response :success
      assert_nil response.parsed_body["ask_leon"]
      refute_includes response.body, "SECRET"
    end
  end

  # Draft never sent vs send attaches source and flags once.

  test "opening the DM without sending links and flags nothing; sending attaches the conversation and raises ask_leon once" do
    as_user(@learner) do
      post "/api/v1/direct_conversations", params: { cohort_id: @cohort.id, user_ids: [ @instructor.id ] }, headers: @headers, as: :json
    end
    assert_response :success
    dm_id = response.parsed_body.dig("direct_conversation", "id")

    assert_equal 0, Message.where(direct_conversation_id: dm_id).count, "draft never sent writes no message"
    assert_empty StudyHelperFlag.where(kind: "ask_leon"), "draft never sent raises no flag"

    as_user(@learner) do
      post "/api/v1/direct_conversations/#{dm_id}/messages", params: {
        body: "Question about: [Sum a list](/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}#block-#{@block.id})\n\nI'm still stuck on Sum a list after the hints.",
        client_message_id: "self-paced-ask-1",
        source_type: "study_helper_thread",
        source_id: @thread.id
      }, headers: @headers, as: :json
    end
    assert_response :created
    message_id = response.parsed_body.dig("message", "id")
    source = response.parsed_body.dig("message", "source")
    assert_equal({
      "type" => "study_helper_thread",
      "id" => @thread.id,
      "title" => "Sum a list",
      "lesson_id" => @lesson.id,
      "cohort_id" => @cohort.id,
      "learner_path" => "/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}&thread=#{@thread.id}#block-#{@block.id}"
    }, source)

    flags = StudyHelperFlag.where(thread: @thread, kind: "ask_leon").to_a
    assert_equal 1, flags.size
    assert_equal message_id, flags.sole.dm_message_id
    assert_nil flags.sole.help_request_id

    # Retrying the same client_message_id returns the saved message with no second flag.
    as_user(@learner) do
      post "/api/v1/direct_conversations/#{dm_id}/messages", params: {
        body: "Question about: [Sum a list](/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}#block-#{@block.id})\n\nI'm still stuck on Sum a list after the hints.",
        client_message_id: "self-paced-ask-1",
        source_type: "study_helper_thread",
        source_id: @thread.id
      }, headers: @headers, as: :json
    end
    assert_response :ok
    assert_equal 1, StudyHelperFlag.where(thread: @thread, kind: "ask_leon").count
  end

  test "staff attaching a learner's conversation raises no ask_leon flag" do
    dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ @instructor, @learner ])
    as_user(@instructor) do
      post "/api/v1/direct_conversations/#{dm.id}/messages", params: {
        body: "Let's look at your hint conversation together.",
        source_type: "study_helper_thread",
        source_id: @thread.id
      }, headers: @headers, as: :json
    end
    assert_response :created
    assert_equal "study_helper_thread", response.parsed_body.dig("message", "source", "type")
    assert_empty StudyHelperFlag.where(thread: @thread, kind: "ask_leon")
  end

  test "attachment rules reject another learner's thread, group DMs, staff-only threads, wrong cohorts, expired threads, channels and replies" do
    dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ @instructor, @learner ])
    group_dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ @instructor, @learner, @classmate ])
    channel = @workspace.channels.create!(name: "General", cohort: @cohort, school_id: @school.id)
    root = dm.messages.create!(school_id: @school.id, author: @learner, body: "Root")

    classmate_thread = thread!(@classmate, @cohort)
    staff_only_thread = thread!(@learner, @cohort, learner_visible: false)
    expired_thread = thread!(@learner, @cohort, metadata_expires_at: 1.minute.ago)
    other_enrollment = Enrollment.create!(user: @learner, cohort: @other_cohort, status: :active)
    ModuleAssignment.create!(enrollment: other_enrollment, curriculum_module: @module, unlocked: true)
    other_cohort_thread = thread!(@learner, @other_cohort)

    [
      [ dm, @learner, classmate_thread.id, "another learner's thread" ],
      [ dm, @learner, staff_only_thread.id, "staff-only thread" ],
      [ dm, @learner, expired_thread.id, "expired thread" ],
      [ dm, @learner, other_cohort_thread.id, "wrong cohort thread" ],
      [ group_dm, @learner, @thread.id, "group DM with another learner" ]
    ].each do |target_dm, actor, tid, label|
      as_user(actor) do
        post "/api/v1/direct_conversations/#{target_dm.id}/messages", params: {
          body: "Trying #{label}", source_type: "study_helper_thread", source_id: tid
        }, headers: @headers, as: :json
      end
      assert_response :unprocessable_entity, label
    end

    # Thread reply cannot carry a source.
    as_user(@learner) do
      post "/api/v1/direct_conversations/#{dm.id}/messages", params: {
        body: "Reply", parent_message_id: root.id, source_type: "study_helper_thread", source_id: @thread.id
      }, headers: @headers, as: :json
    end
    assert_response :unprocessable_entity

    # Channel message cannot carry a source.
    as_user(@instructor) do
      post "/api/v1/channels/#{channel.id}/messages", params: {
        body: "Channel", source_type: "study_helper_thread", source_id: @thread.id
      }, headers: @headers, as: :json
    end
    assert_response :unprocessable_entity

    # Observer cannot attach even a thread they own.
    @school.school_memberships.find_by!(user: @learner).update!(role: :observer)
    ObserverAcknowledgement.create!(school: @school, user: @learner, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    observer_ctx = SchoolContext.from_membership(@school.school_memberships.find_by!(user: @learner))
    refute MessageSource.attachable?(@thread, author: @learner, conversation: dm, context: observer_ctx)

    assert_empty StudyHelperFlag.where(kind: "ask_leon")
  end

  # Cards on both sides + per-viewer permission guard + purged/expired threads.

  test "cards open for assigned staff and owner, and show Shared item unavailable to another cohort's instructor, classmate, observer, other school and after purge" do
    dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ @admin, @instructor, @other_instructor, @learner, @classmate ])
    message = dm.messages.new(school_id: @school.id, author: @instructor, body: "Check thread", source_type: "StudyHelperThread", source_id: @thread.id)
    message.save!(validate: false)

    ctx_for = ->(user, school = @school) { SchoolContext.from_membership(school.school_memberships.find_by!(user: user)) }

    # Assigned instructor, school admin, and owning learner see the real card.
    [ @admin, @instructor, @learner ].each do |reader|
      ctx = ctx_for.call(reader)
      preloaded = MessageSource.preload([ message ], viewer: reader, context: ctx)
      card = MessageSource.json(message, viewer: reader, preloaded: preloaded, context: ctx)
      assert_equal @thread.id, card[:id], reader.email
      assert_equal "Sum a list", card[:title], reader.email
      assert_equal "/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}&thread=#{@thread.id}#block-#{@block.id}", card[:learner_path], reader.email
      assert_nil card[:unavailable], reader.email
    end

    # When the exercise block is absent, learner_path falls back to nil (no dead link).
    owner_ctx = ctx_for.call(@learner)
    message.association(:source).target = @thread
    @thread.stub(:content_block, nil) do
      blockless = MessageSource.json(message, viewer: @learner, context: owner_ctx)
      assert_equal @thread.id, blockless[:id]
      assert_equal "Hint helper conversation", blockless[:title]
      assert_nil blockless[:learner_path]
    end

    # Another cohort's instructor, classmate, observer, and another school's admin see "Shared item unavailable".
    [
      [ @other_instructor, ctx_for.call(@other_instructor), "other cohort instructor" ],
      [ @classmate, ctx_for.call(@classmate), "other learner" ],
      [ @observer, ctx_for.call(@observer), "observer" ],
      [ @other_admin, ctx_for.call(@other_admin, @other_school), "other school admin" ]
    ].each do |reader, ctx, label|
      preloaded = MessageSource.preload([ message ], viewer: reader, context: ctx)
      card = MessageSource.json(message, viewer: reader, preloaded: preloaded, context: ctx)
      assert_equal PLACEHOLDER, card[:title], label
      assert_nil card[:id], label
      assert_nil card[:learner_path], label
      assert_equal true, card[:unavailable], label
    end

    # Broadcast preload_recipients decides each recipient independently.
    recipients = [ @admin, @instructor, @other_instructor, @learner, @classmate, @observer ]
    contexts = recipients.index_by(&:id).transform_values { |u| ctx_for.call(u) }
    by_user = MessageSource.preload_recipients(message, recipients, contexts: contexts, school: @school)
    [ @admin, @instructor, @learner ].each do |reader|
      card = MessageSource.json(message, viewer: reader, preloaded: by_user[reader.id], context: contexts[reader.id])
      assert_equal @thread.id, card[:id], "broadcast #{reader.email}"
    end
    [ @other_instructor, @classmate, @observer ].each do |reader|
      card = MessageSource.json(message, viewer: reader, preloaded: by_user[reader.id], context: contexts[reader.id])
      assert_equal PLACEHOLDER, card[:title], "broadcast #{reader.email}"
      assert_equal true, card[:unavailable], "broadcast #{reader.email}"
    end

    # Expired thread shows Shared item unavailable to everyone.
    @thread.update!(metadata_expires_at: 1.minute.ago)
    [ @admin, @instructor, @learner ].each do |reader|
      ctx = ctx_for.call(reader)
      card = MessageSource.json(message.reload, viewer: reader, context: ctx)
      assert_equal PLACEHOLDER, card[:title], "expired #{reader.email}"
      assert_equal true, card[:unavailable], "expired #{reader.email}"
    end

    # Purged/deleted thread still returns the unavailable card (not nil).
    @thread.destroy!
    [ @admin, @instructor, @learner ].each do |reader|
      ctx = ctx_for.call(reader)
      card = MessageSource.json(message.reload, viewer: reader, context: ctx)
      assert_equal "study_helper_thread", card[:type]
      assert_equal PLACEHOLDER, card[:title], "purged #{reader.email}"
      assert_nil card[:id]
      assert_equal true, card[:unavailable]
    end
  end

  # DM card staff endpoint, permissions guard, and conversation_read audit logging with access_path: "dm_card".

  test "assigned staff open the conversation and transcript from the DM card, each read logged with dm_card or transcript_copy" do
    dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ @instructor, @learner ])
    as_user(@learner) do
      post "/api/v1/direct_conversations/#{dm.id}/messages", params: {
        body: "Still stuck.", source_type: "study_helper_thread", source_id: @thread.id
      }, headers: @headers, as: :json
    end
    assert_response :created
    message_id = response.parsed_body.dig("message", "id")

    as_user(@instructor) do
      get "/api/v1/study_helper/dm_cards/#{message_id}", headers: @headers
    end
    assert_response :success
    assert_equal @thread.id, response.parsed_body.dig("conversation", "id")
    assert_equal 2, response.parsed_body.dig("conversation", "messages").size

    event = AiAuditEvent.where(event_type: "conversation_read", actor_user_id: @instructor.id).sole
    assert_equal @school.id, event.school_id
    assert_equal @learner.id, event.subject_user_id
    assert_equal @cohort.id, event.cohort_id
    assert_equal "dm_card", event.payload_meta["access_path"]
    assert_equal @thread.id, event.payload_meta["conversation_id"]
    assert_equal @block.id, event.payload_meta["content_block_id"]

    as_user(@instructor) do
      get "/api/v1/study_helper/dm_cards/#{message_id}/transcript", headers: @headers
    end
    assert_response :success
    assert_includes response.parsed_body.fetch("transcript"), "Why is my total 0?"
    assert_equal %w[dm_card transcript_copy], AiAuditEvent.where(event_type: "conversation_read").order(:id).pluck(Arel.sql("payload_meta->>'access_path'"))
  end

  test "dm_cards guard refuses another cohort's instructor, non-member staff, learners, observers, other schools, expired/purged threads, and maintenance" do
    dm = DirectConversation.find_or_create_for!(workspace: @workspace, users: [ @instructor, @other_instructor, @learner ])
    message = dm.messages.new(school_id: @school.id, author: @learner, body: "Stuck.", source_type: "StudyHelperThread", source_id: @thread.id)
    message.save!(validate: false)

    # Another cohort's instructor (even in the same DM!), an admin not in the DM, and another school's admin -> 404.
    [
      [ @other_instructor, @school, :not_found, "other cohort instructor" ],
      [ @admin, @school, :not_found, "staff not in the DM" ],
      [ @other_admin, @other_school, :not_found, "other school admin" ],
      [ @learner, @school, :forbidden, "learner author" ],
      [ @classmate, @school, :forbidden, "other learner" ],
      [ @observer, @school, :forbidden, "observer" ]
    ].each do |actor, school, expected_status, label|
      as_user(actor, school: school) { get "/api/v1/study_helper/dm_cards/#{message.id}", headers: @headers }
      assert_response expected_status, "show: #{label}"
      as_user(actor, school: school) { get "/api/v1/study_helper/dm_cards/#{message.id}/transcript", headers: @headers }
      assert_response expected_status, "transcript: #{label}"
    end
    assert_empty AiAuditEvent.where(event_type: "conversation_read"), "denied reads log nothing"

    # A DM message without a StudyHelperThread source -> 404.
    plain = dm.messages.create!(school_id: @school.id, author: @learner, body: "Plain")
    as_user(@instructor) { get "/api/v1/study_helper/dm_cards/#{plain.id}", headers: @headers }
    assert_response :not_found

    # Maintenance mode refuses logged reads with 503.
    MaintenanceMode.stub(:enabled?, true) do
      as_user(@instructor) { get "/api/v1/study_helper/dm_cards/#{message.id}", headers: @headers }
      assert_response :service_unavailable
      as_user(@instructor) { get "/api/v1/study_helper/dm_cards/#{message.id}/transcript", headers: @headers }
      assert_response :service_unavailable
    end

    # Expired thread -> 404.
    @thread.update!(metadata_expires_at: 1.minute.ago)
    as_user(@instructor) { get "/api/v1/study_helper/dm_cards/#{message.id}", headers: @headers }
    assert_response :not_found

    # Purged thread -> 404.
    @thread.destroy!
    as_user(@instructor) { get "/api/v1/study_helper/dm_cards/#{message.id}", headers: @headers }
    assert_response :not_found
    assert_empty AiAuditEvent.where(event_type: "conversation_read")
  end

  test "panel thread query parameter opens the requested owned live thread even when a newer thread exists on the same block" do
    newer = thread!(@learner, @cohort)
    newer.update_column(:last_message_at, 5.minutes.from_now)
    classmate_thread = thread!(@classmate, @cohort)
    other_block = @lesson.content_blocks.create!(block_type: :exercise, position: 2, title: "Count items", study_helper_setting: :hints_on, body: "Count.")
    other_block_thread = StudyHelperThread.create!(school_id: @school.id, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: other_block,
      learner_visible: true, ladder_step: 1, highest_step: 1, message_count: 2, last_message_at: Time.current, metadata_expires_at: 1.year.from_now)
    expired_thread = thread!(@learner, @cohort, metadata_expires_at: 1.minute.ago)

    # Without thread param, panel returns the newest thread and lists the older one under earlier_threads.
    panel(@learner, @block)
    assert_response :success
    assert_equal newer.id, response.parsed_body.dig("thread", "id")
    assert_equal [ @thread.id ], response.parsed_body.fetch("earlier_threads").map { |t| t["id"] }

    # With thread=<older>, panel opens the older thread and lists the newer one under earlier_threads.
    as_user(@learner) do
      get "/api/v1/study_helper/panel", params: { cohort_id: @cohort.id, content_block_id: @block.id, thread: @thread.id }, headers: @headers
    end
    assert_response :success
    assert_equal @thread.id, response.parsed_body.dig("thread", "id")
    assert_equal [ newer.id ], response.parsed_body.fetch("earlier_threads").map { |t| t["id"] }

    # Another learner's thread, another block's thread, expired thread, and malformed ids are ignored safely.
    [ classmate_thread.id, other_block_thread.id, expired_thread.id, "abc", 0 ].each do |bad_id|
      as_user(@learner) do
        get "/api/v1/study_helper/panel", params: { cohort_id: @cohort.id, content_block_id: @block.id, thread: bad_id }, headers: @headers
      end
      assert_response :success
      assert_equal newer.id, response.parsed_body.dig("thread", "id"), "ignored thread=#{bad_id}"
    end
  end

  private

  def member!(role, school, first_name: "Staff")
    user = User.create!(clerk_id: "shsp_#{role}_#{SecureRandom.hex(3)}", email: "#{role}-#{SecureRandom.hex(3)}@example.test",
      role: role, first_name: first_name, last_name: "Person")
    school.school_memberships.create!(user: user, role: role, state: :active)
    CommunityPolicyAcceptance.create!(school_id: school.id, user_id: user.id, version: "2026-12-01", accepted_at: Time.current)
    user
  end

  def learner!(tag, cohort, support_expires_at:, access_expires_at:)
    user = User.create!(clerk_id: "shsp_#{tag}_#{SecureRandom.hex(3)}", email: "#{tag}-#{SecureRandom.hex(3)}@example.test",
      role: :student, first_name: tag.capitalize, last_name: "Learner")
    @school.school_memberships.create!(user: user, role: :student, state: :active)
    CommunityPolicyAcceptance.create!(school_id: @school.id, user_id: user.id, version: "2026-12-01", accepted_at: Time.current)
    enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active, support_expires_at: support_expires_at, access_expires_at: access_expires_at)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @module, unlocked: true)
    StudyHelperReadiness.set!(school_id: @school.id, user_id: user.id, status: "adult", family_notified_on: nil, actor: @owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: user.id)
    user
  end

  def open_helper!(cohort)
    AiFeatureApproval.create!(school: @school, feature_key: "study_helper", status: :active,
      approved_by_user: @owner, effective_on: Date.current, approval_reference: "SP-TEST",
      permitted_use: "Self-paced Ask Leon test", policy_version: "2026-12-06",
      disclosure_summary: "Synthetic test approval.")
    setting = SchoolSetting.find_or_create_by!(school_id: @school.id)
    setting.update!(features: setting.features.to_h.merge("ai_study_helper" => true, "help_requests" => true))
    cohort.update!(settings: (cohort.settings || {}).merge("features" => { "ai_study_helper" => true, "help_requests" => true }))
    StudyHelperGateRecord.create!(school: @school, curriculum: @curriculum, version_set: StudyHelper::VersionSet.current,
      version_set_digest: StudyHelper::VersionSet.digest, report: { "passed" => true }, approved_at: Time.current, recorded_by_user: @owner)
    StudyHelperBlockCheck.create!(school: @school, curriculum: @curriculum, content_block: @block, kind: "block_check",
      version_set_digest: StudyHelper::VersionSet.digest, fingerprint: StudyHelper::BlockFingerprint.for(@block),
      fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, report: { "passed" => true },
      recorded_by_user: @owner, recorded_at: Time.current)
    AiFeatureBudget.create!(school: @school, feature_key: "study_helper", monthly_limit_microdollars: 10_000_000)
  end

  def thread!(learner, cohort, learner_visible: true, metadata_expires_at: 1.year.from_now)
    now = Time.current
    t = StudyHelperThread.create!(school_id: @school.id, cohort: cohort, user: learner, curriculum: @curriculum, content_block: @block,
      learner_visible: learner_visible, ladder_step: 2, highest_step: 2, message_count: 2, last_message_at: now, metadata_expires_at: metadata_expires_at)
    StudyHelperMessage.create_quietly!([
      { school_id: @school.id, thread_id: t.id, role: "student", kind: "student", visibility: "student", body: "Why is my total 0?",
        ladder_step: 0, content_expires_at: now + 90.days, created_at: now, **StudyHelper::VersionSet.current.transform_keys(&:to_sym) },
      { school_id: @school.id, thread_id: t.id, role: "assistant", kind: "reply", visibility: "student", body: "What does total hold before the loop?",
        ladder_step: 0, content_expires_at: now + 90.days, created_at: now, **StudyHelper::VersionSet.current.transform_keys(&:to_sym) }
    ])
    t
  end

  def panel(user, block, cohort: @cohort)
    as_user(user) { get "/api/v1/study_helper/panel", params: { cohort_id: cohort.id, content_block_id: block.id }, headers: @headers }
  end

  def as_user(user, school: @school)
    @headers = { "Authorization" => "Bearer test_token_#{user.id}", "X-School-Slug" => school.slug }
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" }) { yield }
  end
end
