require "test_helper"

# Flag-off parity proof comparing HEAD against committed goldens captured on the
# legacy implementation on origin/main.
# Regenerate goldens from the base commit with scripts/qa/regenerate-comms-goldens.sh.
class SchoolCommunicationsLegacyParityTest < ActionDispatch::IntegrationTest
  GOLDENS = Rails.root.join("test/fixtures/school_communications_legacy.json")
  # x-maintenance-mode reports the platform maintenance switch on every response; maintenance_mode_test covers it.
  VOLATILE_HEADERS = %w[x-request-id x-runtime date x-maintenance-mode].freeze
  TRACKED_WRITES = {
    Workspace => %i[id name workspace_type cohort_id],
    WorkspaceMembership => %i[id workspace_id user_id role],
    Channel => %i[id workspace_id name visibility],
    ChannelReadState => %i[id channel_id user_id last_read_message_id],
    DirectConversation => %i[id workspace_id],
    DirectConversationMember => %i[id direct_conversation_id user_id last_read_message_id],
    Message => %i[id channel_id direct_conversation_id author_id body pinned_by_id],
    MessagePreference => %i[id user_id target_type target_id muted],
    MessageReaction => %i[id message_id user_id emoji],
    Announcement => %i[id author_id title audience cohort_id status],
    Notification => %i[id user_id actor_id notifiable_type notifiable_id notification_type read_at]
  }.freeze

  # Bulk member inserts may assign surrogate IDs in database-dependent order.
  MEMBERSHIP_WRITES = %w[WorkspaceMembership DirectConversationMember].freeze

  SCHOOL_ID_TABLES = %w[
    workspaces workspace_memberships channels channel_read_states
    direct_conversations direct_conversation_members messages
    message_attachments message_preferences message_reactions
    announcements notifications agent_posting_tokens cable_token_nonces
  ].freeze

  setup do
    @frontend_origin = ENV["PUBLIC_FRONTEND_URL"]
    ENV["PUBLIC_FRONTEND_URL"] = "http://localhost:5173"
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @old_details = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["PUBLIC_FRONTEND_URL"] = @frontend_origin
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @old_details
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  %w[no_memberships csg_memberships].each do |scenario|
    test "flag off matches base goldens with #{scenario}" do
      check_scenario(scenario)
    end
  end

  private

  def check_scenario(scenario)
    restart_fixture_sequences
    travel_to Time.utc(2026, 11, 29, 10, 0, 0) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(email: "cp-admin@example.test", clerk_id: "cp-admin", first_name: "Ada", last_name: "Admin", role: :admin,
        last_seen_at: Time.current, community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
      teacher = User.create!(email: "cp-teacher@example.test", clerk_id: "cp-teacher", first_name: "Tim", last_name: "Teacher", role: :instructor,
        last_seen_at: Time.current, community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
      student = User.create!(email: "cp-student@example.test", clerk_id: "cp-student", first_name: "Sam", last_name: "Student", role: :student,
        last_seen_at: Time.current, community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
      foreign = User.create!(email: "cp-foreign@example.test", clerk_id: "cp-foreign", first_name: "Fay", last_name: "Foreign", role: :student,
        last_seen_at: Time.current, community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)

      [ admin, teacher, student, foreign ].each do |u|
        u.clerk_identities.create!(issuer: "https://test.clerk.invalid", clerk_user_id: u.clerk_id, last_seen_at: Time.current)
      end

      if scenario == "csg_memberships"
        other = School.create!(name: "Other Parity School", slug: "other-parity", time_zone: "UTC")
        [ admin, teacher, student ].each { |u| school.school_memberships.create!(user: u, role: u.role, state: :active) }
        other.school_memberships.create!(user: foreign, role: :student, state: :active)
      end

      curriculum = Curriculum.create!(name: "Parity Curriculum")
      mod = curriculum.modules.create!(name: "Week 1")
      mod.lessons.create!(title: "Lesson 1")
      cohort = Cohort.create!(name: "Parity Cohort", curriculum: curriculum, start_date: Date.current - 2, status: :active)
      cohort.cohort_instructor_assignments.create!(user: teacher)
      cohort.enrollments.create!(user: student, status: :active)
      workspace = cohort.reload.workspace
      channel = workspace.channels.first
      dm = DirectConversation.find_or_create_for!(workspace: workspace, users: [ admin, student ])
      # A row rewrite can change the physical order of the unordered DM member query.
      unless ENV["CAPTURE_COMMS_GOLDENS"]
        ApplicationRecord.connection.execute("UPDATE users SET last_seen_at = last_seen_at WHERE id = #{admin.id}")
      end
      msg = channel.messages.create!(author: admin, body: "Welcome parity_term")
      dm_msg = dm.messages.create!(author: admin, body: "DM parity_term")
      ann = Announcement.create!(author: admin, title: "Parity Update", body: "Body", audience: :cohort, cohort: cohort, status: :published)
      notif = Notification.create!(user: student, actor: admin, notifiable: ann, notification_type: :announcement,
        title: ann.title, body: ann.body, path: "/announcements/#{ann.id}")
      Notification.create!(user: student, actor: admin, notifiable: dm_msg, notification_type: :direct_message,
        title: "DM", body: dm_msg.body, path: "/messages/dm/#{dm.id}")
      _tok_rec, agent_plaintext = AgentPostingToken.issue!(user: admin, name: "Parity Bot")

      requests = [
        [ "community_policy_show", :get, "/api/v1/community_policy", student, nil, {} ],
        [ "announcements_index", :get, "/api/v1/announcements", student, nil, {} ],
        [ "announcements_index_stale_cohort", :get, "/api/v1/announcements?cohort_id=999999", student, nil, {} ],
        [ "announcements_show", :get, "/api/v1/announcements/#{ann.id}", admin, nil, {} ],
        [ "announcements_create", :post, "/api/v1/announcements", admin, { title: "New Ann", body: "Ann body", audience: "global", client_request_id: "parity-ann-0001" }, {} ],
        [ "announcements_create_stale_cohort_on_global", :post, "/api/v1/announcements", admin, { title: "Global Stale Cohort", body: "Ann body", audience: "global", cohort_id: 999999, client_request_id: "parity-ann-0002" }, {} ],
        [ "release_communications_show", :get, "/api/v1/cohorts/#{cohort.id}/release_communications", teacher, nil, {} ],
        [ "student_communications_show", :get, "/api/v1/progress/student/#{student.id}/communication?cohort_id=#{cohort.id}", teacher, nil, {} ],
        [ "workspaces_index", :get, "/api/v1/workspaces", student, nil, {} ],
        [ "workspaces_show", :get, "/api/v1/workspaces/#{workspace.id}", student, nil, {} ],
        [ "workspaces_create", :post, "/api/v1/workspaces", admin, { name: "Club", user_ids: [ student.id, foreign.id ] }, {} ],
        [ "channels_index", :get, "/api/v1/channels", student, nil, {} ],
        [ "channels_index_stale_workspace", :get, "/api/v1/channels?workspace_id=999999", student, nil, {} ],
        [ "channels_show", :get, "/api/v1/channels/#{channel.id}", student, nil, {} ],
        [ "channels_create", :post, "/api/v1/channels", teacher, { workspace_id: workspace.id, name: "Parity Channel" }, {} ],
        [ "direct_conversations_index", :get, "/api/v1/direct_conversations", student, nil, {} ],
        [ "direct_conversations_stale_cohort", :get, "/api/v1/direct_conversations?cohort_id=999999", student, nil, {} ],
        [ "direct_conversations_stale_student", :get, "/api/v1/direct_conversations?student_id=999999", student, nil, {} ],
        [ "direct_conversations_available_users", :get, "/api/v1/direct_conversations/available_users?workspace_id=#{workspace.id}", student, nil, {} ],
        [ "direct_conversations_available_users_stale_workspace", :get, "/api/v1/direct_conversations/available_users?workspace_id=999999", student, nil, {} ],
        [ "direct_conversations_show", :get, "/api/v1/direct_conversations/#{dm.id}", student, nil, {} ],
        [ "direct_conversations_create", :post, "/api/v1/direct_conversations", student, { workspace_id: workspace.id, recipient_id: teacher.id }, {} ],
        [ "messages_channel_create", :post, "/api/v1/channels/#{channel.id}/messages", student, { body: "Channel parity post" }, {} ],
        [ "messages_dm_create", :post, "/api/v1/direct_conversations/#{dm.id}/messages", student, { body: "DM parity post" }, {} ],
        [ "messages_destination", :get, "/api/v1/messages/#{msg.id}/destination", student, nil, {} ],
        [ "messages_thread", :get, "/api/v1/messages/#{msg.id}/thread", student, nil, {} ],
        [ "messages_search", :get, "/api/v1/messages/search?q=parity_term", student, nil, {} ],
        [ "messages_search_stale_workspace", :get, "/api/v1/messages/search?q=parity_term&workspace_id=999999", student, nil, {} ],
        [ "messages_search_stale_channel", :get, "/api/v1/messages/search?q=parity_term&channel_id=999999", student, nil, {} ],
        [ "messages_update", :patch, "/api/v1/messages/#{msg.id}", admin, { body: "Welcome parity_term edited" }, {} ],
        [ "messages_pin", :patch, "/api/v1/messages/#{msg.id}/pin", admin, nil, {} ],
        [ "messages_react", :post, "/api/v1/messages/#{msg.id}/reactions", student, { emoji: "🔥" }, {} ],
        [ "channels_mark_read", :patch, "/api/v1/channels/#{channel.id}/read", student, { message_id: msg.id }, {} ],
        [ "dm_mark_read", :patch, "/api/v1/direct_conversations/#{dm.id}/read", student, { message_id: dm_msg.id }, {} ],
        [ "message_preferences_update", :patch, "/api/v1/message_preferences", student, { target_type: "Channel", target_id: channel.id, muted: true }, {} ],
        [ "notifications_index", :get, "/api/v1/notifications", student, nil, {} ],
        [ "notifications_mark_read", :patch, "/api/v1/notifications/#{notif.id}/read", student, nil, {} ],
        [ "presence_create", :post, "/api/v1/presence", student, nil, {} ],
        [ "community_policy_accept", :post, "/api/v1/community_policy/accept", student, { accepted: true, version: CommunityPolicy::VERSION }, {} ],
        [ "push_subscriptions_config", :get, "/api/v1/push_subscriptions/config", student, nil, {} ],
        [ "mobile_push_tokens_config", :get, "/api/v1/mobile_push_tokens/config", student, nil, {} ],
        [ "nudge_preferences_show", :get, "/api/v1/nudge_preferences", student, nil, {} ],
        [ "agent_posting_tokens_index", :get, "/api/v1/agent_posting_tokens", admin, nil, {} ],
        [ "agent_messages_create", :post, "/api/v1/agent/messages", nil, { channel_id: channel.id, body: "Agent parity post" },
          { "Authorization" => "Bearer #{agent_plaintext}", "Idempotency-Key" => "parity-agent-0001" } ],
        [ "direct_conversations_create_success", :post, "/api/v1/direct_conversations", admin,
          { workspace_id: workspace.id, user_ids: [ teacher.id ] }, {} ]
      ]

      captured_broadcasts = []
      http_actual = requests.map do |name, method, path, actor, params, extra|
        actor.update_column(:last_seen_at, 1.hour.ago) if name == "presence_create"
        actor.update_columns(community_terms_version: nil, community_terms_accepted_at: nil) if name == "community_policy_accept"

        entry = if name == "presence_create"
          with_captured_broadcasts(captured_broadcasts) { capture_request(name, method, path, actor, params, extra) }
        else
          capture_request(name, method, path, actor, params, extra)
        end
        case name
        when "presence_create"
          assert_equal Time.current, actor.reload.last_seen_at
        when "community_policy_accept"
          assert_equal CommunityPolicy::VERSION, actor.reload.community_terms_version
          assert_equal Time.current, actor.community_terms_accepted_at
        when "direct_conversations_create_success"
          assert_response :created
          conversation = DirectConversation.find(response.parsed_body.dig("direct_conversation", "id"))
          assert_equal [ admin.id, teacher.id ].sort, conversation.direct_conversation_members.order(:user_id).pluck(:user_id)
        end
        entry
      end

      # Cable token contains a random nonce; compare status, non-etag headers, keys, and expires_in.
      post "/api/v1/cable_token", headers: { "Authorization" => "Bearer #{student.clerk_id}", "Accept" => "application/json", "X-School-Slug" => "stale-foreign-slug" }
      ct_parsed = JSON.parse(response.body)
      http_actual << {
        "name" => "cable_tokens_create",
        "status" => response.status,
        "headers" => normalized_headers(response).except("etag"),
        "body" => JSON.generate(keys: ct_parsed.keys.sort, expires_in: ct_parsed["expires_in"], token_present: ct_parsed["token"].is_a?(String) && !ct_parsed["token"].empty?),
        "writes" => {}
      }

      cable_actual = capture_cable(cohort: cohort, channel: channel, dm: dm, student: student, msg: msg, captured_broadcasts: captured_broadcasts)

      actual = { "http" => http_actual, "cable" => cable_actual }.as_json

      if ENV["CAPTURE_COMMS_GOLDENS"]
        assert actual["http"].any?
        File.write(File.join(ENV.fetch("CAPTURE_COMMS_GOLDENS"), "#{scenario}.json"), JSON.pretty_generate(actual) + "\n")
      else
        expected = JSON.parse(GOLDENS.read).fetch(scenario)
        assert_equal expected["http"].size, actual["http"].size
        expected["http"].zip(actual["http"]).each do |golden, observed|
          assert_equal comparable_entry(golden), comparable_entry(observed), "#{scenario} HTTP #{golden['name']}"
        end
        assert_equal expected["cable"], actual["cable"], "#{scenario} Cable streams & broadcasts"

        # Flag-off must not stamp any new school ownership columns or policy acceptance rows.
        SCHOOL_ID_TABLES.each do |table|
          next unless ApplicationRecord.connection.column_exists?(table, :school_id)

          count = ApplicationRecord.connection.select_value("SELECT COUNT(*) FROM #{table} WHERE school_id IS NOT NULL").to_i
          assert_equal 0, count, "#{scenario}: #{table} stamped school_id while flag is off"
        end
        if ApplicationRecord.connection.table_exists?(:community_policy_acceptances)
          assert_equal 0, CommunityPolicyAcceptance.count, "#{scenario}: community_policy_acceptances written while flag is off"
        end
      end
    end
  end

  def restart_fixture_sequences
    connection = ApplicationRecord.connection
    %w[
      users clerk_identities curricula modules lessons cohorts cohort_instructor_assignments
      enrollments workspaces workspace_memberships channels channel_read_states
      direct_conversations direct_conversation_members messages message_attachments
      message_preferences message_reactions announcements notifications
      agent_posting_tokens cable_token_nonces schools school_memberships
    ].each do |table|
      next unless connection.table_exists?(table)

      connection.execute("ALTER SEQUENCE #{connection.quote_table_name("#{table}_id_seq")} RESTART WITH 900001")
    end
  end

  def comparable_entry(entry)
    writes = entry.fetch("writes").dup
    MEMBERSHIP_WRITES.each do |model|
      next unless writes.key?(model)

      writes[model] = writes.fetch(model).map { |row| row.drop(1) }.sort
    end
    normalize_member_order(entry).merge("writes" => writes)
  end

  def normalize_member_order(entry)
    name = entry.fetch("name")
    return entry unless name.start_with?("direct_conversations") || name == "dm_mark_read"

    body = JSON.parse(entry.fetch("body"))
    conversations = [ body["direct_conversation"], *Array(body["direct_conversations"]) ].compact
    return entry if conversations.empty?

    conversations.each { |conversation| conversation["users"]&.sort_by! { |user| user.fetch("id") } }
    normalized_body = JSON.generate(body)
    headers = entry.fetch("headers")
    if headers.key?("etag")
      assert_equal body_etag(entry.fetch("body")), headers.fetch("etag"), "#{name} ETag"
      headers = headers.merge("etag" => body_etag(normalized_body))
    end
    entry.merge("body" => normalized_body, "headers" => headers)
  end

  def body_etag(body)
    'W/"' + Digest::SHA256.hexdigest(body).first(32) + '"'
  end

  def normalized_headers(resp)
    resp.headers.to_h.transform_keys(&:downcase).except(*VOLATILE_HEADERS).sort.to_h
  end

  def capture_request(name, method, path, actor, params, extra_headers)
    before = write_snapshot
    headers = { "Accept" => "application/json", "X-School-Slug" => "stale-foreign-slug" }
    headers["Authorization"] = "Bearer #{actor.clerk_id}" if actor
    headers.merge!(extra_headers)
    if params
      public_send(method, path, headers: headers, params: params, as: :json)
    else
      public_send(method, path, headers: headers)
    end
    changed = write_snapshot.reject { |model_name, rows| rows == before.fetch(model_name) }
    {
      "name" => name,
      "status" => response.status,
      "headers" => normalized_headers(response),
      "body" => response.body,
      "writes" => changed
    }.as_json
  end

  def write_snapshot
    TRACKED_WRITES.to_h { |model, columns| [ model.name, model.where(id: 900001..).order(:id).pluck(*columns) ] }
  end

  def with_captured_broadcasts(captured_broadcasts)
    orig_broadcast = ActionCable.server.method(:broadcast)
    ActionCable.server.define_singleton_method(:broadcast) do |stream, message, **kwargs|
      captured_broadcasts << { "stream" => stream, "message" => message.as_json }
      orig_broadcast.call(stream, message, **kwargs)
    end

    yield
  ensure
    ActionCable.server.define_singleton_method(:broadcast, orig_broadcast)
  end

  def capture_cable(cohort:, channel:, dm:, student:, msg:, captured_broadcasts:)
    with_captured_broadcasts(captured_broadcasts) do
      MessageBroadcastService.created(msg)
      MessageTypingBroadcastService.call(user: student, target_type: "channel", target_id: channel.id, active: true)
    end

    {
      "admin_stream" => PresenceChannel::ADMIN_STREAM,
      "cohort_stream" => PresenceChannel.cohort_stream(cohort.id),
      "channel_stream" => ChannelMessagesChannel.broadcasting_for(channel),
      "dm_stream" => DirectMessagesChannel.broadcasting_for(dm),
      "user_stream" => UserMessagesChannel.broadcasting_for(student),
      "presence_streams" => PresenceBroadcastService.streams_for(student),
      "broadcasts" => captured_broadcasts.sort_by { |b| [ b["stream"], b["message"].to_json ] }
    }
  end
end
