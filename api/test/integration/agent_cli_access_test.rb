require "test_helper"
require "support/legacy_csg_stamp"

class AgentCliAccessTest < ActionDispatch::IntegrationTest
  include LegacyCsgStamp

  def setup
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: "Code School of Guam", time_zone: "Pacific/Guam")
    ApiRateLimits::STORE.clear
    Api::V1::Agent::MessagesController::RATE_LIMIT_STORE.clear

    @curriculum = Curriculum.create!(name: "Agent CLI curriculum")
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week 1", position: 0)
    @lesson = Lesson.create!(curriculum_module: @module, title: "Intro Lesson", position: 0, release_day: 1, published: true)
    @rubric = Rubric.create!(
      curriculum: @curriculum,
      title: "Core Rubric",
      rubric_criteria_attributes: [ { title: "Clarity", description: "Code is easy to read", position: 0 } ]
    )
    @criterion = @rubric.rubric_criteria.first!
    @block = ContentBlock.create!(
      lesson: @lesson,
      block_type: :exercise,
      title: "FizzBuzz",
      position: 0,
      rubric: @rubric
    )
    @cohort = Cohort.create!(curriculum: @curriculum, name: "Agent CLI Cohort", start_date: Date.current, status: :active)
    @channel = @cohort.channels.find_by!(name: "Class Chat")

    @admin = create_user("cliadmin", :admin)
    @student = create_user("clistudent", :student)
    @enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
    @conversation = DirectConversation.find_or_create_for!(workspace: @cohort.workspace, users: [ @admin, @student ])

    @channel_message = @channel.messages.create!(author: @student, body: "Unique needle in channel")
    @thread_reply = @channel.messages.create!(author: @student, body: "Thread follow up", parent_message: @channel_message)
    @dm_message = @conversation.messages.create!(author: @student, body: "Private question needle")
    @notification = Notification.create!(
      user: @admin,
      notification_type: :direct_message,
      title: "New DM",
      body: "Private question needle",
      path: "/messages/dm/#{@conversation.id}",
      notifiable: @dm_message
    )

    @help_request = HelpRequest.create!(
      student: @student,
      cohort: @cohort,
      context_type: :lesson,
      context_source: :primary,
      context_id: @lesson.id,
      context_label: @lesson.title,
      context_path: "/lessons/#{@lesson.id}",
      category: :concept,
      urgency: :normal,
      message: "Need help with loops"
    )
    @submission = Submission.create!(
      user: @student,
      enrollment: @enrollment,
      content_block: @block,
      text: "puts 'hello'"
    )
    stamp_csg!
    # Learner work stays NULL after the stamp; production rows carry the school.
    learner_work = [ @submission, @help_request, @notification, @conversation, *@conversation.direct_conversation_members,
      @channel_message, @thread_reply, @dm_message ]
    learner_work.each do |record|
      ownership = { "school_id" => @csg.id, "curriculum_id" => @curriculum.id }.slice(*record.class.column_names)
      record.class.where(id: record.id).update_all(ownership)
    end
    ([ @cohort, @channel, @enrollment ] + learner_work).each(&:reload)
    # Scoped endpoints accept agent tokens only while school scoping is on.
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
  end

  def teardown
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
  end

  test "read scope allows every allowlisted GET action and leaves unread state and user last_seen_at untouched" do
    record, token = AgentPostingToken.issue!(user: @admin, name: "Reader", scopes: [ "read" ])
    read_state = @admin.channel_read_states.create!(channel: @channel, last_read_at: 1.day.ago)
    dm_member = @conversation.direct_conversation_members.find_by!(user: @admin)
    original_dm_read_at = dm_member.last_read_at
    original_last_seen = @admin.last_seen_at

    [
      "/api/v1/grading_queue",
      "/api/v1/submissions",
      "/api/v1/submissions/#{@submission.id}",
      "/api/v1/help_requests",
      "/api/v1/help_requests/#{@help_request.id}",
      "/api/v1/support_queue",
      "/api/v1/channels",
      "/api/v1/channels/#{@channel.id}",
      "/api/v1/direct_conversations",
      "/api/v1/direct_conversations/#{@conversation.id}",
      "/api/v1/messages/#{@channel_message.id}/thread",
      "/api/v1/messages/search?q=needle"
    ].each do |path|
      get path, headers: auth_headers(token)
      assert_response :success, "Expected 200 on #{path}, got #{response.status}: #{response.body}"
      assert_equal "no-store", response.headers["Cache-Control"]
    end

    assert_equal read_state.last_read_at, read_state.reload.last_read_at
    assert_nil read_state.last_read_message_id
    assert_nil dm_member.reload.last_read_at
    assert_nil @notification.reload.read_at
    assert_nil @admin.reload.last_seen_at
    assert record.reload.last_used_at.present?
  end

  test "each scope is refused on actions requiring another scope with 403 forbidden_scope" do
    _, read_token = AgentPostingToken.issue!(user: @admin, name: "Read only", scopes: [ "read" ])
    _, msg_token = AgentPostingToken.issue!(user: @admin, name: "Messages only", scopes: [ "messages:write" ])
    _, grade_token = AgentPostingToken.issue!(user: @admin, name: "Grading only", scopes: [ "grading:write" ])

    # read token cannot write messages, reply to help requests, or grade
    post "/api/v1/agent/messages",
      params: { channel_id: @channel.id, body: "Nope" },
      headers: auth_headers(read_token).merge("Idempotency-Key" => "scope-deny-0001"),
      as: :json
    assert_forbidden_scope("messages:write")

    post "/api/v1/help_requests/#{@help_request.id}/replies",
      params: { reply: { body: "Nope" } },
      headers: auth_headers(read_token),
      as: :json
    assert_forbidden_scope("messages:write")

    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: { grade: "A", feedback: "Good", base_submission_updated_at: @submission.updated_at.iso8601(6) },
      headers: auth_headers(read_token),
      as: :json
    assert_forbidden_scope("grading:write")

    # messages:write token cannot read or grade
    get "/api/v1/grading_queue", headers: auth_headers(msg_token)
    assert_forbidden_scope("read")

    get "/api/v1/help_requests", headers: auth_headers(msg_token)
    assert_forbidden_scope("read")

    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: { grade: "A", feedback: "Good", base_submission_updated_at: @submission.updated_at.iso8601(6) },
      headers: auth_headers(msg_token),
      as: :json
    assert_forbidden_scope("grading:write")

    # grading:write token cannot read or write messages/help replies
    get "/api/v1/submissions", headers: auth_headers(grade_token)
    assert_forbidden_scope("read")

    post "/api/v1/agent/messages",
      params: { channel_id: @channel.id, body: "Nope" },
      headers: auth_headers(grade_token).merge("Idempotency-Key" => "scope-deny-0002"),
      as: :json
    assert_forbidden_scope("messages:write")

    post "/api/v1/help_requests/#{@help_request.id}/replies",
      params: { reply: { body: "Nope" } },
      headers: auth_headers(grade_token),
      as: :json
    assert_forbidden_scope("messages:write")
  end

  test "off-allowlist endpoints refuse even a full-scope agent token with 401" do
    _, full_token = AgentPostingToken.issue!(
      user: @admin,
      name: "Full CLI",
      scopes: AgentPostingToken::SCOPES
    )

    get "/api/v1/users", headers: auth_headers(full_token)
    assert_response :unauthorized

    get "/api/v1/agent_posting_tokens", headers: auth_headers(full_token)
    assert_response :unauthorized

    patch "/api/v1/channels/#{@channel.id}/read", headers: auth_headers(full_token), as: :json
    assert_response :unauthorized

    patch "/api/v1/direct_conversations/#{@conversation.id}/read", headers: auth_headers(full_token), as: :json
    assert_response :unauthorized

    post "/api/v1/channels/#{@channel.id}/messages", params: { body: "Direct post" }, headers: auth_headers(full_token), as: :json
    assert_response :unauthorized

    patch "/api/v1/help_requests/#{@help_request.id}", params: { help_request: { status: "acknowledged" } }, headers: auth_headers(full_token), as: :json
    assert_response :unauthorized
  end

  test "messages:write allows help request replies with idempotency and activity traceability" do
    record, token = AgentPostingToken.issue!(user: @admin, name: "Support bot", scopes: [ "messages:write" ])

    assert_difference("HelpRequestReply.count", 1) do
      assert_difference("ActivityEvent.where(event_type: 'help_request_replied', agent_posting_token_id: record.id).count", 1) do
        post "/api/v1/help_requests/#{@help_request.id}/replies",
          params: { reply: { body: "Try checking your loop condition.", resolve: false, client_request_id: "hafa-reply-0001" } },
          headers: auth_headers(token),
          as: :json
      end
    end
    assert_response :created
    reply_id = JSON.parse(response.body).dig("reply", "id")
    event = ActivityEvent.find_by!(event_type: "help_request_replied", record_type: "HelpRequestReply", record_id: reply_id)
    assert_equal record.id, event.agent_posting_token_id
    assert_equal @admin.id, event.actor_id
    assert_equal @student.id, event.subject_user_id

    # Retry with the same client_request_id replays without duplicating reply or audit event
    assert_no_difference([ "HelpRequestReply.count", "ActivityEvent.count" ]) do
      post "/api/v1/help_requests/#{@help_request.id}/replies",
        params: { reply: { body: "Try checking your loop condition.", resolve: false, client_request_id: "hafa-reply-0001" } },
        headers: auth_headers(token),
        as: :json
    end
    assert_response :created
    assert_equal true, JSON.parse(response.body).fetch("replayed")
  end

  test "grading:write enforces stale 409, rubric completeness, Redo feedback rule, and records token traceability" do
    record, token = AgentPostingToken.issue!(user: @admin, name: "Grader bot", scopes: [ "grading:write" ])

    # Stale timestamp returns 409
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "A",
        feedback: "Great work",
        base_submission_updated_at: 1.hour.ago.iso8601(6),
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", feedback: "Clear" } ]
      },
      headers: auth_headers(token),
      as: :json
    assert_response :conflict
    assert_equal "stale_submission", JSON.parse(response.body).fetch("code")

    # Redo without feedback returns 422
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "R",
        feedback: "   ",
        base_submission_updated_at: @submission.updated_at.iso8601(6)
      },
      headers: auth_headers(token),
      as: :json
    assert_response :unprocessable_entity
    assert_includes JSON.parse(response.body).fetch("errors").first, "Write feedback before choosing Redo"

    # Passing grade with incomplete rubric returns 422
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "A",
        feedback: "Great work",
        base_submission_updated_at: @submission.updated_at.iso8601(6),
        criterion_results: []
      },
      headers: auth_headers(token),
      as: :json
    assert_response :unprocessable_entity

    # Valid grade saves and links ActivityEvent to the agent token
    assert_difference("ActivityEvent.where(event_type: 'submission_graded', agent_posting_token_id: record.id).count", 1) do
      patch "/api/v1/submissions/#{@submission.id}/grade",
        params: {
          grade: "A",
          feedback: "Clean solution!",
          base_submission_updated_at: @submission.updated_at.iso8601(6),
          criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", feedback: "Clear" } ]
        },
        headers: auth_headers(token),
        as: :json
    end
    assert_response :success
    assert_equal "A", @submission.reload.grade
    event = ActivityEvent.where(event_type: "submission_graded", record_type: "Submission", record_id: @submission.id).last
    assert_equal record.id, event.agent_posting_token_id
  end

  test "revoked, expired, archived, and demoted owner tokens are refused on allowlisted endpoints" do
    revoked_record, revoked_token = AgentPostingToken.issue!(user: @admin, name: "Revoked", scopes: [ "read" ])
    revoked_record.revoke!
    get "/api/v1/channels", headers: auth_headers(revoked_token)
    assert_response :unauthorized

    expired_record, expired_token = AgentPostingToken.issue!(user: @admin, name: "Expired", scopes: [ "read" ], expires_at: 1.hour.from_now)
    expired_record.update_column(:expires_at, 1.minute.ago)
    get "/api/v1/channels", headers: auth_headers(expired_token)
    assert_response :unauthorized

    archived_admin = create_user("archivedadmin", :admin)
    _, archived_token = AgentPostingToken.issue!(user: archived_admin, name: "Archived", scopes: [ "read" ])
    archived_admin.update!(archived_at: Time.current)
    get "/api/v1/channels", headers: auth_headers(archived_token)
    assert_response :unauthorized

    demoted_admin = create_user("demotedadmin", :admin)
    _, demoted_token = AgentPostingToken.issue!(user: demoted_admin, name: "Demoted", scopes: [ "read" ])
    SchoolMembership.find_by!(school: @csg, user: demoted_admin).update!(role: :instructor)
    get "/api/v1/channels", headers: auth_headers(demoted_token)
    assert_response :unauthorized
  end

  test "agent token is pinned to its school and refuses a different X-School-Slug" do
    other_school = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    SchoolMembership.create!(school: other_school, user: @admin, role: :admin, state: :active)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    csg_context = SchoolContext.resolve(user: @admin, selector: @csg.slug)
    _, csg_token = AgentPostingToken.issue!(user: @admin, name: "CSG CLI", scopes: [ "read" ], context: csg_context)

    # Matching selector succeeds
    get "/api/v1/channels", headers: auth_headers(csg_token).merge("X-School-Slug" => "csg")
    assert_response :success

    # Omitting selector pins to token's own school even though admin has two schools
    get "/api/v1/channels", headers: auth_headers(csg_token)
    assert_response :success

    # Different X-School-Slug is refused
    get "/api/v1/channels", headers: auth_headers(csg_token).merge("X-School-Slug" => "actualize")
    assert_response :forbidden
  end

  test "with school scoping off, only the isolated messages endpoint accepts a CSG key" do
    other_school = School.create!(slug: "actualize-off", name: "Actualize", time_zone: "America/Chicago")
    SchoolMembership.create!(school: other_school, user: @admin, role: :admin, state: :active)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize-off"
    csg_token, other_token = [ School::CSG_SLUG, other_school.slug ].map do |slug|
      AgentPostingToken.issue!(user: @admin, name: "#{slug} key", scopes: AgentPostingToken::SCOPES,
        context: SchoolContext.resolve(user: @admin, selector: slug)).last
    end

    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    [ "/api/v1/channels", "/api/v1/help_requests", "/api/v1/support_queue", "/api/v1/submissions/#{@submission.id}" ].each do |path|
      get path, headers: auth_headers(csg_token)
      assert_response :unauthorized, path
    end
    assert_no_difference "HelpRequestReply.count" do
      post "/api/v1/help_requests/#{@help_request.id}/replies",
        params: { reply: { body: "Not scoped", client_request_id: "flag-off-0001" } },
        headers: auth_headers(csg_token), as: :json
    end
    assert_response :unauthorized

    message = { channel_id: @channel.id, body: "Still posts" }
    post "/api/v1/agent/messages", params: message, headers: auth_headers(other_token).merge("Idempotency-Key" => "flag-off-key-02"), as: :json
    assert_response :unauthorized
    post "/api/v1/agent/messages", params: message, headers: auth_headers(csg_token).merge("Idempotency-Key" => "flag-off-key-01"), as: :json
    assert_response :created
  end

  test "help_request_replied activity events appear under the work category" do
    _, token = AgentPostingToken.issue!(user: @admin, name: "Support bot", scopes: [ "messages:write" ])

    post "/api/v1/help_requests/#{@help_request.id}/replies",
      params: { reply: { body: "Check your loop bounds.", resolve: false, client_request_id: "hafa-work-cat-01" } },
      headers: auth_headers(token),
      as: :json
    assert_response :created

    get "/api/v1/activity_events", params: { feed: "school", category: "work" }, headers: clerk_headers(@admin)
    assert_response :success
    events = JSON.parse(response.body).fetch("activity_events")
    assert events.any? { |e| e["event_type"] == "help_request_replied" && e["subject_user_id"] == @student.id }
  end

  test "token management API accepts scopes, defaults old callers to messages:write, and rejects invalid scopes" do
    # Default caller without scopes keeps messages:write
    post "/api/v1/agent_posting_tokens", params: { name: "Legacy client" }, headers: clerk_headers(@admin), as: :json
    assert_response :created
    body = JSON.parse(response.body)
    assert_equal "messages:write", body.dig("agent_posting_token", "scope")
    assert_equal [ "messages:write" ], body.dig("agent_posting_token", "scopes")

    # Multi-scope creation
    post "/api/v1/agent_posting_tokens",
      params: { name: "Full CLI", scopes: [ "grading:write", "read", "messages:write" ] },
      headers: clerk_headers(@admin),
      as: :json
    assert_response :created
    body = JSON.parse(response.body)
    assert_equal [ "read", "messages:write", "grading:write" ], body.dig("agent_posting_token", "scopes")
    assert_equal "read messages:write grading:write", body.dig("agent_posting_token", "scope")

    # Invalid / empty scopes rejected
    post "/api/v1/agent_posting_tokens", params: { name: "Empty", scopes: [] }, headers: clerk_headers(@admin), as: :json
    assert_response :unprocessable_entity
    post "/api/v1/agent_posting_tokens", params: { name: "Unknown", scopes: [ "admin" ] }, headers: clerk_headers(@admin), as: :json
    assert_response :unprocessable_entity
  end

  test "per-token rate limit returns 429 on allowlisted read endpoints" do
    _, token = AgentPostingToken.issue!(user: @admin, name: "Rate test", scopes: [ "read" ])
    limit = ApiRateLimits::AGENT_TOKEN.dig(:read, :to)
    limit.times do
      get "/api/v1/channels", headers: auth_headers(token)
      assert_response :success
    end

    get "/api/v1/channels", headers: auth_headers(token)
    assert_response :too_many_requests
  end

  test "write-only agent keys do not leak read data on help replies, grading, or messages, while read+write keys and Clerk users keep full responses" do
    _, msg_only_token = AgentPostingToken.issue!(user: @admin, name: "Msg write only", scopes: [ "messages:write" ])
    _, grade_only_token = AgentPostingToken.issue!(user: @admin, name: "Grade write only", scopes: [ "grading:write" ])
    _, full_token = AgentPostingToken.issue!(user: @admin, name: "Full CLI", scopes: AgentPostingToken::SCOPES)

    # 1. POST /api/v1/agent/messages echoes only the posted message fields
    post "/api/v1/agent/messages",
      params: { channel_id: @channel.id, body: "Write-only post" },
      headers: auth_headers(msg_only_token).merge("Idempotency-Key" => "write-only-msg-01"),
      as: :json
    assert_response :created
    msg_body = JSON.parse(response.body)
    assert_equal [ "message" ], msg_body.keys
    assert_equal %w[body channel_id created_at direct_conversation_id id sent_via_label thread_root_id], msg_body["message"].keys.sort
    assert_equal "Write-only post", msg_body["message"]["body"]

    # 2. POST /api/v1/help_requests/:id/replies without read returns only IDs, status, updated_at, replayed
    post "/api/v1/help_requests/#{@help_request.id}/replies",
      params: { reply: { body: "Check your loop.", resolve: false, client_request_id: "wo-reply-0001" } },
      headers: auth_headers(msg_only_token),
      as: :json
    assert_response :created
    wo_reply_body = JSON.parse(response.body)
    assert_equal %w[help_request replayed reply], wo_reply_body.keys.sort
    assert_equal %w[id status updated_at], wo_reply_body["help_request"].keys.sort
    assert_equal %w[id], wo_reply_body["reply"].keys.sort
    assert_equal false, wo_reply_body["replayed"]
    assert_equal "acknowledged", wo_reply_body["help_request"]["status"]

    # Replay with write-only token also stays minimal
    post "/api/v1/help_requests/#{@help_request.id}/replies",
      params: { reply: { body: "Check your loop.", resolve: false, client_request_id: "wo-reply-0001" } },
      headers: auth_headers(msg_only_token),
      as: :json
    assert_response :created
    replay_body = JSON.parse(response.body)
    assert_equal %w[id status updated_at], replay_body["help_request"].keys.sort
    assert_equal %w[id], replay_body["reply"].keys.sort
    assert_equal true, replay_body["replayed"]

    # Agent token with read + messages:write keeps full help_request & reply response
    post "/api/v1/help_requests/#{@help_request.id}/replies",
      params: { reply: { body: "With read scope.", resolve: false, client_request_id: "rw-reply-0001" } },
      headers: auth_headers(full_token),
      as: :json
    assert_response :created
    rw_reply_body = JSON.parse(response.body)
    assert_equal @student.email, rw_reply_body.dig("help_request", "student", "email")
    assert_equal "With read scope.", rw_reply_body.dig("reply", "body")

    # Normal Clerk admin keeps full help_request & reply response
    post "/api/v1/help_requests/#{@help_request.id}/replies",
      params: { reply: { body: "Clerk reply.", resolve: true, client_request_id: "clerk-reply-0001" } },
      headers: clerk_headers(@admin),
      as: :json
    assert_response :created
    clerk_reply_body = JSON.parse(response.body)
    assert_equal @student.email, clerk_reply_body.dig("help_request", "student", "email")
    assert_equal "resolved", clerk_reply_body.dig("help_request", "status")
    assert_equal "Clerk reply.", clerk_reply_body.dig("reply", "body")

    # 3. PATCH /api/v1/submissions/:id/grade without read returns only id, grade, updated_at
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "A",
        feedback: "Great work",
        base_submission_updated_at: @submission.updated_at.iso8601(6),
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", feedback: "Clear" } ]
      },
      headers: auth_headers(grade_only_token),
      as: :json
    assert_response :success
    wo_grade_body = JSON.parse(response.body)
    assert_equal [ "submission" ], wo_grade_body.keys
    assert_equal %w[grade id updated_at], wo_grade_body["submission"].keys.sort
    assert_equal "A", wo_grade_body["submission"]["grade"]
    assert_equal @submission.id, wo_grade_body["submission"]["id"]

    # Agent token with read + grading:write keeps full submission response
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "B",
        feedback: "Updated with read",
        base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", feedback: "Clear" } ]
      },
      headers: auth_headers(full_token),
      as: :json
    assert_response :success
    rw_grade_body = JSON.parse(response.body)
    assert_equal @student.full_name, rw_grade_body.dig("submission", "user_name")
    assert_equal "puts 'hello'", rw_grade_body.dig("submission", "text")

    # Normal Clerk admin keeps full submission response
    patch "/api/v1/submissions/#{@submission.id}/grade",
      params: {
        grade: "A",
        feedback: "Clerk grade",
        base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
        criterion_results: [ { rubric_criterion_id: @criterion.id, rating: "meets", feedback: "Clear" } ]
      },
      headers: clerk_headers(@admin),
      as: :json
    assert_response :success
    clerk_grade_body = JSON.parse(response.body)
    assert_equal @student.full_name, clerk_grade_body.dig("submission", "user_name")
    assert_equal "puts 'hello'", clerk_grade_body.dig("submission", "text")
  end

  test "agent keys see the facts an approval depends on and other sessions do not" do
    _, token = AgentPostingToken.issue!(user: @admin, name: "Reader", scopes: [ "read" ])

    [ true, false ].each do |class_chat|
      @cohort.update!(settings: { features: { class_channels: class_chat } })
      get "/api/v1/channels/#{@channel.id}", headers: auth_headers(token)
      assert_response :success
      assert_equal "cohort", response.parsed_body.dig("channel", "visibility")
      assert_equal class_chat, response.parsed_body.dig("channel", "learners_can_access")
    end
    get "/api/v1/channels/#{@channel.id}", headers: clerk_headers(@admin)
    assert_response :success
    assert_not response.parsed_body.fetch("channel").key?("learners_can_access")

    get "/api/v1/direct_conversations", params: { student_id: @student.id }, headers: auth_headers(token)
    assert_equal [ @conversation.id ], response.parsed_body.fetch("direct_conversations").pluck("id")
    get "/api/v1/direct_conversations", params: { student_id: @admin.id }, headers: auth_headers(token)
    assert_equal [], response.parsed_body.fetch("direct_conversations")

    with_redo_route(:legacy) do
      @submission.user.update!(github_username: "cli-learner")
      @cohort.update!(repository_name: "exercises")
      get "/api/v1/submissions/#{@submission.id}", headers: auth_headers(token)
      assert_equal "cli-learner/exercises", response.parsed_body.dig("submission", "redo_github_destination")
      get "/api/v1/submissions/#{@submission.id}", headers: clerk_headers(@admin)
      assert_not response.parsed_body.fetch("submission").key?("redo_github_destination")
    end
    get "/api/v1/submissions/#{@submission.id}", headers: auth_headers(token)
    assert_not response.parsed_body.fetch("submission").key?("redo_github_destination")
  end

  private

  def with_redo_route(route)
    original = GithubIssueService.method(:redo_issue_route)
    GithubIssueService.define_singleton_method(:redo_issue_route) { |*, **| route }
    yield
  ensure
    GithubIssueService.define_singleton_method(:redo_issue_route, original)
  end

  def create_user(name, role)
    user = User.create!(
      clerk_id: "cli_#{name}",
      email: "cli-#{name}@example.com",
      first_name: name.capitalize,
      last_name: "Test",
      role: role,
      community_terms_version: CommunityPolicy::VERSION,
      community_terms_accepted_at: Time.current
    )
    SchoolMembership.find_or_create_by!(school: @csg, user: user) { |membership| membership.assign_attributes(role: role, state: :active) }
    user
  end

  def auth_headers(token)
    { "Authorization" => "Bearer #{token}" }
  end

  def clerk_headers(user)
    { "Authorization" => "Bearer test_token_#{user.id}" }
  end

  def assert_forbidden_scope(expected_scope)
    assert_response :forbidden
    payload = JSON.parse(response.body)
    assert_equal "forbidden_scope", payload.fetch("code")
    assert_equal expected_scope, payload.fetch("scope")
  end
end
