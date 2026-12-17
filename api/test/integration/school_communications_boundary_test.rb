require "test_helper"

class SchoolCommunicationsBoundaryTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @previous_voice_enabled = ENV["VOICE_TRANSCRIPTION_ENABLED"]
    @previous_dictation_slugs = ENV.delete("VOICE_DICTATION_SCHOOL_SLUGS")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
    Api::V1::Agent::MessagesController::RATE_LIMIT_STORE.clear

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "hafa-other", name: "Hafa Academy", short_name: "Hafa", time_zone: "America/Los_Angeles")
    SchoolCommunityPolicy.create!(
      school: @other,
      version: "2026-12-01",
      privacy_url: "https://hafa-other.example.test/privacy",
      terms_url: "https://hafa-other.example.test/terms",
      deletion_url: "https://hafa-other.example.test/account-deletion"
    )
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,hafa-other"

    @csg_admin = make_user("csg-admin", :admin)
    @csg_teacher = make_user("csg-teacher", :instructor)
    @csg_student = make_user("csg-student", :student)
    @other_admin = make_user("other-admin", :admin)
    @other_student = make_user("other-student", :student)
    @dual_user = make_user("dual-user", :admin)
    @no_school_user = make_user("no-school", :student)

    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_teacher, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @csg_student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @dual_user, role: :student, state: :active)

    @other.school_memberships.create!(user: @other_admin, role: :admin, state: :active)
    @other.school_memberships.create!(user: @other_student, role: :student, state: :active)
    @other.school_memberships.create!(user: @dual_user, role: :admin, state: :active)

    @csg_curriculum = Curriculum.create!(name: "CSG Cur", school_id: @csg.id)
    @other_curriculum = Curriculum.create!(name: "Other Cur", school_id: @other.id)
    @csg_cohort = Cohort.create!(name: "CSG Cohort", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current - 5, status: :active)
    @other_cohort = Cohort.create!(name: "Other Cohort", curriculum: @other_curriculum, school_id: @other.id, start_date: Date.current - 5, status: :active)

    @csg_cohort.cohort_instructor_assignments.create!(user: @csg_teacher, school_id: @csg.id)
    @csg_enrollment = @csg_cohort.enrollments.create!(user: @csg_student, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :active)
    @csg_cohort.enrollments.create!(user: @dual_user, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :active)
    @other_enrollment = @other_cohort.enrollments.create!(user: @other_student, school_id: @other.id, curriculum_id: @other_curriculum.id, status: :active)

    @csg_ws = Workspace.create!(name: "CSG Cohort WS", slug: "csg-cohort-ws-#{@csg_cohort.id}", workspace_type: :cohort, cohort: @csg_cohort, school_id: @csg.id)
    @other_ws = Workspace.create!(name: "Other Cohort WS", slug: "other-cohort-ws-#{@other_cohort.id}", workspace_type: :cohort, cohort: @other_cohort, school_id: @other.id)
    @csg_community = Workspace.create!(name: "CSG Community", slug: "csg-community-ws", workspace_type: :community, school_id: @csg.id)
    @other_community = Workspace.create!(name: "Other Community", slug: "other-community-ws", workspace_type: :community, school_id: @other.id)
    @csg_community.workspace_memberships.create!(user: @csg_admin, role: :manager, school_id: @csg.id)
    @csg_community.workspace_memberships.create!(user: @csg_student, role: :member, school_id: @csg.id)
    @other_community.workspace_memberships.create!(user: @other_admin, role: :manager, school_id: @other.id)
    @other_community.workspace_memberships.create!(user: @other_student, role: :member, school_id: @other.id)

    @csg_channel = @csg_ws.channels.create!(name: "Class Chat", cohort: @csg_cohort, school_id: @csg.id)
    @other_channel = @other_ws.channels.create!(name: "Class Chat", cohort: @other_cohort, school_id: @other.id)

    @csg_dm = DirectConversation.create!(workspace: @csg_ws, cohort: @csg_cohort, member_key: DirectConversation.member_key_for([ @csg_admin.id, @csg_student.id ]), school_id: @csg.id)
    @csg_dm.direct_conversation_members.create!(user: @csg_admin, school_id: @csg.id)
    @csg_dm.direct_conversation_members.create!(user: @csg_student, school_id: @csg.id)

    @other_dm = DirectConversation.create!(workspace: @other_ws, cohort: @other_cohort, member_key: DirectConversation.member_key_for([ @other_admin.id, @other_student.id ]), school_id: @other.id)
    @other_dm.direct_conversation_members.create!(user: @other_admin, school_id: @other.id)
    @other_dm.direct_conversation_members.create!(user: @other_student, school_id: @other.id)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,hafa-other"
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    ENV["VOICE_TRANSCRIPTION_ENABLED"] = @previous_voice_enabled
    ENV["VOICE_DICTATION_SCHOOL_SLUGS"] = @previous_dictation_slugs
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "per-school community policy, mobile session gate flow, CSG carry-forward, and unconfigured non-CSG refusal" do
    # 1. CSG legacy acceptance carries forward without forcing re-acceptance.
    legacy_accepted_at = 3.days.ago.change(usec: 0)
    @csg_student.update!(community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: legacy_accepted_at)
    post "/api/v1/sessions", headers: auth(@csg_student, "csg")
    assert_response :ok
    csg_legacy_policy = json.dig("user", "community_policy")
    assert_equal true, csg_legacy_policy["accepted"]
    assert_equal legacy_accepted_at.iso8601(3), csg_legacy_policy["accepted_at"]
    assert_equal CommunityPolicy::VERSION, csg_legacy_policy["version"]
    post "/api/v1/channels/#{@csg_channel.id}/messages", params: { body: "Legacy CSG learner posts directly" }, headers: auth(@csg_student, "csg"), as: :json
    assert_response :created

    # 2. Agree -> session refresh -> app entry flow for a new CSG learner and a non-CSG learner.
    post "/api/v1/sessions", headers: auth(@dual_user, "csg")
    assert_response :ok
    csg_before = json.dig("user", "community_policy")
    assert_equal %w[accepted accepted_at deletion_url privacy_url terms_url version], csg_before.keys.sort
    assert_equal false, csg_before["accepted"]
    assert_nil csg_before["accepted_at"]
    assert_equal CommunityPolicy::PRIVACY_URL, csg_before["privacy_url"]

    post "/api/v1/community_policy/accept", params: { accepted: true, version: csg_before["version"] }, headers: auth(@dual_user, "csg"), as: :json
    assert_response :ok
    assert_equal true, json.dig("community_policy", "accepted")

    post "/api/v1/sessions", headers: auth(@dual_user, "csg")
    assert_response :ok
    assert_equal true, json.dig("user", "community_policy", "accepted")
    assert json.dig("user", "community_policy", "accepted_at").present?

    # Non-CSG session serializes Hafa Academy's own policy & URLs and starts unaccepted.
    post "/api/v1/sessions", headers: auth(@dual_user, "hafa-other")
    assert_response :ok
    other_before = json.dig("user", "community_policy")
    assert_equal %w[accepted accepted_at deletion_url privacy_url terms_url version], other_before.keys.sort
    assert_equal "2026-12-01", other_before["version"]
    assert_equal false, other_before["accepted"]
    assert_nil other_before["accepted_at"]
    assert_equal "https://hafa-other.example.test/privacy", other_before["privacy_url"]
    assert_equal "https://hafa-other.example.test/terms", other_before["terms_url"]
    assert_equal "https://hafa-other.example.test/account-deletion", other_before["deletion_url"]

    # Posting in Hafa Academy is blocked until Hafa Academy's version is accepted.
    post "/api/v1/channels/#{@other_channel.id}/messages", params: { body: "Before accept" }, headers: auth(@dual_user, "hafa-other"), as: :json
    assert_response :forbidden
    assert_equal "community_terms_required", json["code"]

    # Wrong version rejected for Hafa Academy.
    post "/api/v1/community_policy/accept", params: { accepted: true, version: CommunityPolicy::VERSION }, headers: auth(@dual_user, "hafa-other"), as: :json
    assert_response :unprocessable_entity

    # Agree -> refresh session -> accepted: true unlocks mobile gate and posting.
    post "/api/v1/community_policy/accept", params: { accepted: true, version: "2026-12-01" }, headers: auth(@dual_user, "hafa-other"), as: :json
    assert_response :ok
    assert_equal true, json.dig("community_policy", "accepted")

    post "/api/v1/sessions", headers: auth(@dual_user, "hafa-other")
    assert_response :ok
    other_after = json.dig("user", "community_policy")
    assert_equal true, other_after["accepted"]
    assert other_after["accepted_at"].present?
    assert_equal "2026-12-01", other_after["version"]

    post "/api/v1/channels/#{@other_channel.id}/messages", params: { body: "After accept" }, headers: auth(@dual_user, "hafa-other"), as: :json
    assert_response :created

    # 3. Unconfigured non-CSG school fails closed with community_policy_not_configured and never falls back to CSG URLs.
    unconfigured = School.create!(slug: "unconfigured-school", name: "Unconfigured School", time_zone: "UTC")
    unconfigured_user = make_user("unconfigured-learner", :student)
    unconfigured.school_memberships.create!(user: unconfigured_user, role: :student, state: :active)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,hafa-other,unconfigured-school"

    post "/api/v1/sessions", headers: auth(unconfigured_user, "unconfigured-school")
    assert_response :forbidden
    assert_equal "community_policy_not_configured", json["code"]
    refute_includes response.body, "codeschoolofguam.com"

    get "/api/v1/community_policy", headers: auth(unconfigured_user, "unconfigured-school")
    assert_response :forbidden
    assert_equal "community_policy_not_configured", json["code"]
    refute_includes response.body, "codeschoolofguam.com"

    post "/api/v1/community_policy/accept", params: { accepted: true, version: CommunityPolicy::VERSION }, headers: auth(unconfigured_user, "unconfigured-school"), as: :json
    assert_response :forbidden
    assert_equal "community_policy_not_configured", json["code"]

    # Partial policy (missing URLs) is also rejected without falling back to CSG URLs.
    SchoolCommunityPolicy.create!(school: unconfigured, version: "2026-12-01", privacy_url: "https://unconfigured.example.test/privacy")
    post "/api/v1/sessions", headers: auth(unconfigured_user, "unconfigured-school")
    assert_response :forbidden
    assert_equal "community_policy_not_configured", json["code"]
    refute_includes response.body, "codeschoolofguam.com"
  end

  test "announcements isolate school-wide, staff, and cohort audiences, unread counts, and foreign mutations" do
    # Dual user is admin in Other but student in CSG -> cannot create in CSG
    post "/api/v1/announcements", params: { title: "Denied", body: "Nope", audience: "global" }, headers: auth(@dual_user, "csg"), as: :json
    assert_response :forbidden

    # Foreign cohort_id rejected with 404
    post "/api/v1/announcements", params: { title: "Cross cohort", body: "Nope", audience: "cohort", cohort_id: @other_cohort.id }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found

    # Create school-wide, staff, and cohort announcements in CSG and school-wide in Other
    post "/api/v1/announcements", params: { title: "CSG Global", body: "Hello CSG", audience: "global", client_request_id: "ann-key-0001" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :created
    csg_global_id = json.dig("announcement", "id")
    assert_equal "Pacific/Guam", json.dig("announcement", "schedule_time_zone")

    post "/api/v1/announcements", params: { title: "CSG Staff", body: "Staff only", audience: "staff" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :created
    csg_staff_id = json.dig("announcement", "id")

    post "/api/v1/announcements", params: { title: "CSG Cohort", body: "Cohort note", audience: "cohort", cohort_id: @csg_cohort.id }, headers: auth(@csg_teacher, "csg"), as: :json
    assert_response :created
    csg_cohort_id = json.dig("announcement", "id")

    post "/api/v1/announcements", params: { title: "Other Global", body: "Hello Other", audience: "global", client_request_id: "ann-key-0001" }, headers: auth(@other_admin, "hafa-other"), as: :json
    assert_response :created
    other_global_id = json.dig("announcement", "id")
    assert_equal "America/Los_Angeles", json.dig("announcement", "schedule_time_zone")

    # CSG global recipients never include Other school users
    csg_global_recipients = Notification.where(notifiable_type: "Announcement", notifiable_id: csg_global_id).pluck(:user_id)
    assert_includes csg_global_recipients, @csg_student.id
    assert_includes csg_global_recipients, @dual_user.id
    refute_includes csg_global_recipients, @other_student.id
    refute_includes csg_global_recipients, @other_admin.id

    # CSG staff recipients exclude dual_user (student in CSG) and Other staff
    csg_staff_recipients = Notification.where(notifiable_type: "Announcement", notifiable_id: csg_staff_id).pluck(:user_id)
    assert_equal [ @csg_admin.id, @csg_teacher.id ].sort, csg_staff_recipients.sort

    # Dual user sees CSG global + cohort (unread_count = 2) in CSG, and ONLY Other global (unread_count = 1) in Other
    get "/api/v1/announcements", headers: auth(@dual_user, "csg")
    assert_response :ok
    assert_equal [ csg_cohort_id, csg_global_id ].sort, json.fetch("announcements").pluck("id").sort
    assert_equal 2, json.fetch("unread_count")

    get "/api/v1/announcements", headers: auth(@dual_user, "hafa-other")
    assert_response :ok
    assert_equal [ other_global_id ], json.fetch("announcements").pluck("id")
    assert_equal 1, json.fetch("unread_count")

    # Foreign announcement show/update/delete -> 404
    get "/api/v1/announcements/#{other_global_id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    patch "/api/v1/announcements/#{other_global_id}", params: { title: "Tamper" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found
    delete "/api/v1/announcements/#{other_global_id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found

    # Same-school show marks read and returns read summary for staff
    get "/api/v1/announcements/#{csg_global_id}", headers: auth(@csg_admin, "csg")
    assert_response :ok
    assert_operator json.dig("announcement", "read_summary", "notified"), :>=, 3
  end

  test "cohort release communications and student communications enforce school boundaries" do
    get "/api/v1/cohorts/#{@csg_cohort.id}/release_communications", headers: auth(@csg_admin, "csg")
    assert_response :ok
    assert_equal "Pacific/Guam", json.dig("release_communications", "configuration", "school_time_zone")

    get "/api/v1/cohorts/#{@other_cohort.id}/release_communications", headers: auth(@csg_admin, "csg")
    assert_response :not_found

    get "/api/v1/cohorts/#{@other_cohort.id}/release_communications", headers: auth(@other_admin, "hafa-other")
    assert_response :ok
    assert_equal @other.time_zone, json.dig("release_communications", "configuration", "school_time_zone")
    assert_equal "platform", json.dig("release_communications", "scheduler_health", "scope")

    get "/api/v1/progress/student/#{@csg_student.id}/communication", params: { cohort_id: @csg_cohort.id }, headers: auth(@csg_teacher, "csg")
    assert_response :ok

    get "/api/v1/progress/student/#{@other_student.id}/communication", params: { cohort_id: @other_cohort.id }, headers: auth(@csg_admin, "csg")
    assert_response :not_found
  end

  test "workspaces, memberships, channels, DMs, attachments, preferences, search, read receipts and unseen counts stay isolated" do
    accept_policy!(@csg_admin, @csg)
    accept_policy!(@csg_student, @csg)
    accept_policy!(@other_admin, @other)
    accept_policy!(@other_student, @other)

    # Workspaces: community workspace never leaks across schools
    get "/api/v1/workspaces", headers: auth(@csg_admin, "csg")
    assert_response :ok
    ws_ids = json.fetch("workspaces").pluck("id")
    assert_includes ws_ids, @csg_community.id
    refute_includes ws_ids, @other_community.id

    get "/api/v1/workspaces/#{@other_community.id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    patch "/api/v1/workspaces/#{@other_community.id}", params: { name: "Hijack" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found

    # Creating a community workspace with a foreign user rolls back atomically (404)
    assert_no_difference("Workspace.count") do
      post "/api/v1/workspaces", params: { name: "Mixed", user_ids: [ @csg_student.id, @other_student.id ] }, headers: auth(@csg_admin, "csg"), as: :json
    end
    assert_response :not_found

    # Adding a foreign user to an existing community workspace returns 404
    post "/api/v1/workspaces/#{@csg_community.id}/memberships", params: { user_ids: [ @other_student.id ] }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found
    post "/api/v1/workspaces/#{@other_community.id}/memberships", params: { user_ids: [ @csg_student.id ] }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found

    # Channels: create, read, update, archive, mark_read isolated
    post "/api/v1/channels", params: { workspace_id: @other_ws.id, name: "Cross" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found
    post "/api/v1/channels", params: { workspace_id: @csg_ws.id, name: "Lab Help" }, headers: auth(@csg_teacher, "csg"), as: :json
    assert_response :created
    new_channel_id = json.dig("channel", "id")
    assert_equal @csg.id, Channel.find(new_channel_id).school_id

    get "/api/v1/channels/#{@other_channel.id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    patch "/api/v1/channels/#{@other_channel.id}", params: { description: "Hack" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found
    delete "/api/v1/channels/#{@other_channel.id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    patch "/api/v1/channels/#{@other_channel.id}/read", headers: auth(@csg_admin, "csg")
    assert_response :not_found

    # DM discovery and creation isolated
    get "/api/v1/direct_conversations/available_users", params: { workspace_id: @csg_ws.id }, headers: auth(@csg_student, "csg")
    assert_response :ok
    available_ids = json.fetch("users").pluck("id")
    assert_includes available_ids, @csg_admin.id
    assert_includes available_ids, @csg_teacher.id
    refute_includes available_ids, @other_admin.id
    refute_includes available_ids, @other_student.id

    get "/api/v1/direct_conversations/available_users", params: { workspace_id: @other_ws.id }, headers: auth(@csg_admin, "csg")
    assert_response :not_found

    post "/api/v1/direct_conversations", params: { workspace_id: @csg_ws.id, user_ids: [ @other_admin.id ] }, headers: auth(@csg_student, "csg"), as: :json
    assert_response :not_found
    get "/api/v1/direct_conversations/#{@other_dm.id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found

    # Messages, mentions, read receipts, unseen counts, search, preferences, attachments
    post "/api/v1/channels/#{@csg_channel.id}/messages",
      params: { body: "CSG unique_token_alpha", mention_user_ids: [ @csg_student.id, @other_student.id ] },
      headers: auth(@csg_admin, "csg"), as: :json
    assert_response :created
    csg_msg_id = json.dig("message", "id")
    assert_equal [ @csg_student.id ], json.dig("message", "mention_user_ids"), "foreign mention must be stripped"

    post "/api/v1/channels/#{@other_channel.id}/messages",
      params: { body: "Other unique_token_alpha" },
      headers: auth(@other_admin, "hafa-other"), as: :json
    assert_response :created
    other_msg_id = json.dig("message", "id")

    # Foreign message destination/thread/update/delete/pin/react -> 404
    get "/api/v1/messages/#{other_msg_id}/destination", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    get "/api/v1/messages/#{other_msg_id}/thread", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    patch "/api/v1/messages/#{other_msg_id}", params: { body: "Edit" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found
    delete "/api/v1/messages/#{other_msg_id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    assert_nil Message.find(other_msg_id).deleted_at
    patch "/api/v1/messages/#{other_msg_id}/pin", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    post "/api/v1/messages/#{other_msg_id}/reactions", params: { emoji: "👍" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :not_found

    # Message search stays inside selected school
    get "/api/v1/messages/search", params: { q: "unique_token_alpha" }, headers: auth(@csg_student, "csg")
    assert_response :ok
    assert_equal [ csg_msg_id ], json.fetch("results").pluck("id")

    # Mark read + read receipts stay inside school
    patch "/api/v1/channels/#{@csg_channel.id}/read", params: { message_id: csg_msg_id }, headers: auth(@csg_student, "csg"), as: :json
    assert_response :ok
    assert_equal 0, json.dig("channel", "unread_count")
    assert_equal @csg.id, ChannelReadState.find_by!(user: @csg_student, channel: @csg_channel).school_id

    get "/api/v1/channels/#{@csg_channel.id}", headers: auth(@csg_admin, "csg")
    assert_response :ok
    msg_payload = json.fetch("messages").find { |m| m["id"] == csg_msg_id }
    assert_equal [ @csg_student.id ], msg_payload.dig("read_receipts", "users").pluck("id")

    # Message preferences write typed school columns and refuse foreign targets
    patch "/api/v1/message_preferences", params: { target_type: "Channel", target_id: @other_channel.id, muted: true }, headers: auth(@csg_student, "csg"), as: :json
    assert_response :not_found
    patch "/api/v1/message_preferences", params: { target_type: "Channel", target_id: @csg_channel.id, muted: true }, headers: auth(@csg_student, "csg"), as: :json
    assert_response :ok
    pref = MessagePreference.find_by!(user: @csg_student, target: @csg_channel)
    assert_equal @csg.id, pref.school_id
    assert_equal @csg_channel.id, pref.channel_id
    assert_nil pref.direct_conversation_id

    with_fake_s3 do
      upload_path = "/api/v1/message_attachments/presign"
      post upload_path, params: { channel_id: @csg_channel.id, content_type: "image/png", filename: "a.png" },
        headers: auth(@csg_student, "csg"), as: :json
      assert_response :ok
      key = json.fetch("s3_key")

      post upload_path, params: { channel_id: @csg_channel.id, content_type: "image/png", filename: "a.png" },
        headers: auth(@other_student, @other.slug), as: :json
      assert_response :not_found
      post upload_path, params: { channel_id: @other_channel.id, content_type: "image/png", filename: "a.png" },
        headers: auth(@csg_student, "csg"), as: :json
      assert_response :not_found

      post upload_path, params: { channel_id: @other_channel.id, content_type: "image/png", filename: "other.png" },
        headers: auth(@other_admin, @other.slug), as: :json
      assert_response :ok
      foreign_key = json.fetch("s3_key")
      post "/api/v1/channels/#{@csg_channel.id}/messages",
        params: { attachments: [ { s3_key: foreign_key, filename: "other.png", content_type: "image/png", byte_size: 120 } ] },
        headers: auth(@csg_student, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", json["code"]

      attachment = { s3_key: key, filename: "a.png", content_type: "image/png", byte_size: 120 }
      post "/api/v1/channels/#{@other_channel.id}/messages",
        params: { body: "Foreign attachment", attachments: [ attachment ] },
        headers: auth(@other_admin, @other.slug), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", json["code"]

      path = "/api/v1/channels/#{@csg_channel.id}/messages"
      post path, params: { body: "Guessed key", attachments: [ attachment.merge(s3_key: key.sub("/a.png", "/other.png")) ] },
        headers: auth(@csg_student, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", json["code"]

      post path, params: { body: "Uploaded", attachments: [ attachment ] },
        headers: auth(@csg_student, "csg"), as: :json
      assert_response :created
      attachment_message_id = json.dig("message", "id")
      assert_equal "completed", S3ObjectGrant.find_by!(s3_key: key).state

      get "/api/v1/channels/#{@csg_channel.id}", headers: auth(@csg_admin, "csg")
      assert_response :ok
      message = json.fetch("messages").find { |row| row["id"] == attachment_message_id }
      assert_equal "https://s3.example.test/#{key}", message.dig("attachments", 0, "url")
      get "/api/v1/channels/#{@csg_channel.id}", headers: auth(@other_student, @other.slug)
      assert_response :not_found
    end

    # With flag off, message attachment presign, upload, and signed reads work identically to legacy.
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @csg_student.update!(community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    with_fake_s3 do
      post "/api/v1/message_attachments/presign", params: { channel_id: @csg_channel.id, content_type: "image/png", filename: "legacy.png" }, headers: auth(@csg_student), as: :json
      assert_response :ok
      legacy_key = json.fetch("s3_key")

      post "/api/v1/channels/#{@csg_channel.id}/messages",
        params: { body: "Legacy upload", attachments: [ { s3_key: legacy_key, filename: "legacy.png", content_type: "image/png", byte_size: 120 } ] },
        headers: auth(@csg_student), as: :json
      assert_response :created
      assert_equal "https://s3.example.test/#{legacy_key}", json.dig("message", "attachments", 0, "url")
      assert_nil MessageAttachment.find_by!(s3_key: legacy_key).school_id
    end
  end

  test "notifications isolate lists, unread counts, single mark_read, and mark_all_read per school" do
    csg_ann = Announcement.create!(school_id: @csg.id, author: @csg_admin, title: "CSG Notice", body: "Body", audience: :global, status: :published)
    other_ann = Announcement.create!(school_id: @other.id, author: @other_admin, title: "Other Notice", body: "Body", audience: :global, status: :published)
    csg_notif = Notification.create!(school_id: @csg.id, user: @dual_user, actor: @csg_admin, notifiable: csg_ann, notification_type: :announcement, title: csg_ann.title, body: csg_ann.body, path: "/announcements/#{csg_ann.id}")
    other_notif = Notification.create!(school_id: @other.id, user: @dual_user, actor: @other_admin, notifiable: other_ann, notification_type: :announcement, title: other_ann.title, body: other_ann.body, path: "/announcements/#{other_ann.id}")

    get "/api/v1/notifications", headers: auth(@dual_user, "csg")
    assert_response :ok
    assert_equal [ csg_notif.id ], json.fetch("notifications").pluck("id")
    assert_equal 1, json.fetch("unread_count")

    # Cannot mark Other school's notification read from CSG context
    patch "/api/v1/notifications/#{other_notif.id}/read", headers: auth(@dual_user, "csg")
    assert_response :not_found

    # mark_all_read in CSG leaves Other school's notification unread
    patch "/api/v1/notifications/mark_all_read", headers: auth(@dual_user, "csg")
    assert_response :ok
    assert_equal 0, json.fetch("unread_count")
    assert csg_notif.reload.read?
    refute other_notif.reload.read?

    get "/api/v1/notifications", headers: auth(@dual_user, "hafa-other")
    assert_response :ok
    assert_equal [ other_notif.id ], json.fetch("notifications").pluck("id")
    assert_equal 1, json.fetch("unread_count")
  end

  test "scoped agent sends succeed and refuse foreign token, destination, route, conflicting replay, and revoked actor" do
    accept_policy!(@csg_admin, @csg)

    # Issue CSG-scoped token via API
    post "/api/v1/agent_posting_tokens", params: { name: "CSG Bot" }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :created
    csg_token_id = json.dig("agent_posting_token", "id")
    csg_plaintext = json.fetch("token")
    assert_equal @csg.id, AgentPostingToken.find(csg_token_id).school_id

    # Issue Other-school token via API
    post "/api/v1/agent_posting_tokens", params: { name: "Other Bot" }, headers: auth(@other_admin, "hafa-other"), as: :json
    assert_response :created
    other_token_id = json.dig("agent_posting_token", "id")
    other_plaintext = json.fetch("token")

    # Token index & revoke are scoped by school
    get "/api/v1/agent_posting_tokens", headers: auth(@csg_admin, "csg")
    assert_response :ok
    assert_equal [ csg_token_id ], json.fetch("agent_posting_tokens").pluck("id")
    patch "/api/v1/agent_posting_tokens/#{other_token_id}/revoke", headers: auth(@csg_admin, "csg")
    assert_response :not_found

    # 1. Scoped agent send succeeds
    post "/api/v1/agent/messages",
      params: { channel_id: @csg_channel.id, body: "Scoped hello" },
      headers: { "Authorization" => "Bearer #{csg_plaintext}", "Idempotency-Key" => "agent-scoped-0001" },
      as: :json
    assert_response :created
    created_id = json.dig("message", "id")
    assert_equal @csg.id, Message.find(created_id).school_id

    # 2. Same-key replay: conflicting payload refused (409), identical replay returns 200 without duplicate
    assert_no_difference("Message.count") do
      post "/api/v1/agent/messages",
        params: { channel_id: @csg_channel.id, body: "Scoped hello" },
        headers: { "Authorization" => "Bearer #{csg_plaintext}", "Idempotency-Key" => "agent-scoped-0001" },
        as: :json
    end
    assert_response :ok
    assert_equal created_id, json.dig("message", "id")

    post "/api/v1/agent/messages",
      params: { channel_id: @csg_channel.id, body: "Tampered replay body" },
      headers: { "Authorization" => "Bearer #{csg_plaintext}", "Idempotency-Key" => "agent-scoped-0001" },
      as: :json
    assert_response :conflict

    # 3. Foreign token selector refused (403) without recording last_used_at
    post "/api/v1/agent/messages",
      params: { channel_id: @csg_channel.id, body: "Wrong school header" },
      headers: { "Authorization" => "Bearer #{other_plaintext}", "X-School-Slug" => "csg", "Idempotency-Key" => "agent-foreign-0001" },
      as: :json
    assert_response :forbidden
    assert_nil AgentPostingToken.find(other_token_id).last_used_at

    # 4. Foreign destination refused (404)
    post "/api/v1/agent/messages",
      params: { channel_id: @other_channel.id, body: "Foreign channel" },
      headers: { "Authorization" => "Bearer #{csg_plaintext}", "Idempotency-Key" => "agent-foreign-0002" },
      as: :json
    assert_response :not_found

    post "/api/v1/agent/messages",
      params: { direct_conversation_id: @other_dm.id, body: "Foreign DM" },
      headers: { "Authorization" => "Bearer #{csg_plaintext}", "Idempotency-Key" => "agent-foreign-0003" },
      as: :json
    assert_response :not_found

    # 5. Missing scope (403) and off-allowlist route (401) refused
    get "/api/v1/channels", headers: { "Authorization" => "Bearer #{csg_plaintext}" }
    assert_response :forbidden
    assert_equal "forbidden_scope", json.fetch("code")
    assert_equal "read", json.fetch("scope")
    post "/api/v1/channels/#{@csg_channel.id}/messages",
      params: { body: "Wrong route" },
      headers: { "Authorization" => "Bearer #{csg_plaintext}" }, as: :json
    assert_response :unauthorized

    # 6. Revoked actor refused (401)
    @csg.school_memberships.find_by!(user: @csg_admin).update!(state: :revoked)
    post "/api/v1/agent/messages",
      params: { channel_id: @csg_channel.id, body: "After revoke" },
      headers: { "Authorization" => "Bearer #{csg_plaintext}", "Idempotency-Key" => "agent-revoked-0001" },
      as: :json
    assert_response :unauthorized
  end

  test "device and preference endpoints stay actor-only while transcription requires an enabled school" do
    # User with zero school memberships can still manage account-level push/nudge prefs
    get "/api/v1/push_subscriptions/config", headers: auth(@no_school_user)
    assert_response :ok
    get "/api/v1/mobile_push_tokens/config", headers: auth(@no_school_user)
    assert_response :ok
    get "/api/v1/nudge_preferences", headers: auth(@no_school_user)
    assert_response :ok
    patch "/api/v1/nudge_preferences", params: { learner_nudges_enabled: false }, headers: auth(@no_school_user), as: :json
    assert_response :ok
    assert_equal false, json.fetch("learner_nudges_enabled")

    # OpenaiVoiceProvider vocabulary resolves per school and preserves Guam for CSG
    csg_vocab = OpenaiVoiceProvider.vocabulary_for(@csg)
    other_vocab = OpenaiVoiceProvider.vocabulary_for(@other)
    neutral_vocab = OpenaiVoiceProvider.vocabulary_for(nil)

    assert_includes csg_vocab, "Guam"
    assert_includes csg_vocab, SchoolBrand.current.name
    assert_includes other_vocab, "Hafa Academy"
    refute_includes other_vocab, "Guam"
    refute_includes other_vocab, "Code School of Guam"
    refute_includes neutral_vocab, "Guam"
    refute_includes neutral_vocab, "Hafa Academy"

    # Dictation defaults to on for CSG and requires an explicit setting elsewhere.
    ENV["VOICE_TRANSCRIPTION_ENABLED"] = "true"
    captured_vocabularies = []
    original_new = OpenaiVoiceProvider.method(:new)
    OpenaiVoiceProvider.define_singleton_method(:new) do |**kwargs|
      provider = original_new.call(**kwargs)
      captured_vocabularies << provider.prompt_vocabulary
      provider.define_singleton_method(:configured?) { true }
      provider.define_singleton_method(:transcribe) { |*_args, **_kw| "hello world" }
      provider.define_singleton_method(:clean_up) { |_raw| { suggested_text: "Hello world.", warnings: [] } }
      provider
    end

    begin
      [ [ @dual_user, "csg", :ok ], [ @dual_user, "hafa-other", :forbidden ],
        [ @no_school_user, nil, :forbidden ], [ @no_school_user, "hafa-other", :forbidden ],
        [ @dual_user, "hafa-other", :ok ] ].each_with_index do |(user, slug, status), index|
        SchoolSetting.find_or_create_by!(school_id: @other.id).update!(features: { "voice_dictation" => true }) if index == 4
        Tempfile.create([ "voice", ".m4a" ]) do |file|
          file.binmode
          file.write(m4a_bytes(duration_seconds: 5))
          file.rewind
          upload = Rack::Test::UploadedFile.new(file.path, "audio/mp4", true, original_filename: "note.m4a")
          post "/api/v1/transcriptions",
            params: { audio: upload, surface: "message", cleanup: "conservative", duration_seconds: 5 },
            headers: auth(user, slug)
          assert_response status
          assert_equal "voice_dictation_disabled", response.parsed_body["code"] if index == 1
        end
      end
    ensure
      OpenaiVoiceProvider.define_singleton_method(:new, original_new)
    end

    assert_equal 2, captured_vocabularies.length
    assert_includes captured_vocabularies[0], "Guam"
    assert_includes captured_vocabularies[1], "Hafa Academy"
    refute_includes captured_vocabularies[1], "Guam"
  end

  test "a class cannot enable dictation while its school has it off" do
    path = "/api/v1/cohorts/#{@other_cohort.id}/feature_settings"
    headers = auth(@other_admin, "hafa-other")
    before = @other_cohort.settings

    assert_no_difference -> { FeatureSwitchChange.where(cohort_id: @other_cohort.id).count } do
      patch path, params: { features: { voice_dictation: true } }, headers: headers, as: :json
    end

    assert_response :unprocessable_entity
    assert_equal "Turn on voice dictation for the school before enabling it for a class.", json.fetch("error")
    assert_equal before, @other_cohort.reload.settings
  end

  test "an assigned instructor can disable dictation for one class and learner requests use that class" do
    other_class = Cohort.create!(name: "Second CSG Cohort", curriculum: @csg_curriculum, school_id: @csg.id,
      start_date: Date.current - 3, status: :active)
    other_class.enrollments.create!(user: @csg_student, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :active)

    patch "/api/v1/cohorts/#{other_class.id}/feature_settings",
      params: { features: { voice_dictation: false } }, headers: auth(@csg_teacher, "csg"), as: :json
    assert_response :not_found

    path = "/api/v1/cohorts/#{@csg_cohort.id}/feature_settings"
    patch path, params: { features: { voice_dictation: false, announcements: false } },
      headers: auth(@csg_teacher, "csg"), as: :json
    assert_response :forbidden

    patch path, params: { features: { voice_dictation: false } }, headers: auth(@csg_teacher, "csg"), as: :json
    assert_response :ok

    get "/api/v1/session", headers: auth(@csg_student, "csg")
    assert_response :ok
    classes = json.fetch("enrollments").map { |entry| entry.fetch("cohort") }.index_by { |entry| entry.fetch("id") }
    assert_equal false, classes.fetch(@csg_cohort.id).fetch("features").fetch("voice_dictation")
    refute classes.fetch(other_class.id).fetch("features").key?("voice_dictation")

    ENV["VOICE_TRANSCRIPTION_ENABLED"] = "true"
    headers = auth(@csg_student, "csg")
    [ {}, { cohort_id: @csg_cohort.id }, { cohort_id: @other_cohort.id } ].each do |context|
      post "/api/v1/transcriptions", params: { surface: "message", **context }, headers: headers
      assert_response :forbidden
      assert_equal "voice_dictation_disabled", json.fetch("code")
    end

    post "/api/v1/transcriptions", params: { surface: "message", cleanup: "conservative", cohort_id: other_class.id }, headers: headers
    assert_response :unprocessable_entity
    assert_equal "Choose a voice recording.", json.fetch("error")
  end

  test "no push, email, or mention crosses schools even after a job retry" do
    accept_policy!(@csg_admin, @csg)

    pushed_user_ids = []
    emailed_user_ids = []
    mention_emailed_user_ids = []

    orig_web_ann = WebPushNotificationService.method(:announcement_published)
    orig_expo_ann = ExpoPushNotificationService.method(:announcement_published)
    orig_web_msg = WebPushNotificationService.method(:message_created)
    orig_expo_msg = ExpoPushNotificationService.method(:message_created)
    orig_dm_email = NotificationEmailService.method(:send_message_notification)
    orig_mention_email = NotificationEmailService.method(:send_message_mention)

    WebPushNotificationService.define_singleton_method(:announcement_published) { |_r, notifs| pushed_user_ids.concat(notifs.pluck(:user_id)) }
    ExpoPushNotificationService.define_singleton_method(:announcement_published) { |_r, notifs| pushed_user_ids.concat(notifs.pluck(:user_id)) }
    WebPushNotificationService.define_singleton_method(:message_created) { |_r, notifs| pushed_user_ids.concat(notifs.pluck(:user_id)) }
    ExpoPushNotificationService.define_singleton_method(:message_created) { |_r, notifs| pushed_user_ids.concat(notifs.pluck(:user_id)) }
    NotificationEmailService.define_singleton_method(:send_message_notification) { |user:, **_kw| emailed_user_ids << user.id }
    NotificationEmailService.define_singleton_method(:send_message_mention) { |user:, **_kw| mention_emailed_user_ids << user.id }

    begin
      # 1. Announcement push + retry after revoking a member (with SchoolContext.current == nil!)
      ann = Announcement.create!(school_id: @csg.id, author: @csg_admin, title: "Push Test", body: "Body", audience: :global, status: :published, push_requested_at: Time.current)
      notif_csg = Notification.create!(school_id: @csg.id, user: @csg_student, actor: @csg_admin, notifiable: ann, notification_type: :announcement, title: ann.title, body: ann.body, path: "/announcements/#{ann.id}")
      notif_dual = Notification.create!(school_id: @csg.id, user: @dual_user, actor: @csg_admin, notifiable: ann, notification_type: :announcement, title: ann.title, body: ann.body, path: "/announcements/#{ann.id}")
      notif_foreign = Notification.create!(school_id: @other.id, user: @other_student, actor: @other_admin, notifiable: ann, notification_type: :announcement, title: ann.title, body: ann.body, path: "/announcements/#{ann.id}")

      # Revoke dual_user in CSG before retry
      @csg.school_memberships.find_by!(user: @dual_user).update!(state: :revoked)
      PushNotificationJob.perform_now("Announcement", ann.id, [ notif_csg.id, notif_dual.id, notif_foreign.id ])
      assert_includes pushed_user_ids, @csg_student.id
      refute_includes pushed_user_ids, @dual_user.id, "revoked member must not receive push on retry"
      refute_includes pushed_user_ids, @other_student.id, "foreign user must not receive push on retry"

      # 2. DM notification email + Message push + Mention email retries with SchoolContext.current == nil
      pushed_user_ids.clear
      msg = @csg_dm.messages.create!(school_id: @csg.id, author: @csg_admin, body: "Ping @everyone", mention_user_ids: [ @csg_student.id, @other_student.id ])
      dm_notif_csg = Notification.create!(school_id: @csg.id, user: @csg_student, actor: @csg_admin, notifiable: msg, notification_type: :direct_message, title: "DM", body: "Ping", path: "/messages/dm/#{@csg_dm.id}")
      dm_notif_foreign = Notification.create!(school_id: @other.id, user: @other_student, actor: @other_admin, notifiable: msg, notification_type: :direct_message, title: "DM", body: "Ping", path: "/messages/dm/#{@csg_dm.id}")

      MessageNotificationEmailJob.perform_now(msg.id, [ dm_notif_csg.id, dm_notif_foreign.id ])
      assert_equal [ @csg_student.id ], emailed_user_ids

      MessageMentionEmailJob.perform_now(msg.id, [ @csg_student.id, @other_student.id, @dual_user.id ])
      assert_equal [ @csg_student.id ], mention_emailed_user_ids

      PushNotificationJob.perform_now("Message", msg.id, [ dm_notif_csg.id, dm_notif_foreign.id ])
      assert_equal [ @csg_student.id ], pushed_user_ids.uniq
    ensure
      WebPushNotificationService.define_singleton_method(:announcement_published, orig_web_ann)
      ExpoPushNotificationService.define_singleton_method(:announcement_published, orig_expo_ann)
      WebPushNotificationService.define_singleton_method(:message_created, orig_web_msg)
      ExpoPushNotificationService.define_singleton_method(:message_created, orig_expo_msg)
      NotificationEmailService.define_singleton_method(:send_message_notification, orig_dm_email)
      NotificationEmailService.define_singleton_method(:send_message_mention, orig_mention_email)
    end
  end

  test "flag-off rollback leaves legacy writes working on school-owned rows for a global admin with no membership" do
    # Seed school-owned rows under activation
    accept_policy!(@csg_admin, @csg)
    owned_ann = Announcement.create!(school_id: @csg.id, author: @csg_admin, title: "Owned Draft", body: "Initial", audience: :cohort, cohort: @csg_cohort, status: :draft)
    owned_msg = @csg_channel.messages.create!(school_id: @csg.id, author: @csg_admin, body: "Owned message")
    owned_read_state = @csg_channel.channel_read_states.create!(school_id: @csg.id, user: @csg_student, last_read_message: owned_msg, last_read_at: owned_msg.created_at)
    owned_notif = Notification.create!(school_id: @csg.id, user: @csg_admin, actor: @csg_admin, notifiable: owned_msg, notification_type: :message, title: "Owned", body: "Owned", path: "/messages/#{@csg_channel.id}")

    # Roll back: flag OFF!
    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    # Global admin with ZERO SchoolMembership rows!
    global_admin = make_user("rollback-global-admin", :admin)
    SchoolMembership.where(user_id: global_admin.id).delete_all
    global_admin.update!(community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    assert_empty global_admin.reload.school_memberships

    # 1. Create channel in school-owned workspace -> succeeds and inherits ownership
    post "/api/v1/channels", params: { workspace_id: @csg_ws.id, name: "Rollback Channel" }, headers: auth(global_admin), as: :json
    assert_response :created
    assert_equal @csg.id, Channel.find(json.dig("channel", "id")).school_id

    # 2. Add member to school-owned community workspace -> succeeds, untagged
    post "/api/v1/workspaces/#{@csg_community.id}/memberships", params: { user_ids: [ global_admin.id ] }, headers: auth(global_admin), as: :json
    assert_response :created
    assert_nil @csg_community.workspace_memberships.find_by!(user: global_admin).school_id

    # 3. Post message in school-owned channel -> succeeds, untagged; student's existing school-owned read state advances cleanly!
    post "/api/v1/channels/#{@csg_channel.id}/messages", params: { body: "Rollback post" }, headers: auth(global_admin), as: :json
    assert_response :created
    rollback_msg_id = json.dig("message", "id")
    assert_nil Message.find(rollback_msg_id).school_id

    patch "/api/v1/channels/#{@csg_channel.id}/read", params: { message_id: rollback_msg_id }, headers: auth(@csg_student), as: :json
    assert_response :ok
    assert_equal rollback_msg_id, owned_read_state.reload.last_read_message_id

    # 4. Pin, react, edit, and delete pre-existing school-owned message as global admin with no membership
    patch "/api/v1/messages/#{owned_msg.id}/pin", headers: auth(global_admin)
    assert_response :ok
    assert_equal global_admin.id, owned_msg.reload.pinned_by_id

    post "/api/v1/messages/#{owned_msg.id}/reactions", params: { emoji: "🚀" }, headers: auth(global_admin), as: :json
    assert_response :ok
    assert_nil owned_msg.message_reactions.find_by!(user: global_admin).school_id

    patch "/api/v1/messages/#{owned_msg.id}", params: { body: "Edited during rollback" }, headers: auth(global_admin), as: :json
    assert_response :ok

    delete "/api/v1/messages/#{owned_msg.id}", headers: auth(global_admin)
    assert_response :ok
    assert owned_msg.reload.deleted?

    # 5. Update preference on school-owned channel as global admin with no membership -> untagged
    patch "/api/v1/message_preferences", params: { target_type: "Channel", target_id: @csg_channel.id, muted: true }, headers: auth(global_admin), as: :json
    assert_response :ok
    pref = MessagePreference.find_by!(user: global_admin, target: @csg_channel)
    assert_nil pref.school_id
    assert_nil pref.channel_id

    # 6. Schedule, publish, edit, and archive school-owned announcement as global admin with no membership
    patch "/api/v1/announcements/#{owned_ann.id}", params: { scheduled_for: 2.days.from_now.iso8601 }, headers: auth(global_admin), as: :json
    assert_response :ok
    patch "/api/v1/announcements/#{owned_ann.id}", params: { status: "published", title: "Published in rollback" }, headers: auth(global_admin), as: :json
    assert_response :ok
    patch "/api/v1/announcements/#{owned_ann.id}", params: { title: "Edited in rollback", body: "Updated body" }, headers: auth(global_admin), as: :json
    assert_response :ok
    assert_equal global_admin.id, owned_ann.reload.edited_by_id
    delete "/api/v1/announcements/#{owned_ann.id}", headers: auth(global_admin)
    assert_response :ok

    # 7. Mark school-owned notification read
    patch "/api/v1/notifications/#{owned_notif.id}/read", headers: auth(@csg_admin)
    assert_response :ok
    assert owned_notif.reload.read?

    # 8. Issue & use agent token as global admin with no membership -> succeeds, untagged
    post "/api/v1/agent_posting_tokens", params: { name: "Rollback Agent" }, headers: auth(global_admin), as: :json
    assert_response :created
    token_plaintext = json.fetch("token")
    assert_nil AgentPostingToken.find(json.dig("agent_posting_token", "id")).school_id

    post "/api/v1/agent/messages",
      params: { channel_id: @csg_channel.id, body: "Rollback agent post" },
      headers: { "Authorization" => "Bearer #{token_plaintext}", "Idempotency-Key" => "rollback-agent-0001" },
      as: :json
    assert_response :created
    assert_nil Message.find(json.dig("message", "id")).school_id
  end

  test "rollback hides other-school announcements and leaves their scheduled delivery untouched" do
    @csg.school_memberships.find_by!(user: @dual_user).update!(role: :admin)
    attributes = { school_id: @other.id, author: @dual_user, audience: :global, body: "Other school only" }
    draft = Announcement.create!(**attributes, title: "Foreign draft", status: :draft, client_request_id: "foreign-retry-0001")
    scheduled = Announcement.create!(**attributes, title: "Foreign scheduled", status: :draft,
      scheduled_for: 1.hour.from_now, scheduled_by: @dual_user, scheduled_send_push: true)
    outbox_time = 10.minutes.ago
    published = Announcement.create!(**attributes, title: "Foreign posted", status: :published,
      fanout_requested_at: outbox_time, fanout_recipient_ids: [ @other_student.id ], push_requested_at: outbox_time)
    push_ready = Announcement.create!(**attributes, title: "Foreign push ready", status: :published,
      fanout_requested_at: outbox_time, fanout_settled_at: outbox_time, push_requested_at: outbox_time)
    notification = Notification.create!(school_id: @other.id, user: @dual_user, actor: @dual_user,
      notifiable: push_ready, notification_type: :announcement, title: push_ready.title, body: push_ready.body, path: "/announcements/#{push_ready.id}")
    foreign_ids = [ draft.id, scheduled.id, published.id, push_ready.id ]

    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    [ @csg_admin, @csg_student ].each do |reader|
      [ draft, scheduled, published ].each do |announcement|
        get "/api/v1/announcements/#{announcement.id}", headers: auth(reader)
        assert_response :not_found
      end
      get "/api/v1/announcements", params: (reader.admin? ? { scope: "manage" } : {}), headers: auth(reader)
      assert_response :ok
      assert_empty json.fetch("announcements").map { |row| row.fetch("id") } & foreign_ids
    end

    patch "/api/v1/announcements/#{draft.id}", params: { status: "published" }, headers: auth(@csg_admin), as: :json
    assert_response :not_found

    get "/api/v1/notifications", params: { category: "updates" }, headers: auth(@dual_user)
    assert_response :ok
    refute_includes json.fetch("notifications").map { |row| row.fetch("id") }, notification.id
    patch "/api/v1/notifications/#{notification.id}/read", headers: auth(@dual_user), as: :json
    assert_response :not_found
    assert_nil notification.reload.read_at

    post "/api/v1/announcements",
      params: { title: "Legacy draft", audience: "global", status: "draft", client_request_id: draft.client_request_id },
      headers: auth(@dual_user), as: :json
    assert_response :created
    refute_equal draft.id, json.dig("announcement", "id")

    now = scheduled.scheduled_for + 1.minute
    assert_equal({ would_publish: 0, would_requeue_push: 0, would_requeue_fanout: 0 }, ScheduledAnnouncementPublisher.preview(now))
    assert_empty published.recipients
    assert_no_enqueued_jobs(only: PushNotificationJob) do
      assert_no_difference -> { Notification.count } do
        metrics = ScheduledAnnouncementPublisher.new.call(now: now)
        assert_equal [ 0, 0, 0 ], metrics.values_at(:claimed, :fanout_requeued, :push_requeued)
        assert_empty NotificationDeliveryService.announcement_published(published, push: true)
        AnnouncementFanoutJob.perform_now(published.id)
        PushNotificationJob.perform_now("Announcement", push_ready.id, [ notification.id ])
      end
    end

    assert draft.reload.draft?
    assert scheduled.reload.scheduled?
    assert_nil published.reload.fanout_settled_at
    assert_equal [ @other_student.id ], published.fanout_recipient_ids
    assert_empty push_ready.reload.web_push_attempted_notification_ids
    assert_empty push_ready.expo_push_attempted_notification_ids
    assert_nil push_ready.push_settled_at
  end

  test "accepting the current CSG policy keeps the learner accepted after rollback" do
    post "/api/v1/community_policy/accept", params: { accepted: true, version: CommunityPolicy::VERSION },
      headers: auth(@csg_student, "csg"), as: :json
    assert_response :ok
    receipt = CommunityPolicyAcceptance.find_by!(school: @csg, user: @csg_student, version: CommunityPolicy::VERSION)
    assert_equal receipt.accepted_at, @csg_student.reload.community_terms_accepted_at
    assert_equal CommunityPolicy::VERSION, @csg_student.community_terms_version

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    post "/api/v1/sessions", headers: auth(@csg_student), as: :json
    assert_response :ok
    assert_equal true, json.dig("user", "community_policy", "accepted")
  end

  test "dual-school announcement client_request_id does not collide across schools and preserves legacy replay" do
    @csg.school_memberships.find_by!(user: @dual_user).update!(role: :admin)

    post "/api/v1/announcements",
      params: { title: "CSG Dual Retry", body: "CSG body", audience: "global", client_request_id: "dual-retry-0001" },
      headers: auth(@dual_user, "csg"), as: :json
    assert_response :created
    csg_id = json.dig("announcement", "id")

    post "/api/v1/announcements",
      params: { title: "Other Dual Retry", body: "Other body", audience: "global", client_request_id: "dual-retry-0001" },
      headers: auth(@dual_user, "hafa-other"), as: :json
    assert_response :created
    other_id = json.dig("announcement", "id")
    refute_equal csg_id, other_id

    # Replaying in each school returns that school's own announcement.
    post "/api/v1/announcements",
      params: { title: "CSG Dual Retry", body: "CSG body", audience: "global", client_request_id: "dual-retry-0001" },
      headers: auth(@dual_user, "csg"), as: :json
    assert_response :created
    assert_equal csg_id, json.dig("announcement", "id")

    post "/api/v1/announcements",
      params: { title: "Other Dual Retry", body: "Other body", audience: "global", client_request_id: "dual-retry-0001" },
      headers: auth(@dual_user, "hafa-other"), as: :json
    assert_response :created
    assert_equal other_id, json.dig("announcement", "id")

    # Flag-off rollback keeps legacy uniqueness and replay behavior for untagged rows.
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    post "/api/v1/announcements",
      params: { title: "Legacy Retry", body: "Legacy body", audience: "global", client_request_id: "legacy-retry-0001" },
      headers: auth(@dual_user), as: :json
    assert_response :created
    legacy_id = json.dig("announcement", "id")
    assert_nil Announcement.find(legacy_id).school_id

    post "/api/v1/announcements",
      params: { title: "Legacy Retry", body: "Legacy body", audience: "global", client_request_id: "legacy-retry-0001" },
      headers: auth(@dual_user), as: :json
    assert_response :created
    assert_equal legacy_id, json.dig("announcement", "id")
  end

  test "channel fan-out matches visible_to feature switches resolved from destination school outside request context" do
    csg_setting = SchoolSetting.new(features: { "class_channels" => true, "self_paced_peer_space" => true })
    other_setting = SchoolSetting.new(features: { "class_channels" => false, "self_paced_peer_space" => false })
    requested_school_ids = []

    orig_for_school_id = SchoolSetting.method(:for_school_id)
    SchoolSetting.define_singleton_method(:for_school_id) do |sid|
      requested_school_ids << sid
      sid == @other_id_for_stub ? other_setting : csg_setting
    end
    SchoolSetting.instance_variable_set(:@other_id_for_stub, @other.id)

    csg_context = SchoolContext.resolve(user: @csg_admin, selector: "csg")
    other_student_context = SchoolContext.resolve(user: @other_student, selector: "hafa-other")

    # Ambient context is CSG (class_channels ON), but @other_channel belongs to @other (class_channels OFF).
    SchoolContext::Request.set(context: csg_context) do
      refute @other_channel.visible_to?(@other_student, context: other_student_context)
      recipient_ids = @other_channel.recipients(context: nil).pluck(:id)
      refute_includes recipient_ids, @other_student.id, "fan-out must not reach learner when class_channels is off in destination school"
      assert_includes recipient_ids, @other_admin.id
    end
    assert_includes requested_school_ids, @other.id
    refute_includes requested_school_ids, @csg.id, "fan-out must resolve settings from destination school, not ambient CSG context"

    # Outside any request context (SchoolContext.current == nil), self-paced peer space resolves from destination school.
    self_paced_cohort = Cohort.create!(name: "Other SP", curriculum: @other_curriculum, school_id: @other.id, start_date: Date.current - 2, status: :active, course_delivery: :self_paced, settings: { "features" => { "self_paced_peer_space" => true } })
    self_paced_cohort.enrollments.create!(user: @other_student, school_id: @other.id, curriculum_id: @other_curriculum.id, status: :active)
    sp_ws = Workspace.create!(name: "Other SP WS", slug: "other-sp-ws-#{self_paced_cohort.id}", workspace_type: :cohort, cohort: self_paced_cohort, school_id: @other.id)
    sp_channel = sp_ws.channels.create!(name: "Class Chat", cohort: self_paced_cohort, school_id: @other.id)

    SchoolContext::Request.set(context: nil) do
      refute sp_channel.visible_to?(@other_student, context: other_student_context)
      assert_equal [ @other_admin.id, @dual_user.id ].sort, sp_channel.recipients(context: nil).pluck(:id).sort
    end
  ensure
    SchoolSetting.define_singleton_method(:for_school_id, orig_for_school_id) if orig_for_school_id
  end

  test "push and email jobs bind notifications to exact notifiable and school, settle after revocation, and reject unowned destinations" do
    # 1. Announcement push settles cleanly even when one notified user loses membership before push runs,
    #    and ignores a notification ID belonging to another notifiable or another school.
    ann = Announcement.create!(school_id: @csg.id, author: @csg_admin, title: "Settle Me", body: "Body", audience: :global, status: :published, push_requested_at: Time.current, fanout_settled_at: Time.current)
    other_ann = Announcement.create!(school_id: @other.id, author: @other_admin, title: "Foreign", body: "Body", audience: :global, status: :published)
    valid_notif = Notification.create!(school_id: @csg.id, user: @csg_student, actor: @csg_admin, notifiable: ann, notification_type: :announcement, title: ann.title, body: ann.body, path: "/announcements/#{ann.id}")
    revoked_notif = Notification.create!(school_id: @csg.id, user: @dual_user, actor: @csg_admin, notifiable: ann, notification_type: :announcement, title: ann.title, body: ann.body, path: "/announcements/#{ann.id}")
    foreign_notif = Notification.create!(school_id: @other.id, user: @other_student, actor: @other_admin, notifiable: other_ann, notification_type: :announcement, title: other_ann.title, body: other_ann.body, path: "/announcements/#{other_ann.id}")

    wrong_school_recipient = make_user("wrong-school-notice", :student)
    @csg.school_memberships.create!(user: wrong_school_recipient, role: :student, state: :active)
    @other.school_memberships.create!(user: wrong_school_recipient, role: :student, state: :active)
    @csg_cohort.enrollments.create!(user: wrong_school_recipient, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :active)
    wrong_school_notice = Notification.create!(school_id: @other.id, user: wrong_school_recipient, notifiable: ann,
      notification_type: :announcement, title: ann.title, path: "/announcements/#{ann.id}")
    assert_includes ann.recipients, wrong_school_recipient

    @csg.school_memberships.find_by!(user: @dual_user).update!(state: :revoked)

    pushed_web = []
    pushed_expo = []
    orig_web = WebPushNotificationService.method(:announcement_published)
    orig_expo = ExpoPushNotificationService.method(:announcement_published)
    WebPushNotificationService.define_singleton_method(:announcement_published) { |_a, notifs| pushed_web.concat(notifs.pluck(:id)); true }
    ExpoPushNotificationService.define_singleton_method(:announcement_published) { |_a, notifs| pushed_expo.concat(notifs.pluck(:id)); true }
    begin
      PushNotificationJob.perform_now("Announcement", ann.id, [ valid_notif.id, revoked_notif.id, foreign_notif.id, wrong_school_notice.id ])
    ensure
      WebPushNotificationService.define_singleton_method(:announcement_published, orig_web)
      ExpoPushNotificationService.define_singleton_method(:announcement_published, orig_expo)
    end

    assert_equal [ valid_notif.id ], pushed_web
    assert_equal [ valid_notif.id ], pushed_expo
    assert ann.reload.push_settled_at.present?, "announcement push must settle once all eligible recipients are claimed"

    # 2. Unowned message and mismatched notifications produce zero notifications, pushes, emails, or mentions.
    unowned_msg = @csg_channel.messages.create!(author: @csg_admin, body: "Untagged @#{@csg_student.full_name}", school_id: nil)
    assert_empty NotificationDeliveryService.message_created(unowned_msg, push: true)

    csg_msg = @csg_dm.messages.create!(author: @csg_admin, body: "Scoped DM", school_id: @csg.id)
    other_dm_msg = @other_dm.messages.create!(author: @other_admin, body: "Other DM", school_id: @other.id)
    valid_dm_notif = Notification.create!(school_id: @csg.id, user: @csg_student, actor: @csg_admin, notifiable: csg_msg, notification_type: :direct_message, title: "DM", body: "Scoped DM", path: "/messages/dm/#{@csg_dm.id}")
    wrong_source_notif = Notification.create!(school_id: @other.id, user: @other_student, actor: @other_admin, notifiable: other_dm_msg, notification_type: :direct_message, title: "Other", body: "Other DM", path: "/messages/dm/#{@other_dm.id}")

    same_school_dm = @csg_dm.messages.create!(author: @csg_admin, body: "Different CSG DM", school_id: @csg.id)
    same_school_wrong_source = Notification.create!(school_id: @csg.id, user: @csg_student, actor: @csg_admin,
      notifiable: same_school_dm, notification_type: :direct_message, title: "Different DM", path: "/messages/dm/#{@csg_dm.id}")

    emailed_ids = []
    mentioned_ids = []
    orig_send_dm = NotificationEmailService.method(:send_message_notification)
    orig_send_mention = NotificationEmailService.method(:send_message_mention)
    NotificationEmailService.define_singleton_method(:send_message_notification) { |user:, message:, notification:| emailed_ids << [ user.id, message.id, notification.id ] }
    NotificationEmailService.define_singleton_method(:send_message_mention) { |user:, message:| mentioned_ids << [ user.id, message.id ] }
    begin
      MessageNotificationEmailJob.perform_now(csg_msg.id, [ valid_dm_notif.id, wrong_source_notif.id, same_school_wrong_source.id ])
      MessageNotificationEmailJob.perform_now(unowned_msg.id, [ valid_dm_notif.id ])
      MessageMentionEmailJob.perform_now(unowned_msg.id, [ @csg_student.id ])
    ensure
      NotificationEmailService.define_singleton_method(:send_message_notification, orig_send_dm)
      NotificationEmailService.define_singleton_method(:send_message_mention, orig_send_mention)
    end

    assert_equal [ [ @csg_student.id, csg_msg.id, valid_dm_notif.id ] ], emailed_ids
    assert_empty mentioned_ids

    # 3. Direct WebPushNotificationService.message_created ignores foreign/wrong-source rows and unowned messages.
    delivered_users = []
    service = WebPushNotificationService.new
    service.define_singleton_method(:deliver_to_user) { |user_id, _payload| delivered_users << user_id }
    service.message_created(csg_msg, [ valid_dm_notif, wrong_source_notif, same_school_wrong_source ])
    service.message_created(unowned_msg, [ valid_dm_notif ])
    assert_equal [ @csg_student.id ], delivered_users
  end

  test "publishing rechecks a membership revoked while the announcement lock was acquired" do
    draft = Announcement.create!(school_id: @csg.id, author: @csg_admin, title: "Locked draft", body: "Draft", audience: :global, status: :draft)
    membership = @csg.school_memberships.find_by!(user: @csg_admin)
    original_lock = Announcement.instance_method(:lock!)
    Announcement.define_method(:lock!) do |*args|
      result = original_lock.bind_call(self, *args)
      if id == draft.id
        SchoolContext.resolve(user: draft.author, selector: "csg")
        # Simulate a concurrent commit at the lock boundary without invalidating the request cache.
        self.class.connection.raw_connection.exec_params("UPDATE school_memberships SET state = 'revoked' WHERE id = $1", [ membership.id ])
      end
      result
    end

    patch "/api/v1/announcements/#{draft.id}", params: { status: "published" }, headers: auth(@csg_admin, "csg"), as: :json

    assert_response :forbidden
    assert draft.reload.draft?
    assert_empty draft.notifications
  ensure
    Announcement.define_method(:lock!, original_lock) if original_lock
  end

  test "publishing rechecks a cohort assignment removed during the announcement lock wait" do
    announcement = Announcement.create!(school_id: @csg.id, author: @csg_teacher, cohort: @csg_cohort,
      title: "Posted announcement", body: "Original", audience: :cohort, status: :published)
    assignment = @csg_cohort.cohort_instructor_assignments.find_by!(user: @csg_teacher)
    author = @csg_teacher
    original_lock = Announcement.instance_method(:lock!)
    Announcement.define_method(:lock!) do |*args|
      result = original_lock.bind_call(self, *args)
      if id == announcement.id
        context = SchoolContext.resolve(user: author, selector: "csg")
        context.assignments_for(author).includes(:cohort).to_a
        # Simulate a concurrent commit without clearing the cached assignment query.
        self.class.connection.raw_connection.exec_params("DELETE FROM cohort_instructor_assignments WHERE id = $1", [ assignment.id ])
      end
      result
    end

    patch "/api/v1/announcements/#{announcement.id}", params: { body: "Unauthorized edit" }, headers: auth(author, "csg"), as: :json

    assert_response :forbidden
    assert_equal "Original", announcement.reload.body
  ensure
    Announcement.define_method(:lock!, original_lock) if original_lock
  end

  test "an author's message key reused in another school returns a conflict without content" do
    accept_policy!(@dual_user, @other)
    original = @csg_channel.messages.create!(school_id: @csg.id, author: @dual_user,
      body: "CSG-only content", client_message_id: "global-replay-key")

    assert_no_difference "Message.count" do
      post "/api/v1/channels/#{@other_channel.id}/messages",
        params: { body: "Other school message", client_message_id: original.client_message_id },
        headers: auth(@dual_user, "hafa-other"), as: :json
      assert_response :conflict
    end

    assert_equal({ "errors" => [ "Client message ID has already been used for a different message" ] }, json)
  end

  test "activated fanout retries skip learners who left the cohort or lost school access" do
    remaining = make_user("fanout-current", :student)
    @csg.school_memberships.create!(user: remaining, role: :student, state: :active)
    @csg_cohort.enrollments.create!(user: remaining, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :active)
    announcement = Announcement.create!(school_id: @csg.id, author: @csg_admin, cohort: @csg_cohort,
      title: "CSG update", body: "CSG only", audience: :cohort, status: :published)
    snapshot = announcement.recipients.order(:id).pluck(:id)
    assert_equal [ @csg_student.id, @dual_user.id, remaining.id ].sort, snapshot
    announcement.update_columns(fanout_requested_at: 10.minutes.ago, fanout_recipient_ids: snapshot)
    @csg_enrollment.update!(status: :dropped)
    @csg.school_memberships.find_by!(user: @dual_user).update!(state: :revoked)

    2.times { AnnouncementFanoutJob.perform_now(announcement.id) }

    assert_equal [ remaining.id ], announcement.notifications.pluck(:user_id)
    assert_equal snapshot.last, announcement.reload.fanout_cursor
    assert_empty announcement.fanout_recipient_ids
    assert_not_nil announcement.fanout_settled_at
  end

  test "the refused draft's system notice is visible only to its author in that school" do
    draft = Announcement.create!(school_id: @csg.id, author: @csg_teacher, cohort: @csg_cohort,
      title: "Refused draft", body: "Words", audience: :cohort, status: :draft, schedule_failure: "No longer authorized")
    notice = draft.notifications.create!(school_id: @csg.id, user: @csg_teacher, notification_type: :system,
      title: draft.schedule_failure, path: "/announcements?scope=manage&status=draft")
    wrong_recipient = draft.notifications.create!(school_id: @csg.id, user: @csg_admin, notification_type: :system,
      title: draft.schedule_failure, path: notice.path)

    get "/api/v1/notifications", headers: auth(@csg_teacher, "csg")
    assert_response :ok
    assert_includes json.fetch("notifications").pluck("id"), notice.id

    get "/api/v1/notifications", headers: auth(@csg_admin, "csg")
    assert_response :ok
    refute_includes json.fetch("notifications").pluck("id"), wrong_recipient.id
  end

  test "active attachment and text-only replays are idempotent" do
    accept_policy!(@csg_admin, @csg)
    attachment = { s3_key: "message_attachments/channel_#{@csg_channel.id}/existing/replay.png",
      filename: "replay.png", content_type: "image/png", byte_size: 120 }
    existing = @csg_channel.messages.create!(school_id: @csg.id, author: @csg_admin, body: "With attachment", client_message_id: "attachment-replay")
    existing.message_attachments.create!(**attachment, school_id: @csg.id, uploaded_by: @csg_admin)
    text = @csg_channel.messages.create!(school_id: @csg.id, author: @csg_admin, body: "Text only", client_message_id: "text-replay")

    post "/api/v1/channels/#{@csg_channel.id}/messages",
      params: { body: existing.body, client_message_id: existing.client_message_id, attachments: [ attachment ] },
      headers: auth(@csg_admin, "csg"), as: :json
    assert_response :ok
    assert_equal existing.id, json.dig("message", "id")

    post "/api/v1/channels/#{@csg_channel.id}/messages",
      params: { body: text.body, client_message_id: text.client_message_id }, headers: auth(@csg_admin, "csg"), as: :json
    assert_response :ok
    assert_equal text.id, json.dig("message", "id")
  end

  test "legacy global publication skips learners enrolled only outside CSG" do
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    announcement = Announcement.create!(author: @csg_admin, title: "CSG update", body: "CSG only", audience: :global, status: :published)

    pushed_user_ids = []
    providers = [ WebPushNotificationService, ExpoPushNotificationService ]
    originals = providers.to_h { |provider| [ provider, provider.method(:announcement_published) ] }
    providers.each do |provider|
      provider.define_singleton_method(:announcement_published) do |_record, notices|
        pushed_user_ids.concat(notices.pluck(:user_id))
      end
    end

    perform_enqueued_jobs(only: PushNotificationJob) do
      NotificationDeliveryService.announcement_published(announcement, push: true)
    end

    assert_includes announcement.notifications.pluck(:user_id), @csg_student.id
    refute announcement.notifications.exists?(user: @other_student)
    assert_includes pushed_user_ids, @csg_student.id
    refute_includes pushed_user_ids, @other_student.id
  ensure
    originals&.each { |provider, method| provider.define_singleton_method(:announcement_published, method) }
  end

  test "activated scheduled announcements use their scheduler's membership and keep disabled-school drafts scheduled" do
    due_at = 10.minutes.from_now
    published = Announcement.create!(school_id: @other.id, author: @other_admin, scheduled_by: @other_admin,
      title: "Scheduled", body: "Scoped update", audience: :global, status: :draft, scheduled_for: due_at)
    refused = Announcement.create!(school_id: @csg.id, author: @csg_admin, scheduled_by: @csg_admin,
      title: "Revoked scheduler", body: "Scoped update", audience: :global, status: :draft, scheduled_for: due_at)
    disabled = Announcement.create!(school_id: @other.id, author: @other_admin, scheduled_by: @other_admin,
      title: "Disabled school", body: "Scoped update", audience: :global, status: :draft, scheduled_for: 1.day.from_now)
    @csg.school_memberships.find_by!(user: @csg_admin).update!(state: :revoked)

    metrics = ScheduledAnnouncementPublisher.new.call(now: due_at + 1.minute)
    assert_equal [ 1, 1 ], metrics.values_at(:sent, :refused)
    assert published.reload.published?
    assert_in_delta due_at, published.scheduled_for, 0.001
    assert published.notifications.exists?(user: @other_student, school_id: @other.id)
    refute published.notifications.exists?(user: @csg_student)
    assert_nil refused.reload.scheduled_for
    assert refused.notifications.exists?(user: @csg_admin, school_id: @csg.id, notification_type: :system)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    assert_equal 0, ScheduledAnnouncementPublisher.new.call(now: 2.days.from_now)[:claimed]
    assert disabled.reload.scheduled?
  end

  test "intervention broadcast renders a source only for staff who can teach the cohort" do
    owner_context = SchoolContext.resolve(user: @csg_teacher, selector: "csg")
    intervention = SchoolContext::Request.set(context: owner_context) do
      Intervention.create!(enrollment: @csg_enrollment, owner: @csg_teacher, created_by: @csg_admin,
        trigger_type: :manual, next_follow_up_at: 1.day.from_now)
    end
    staff_context = SchoolContext.resolve(user: @csg_admin, selector: "csg")
    conversation = DirectConversation.find_or_create_for!(workspace: @csg_ws,
      users: [ @csg_admin, @csg_teacher, @csg_student ], context: staff_context)
    message = SchoolContext::Request.set(context: staff_context) do
      conversation.messages.create!(school_id: @csg.id, author: @csg_admin, source: intervention, body: "Follow up")
    end
    sources = {}
    original_broadcast = UserMessagesChannel.method(:broadcast_to_user)
    UserMessagesChannel.define_singleton_method(:broadcast_to_user) do |recipient, payload, school_id:|
      sources[[ recipient.id, school_id ]] = payload.dig(:message, :source)
    end

    SchoolContext::Request.set(context: staff_context) { MessageBroadcastService.created(message, raise_on_failure: true) }

    assert_equal intervention.id, sources.fetch([ @csg_admin.id, @csg.id ]).fetch(:id)
    assert_equal intervention.id, sources.fetch([ @csg_teacher.id, @csg.id ]).fetch(:id)
    assert_nil sources.fetch([ @csg_student.id, @csg.id ])
  ensure
    UserMessagesChannel.define_singleton_method(:broadcast_to_user, original_broadcast) if original_broadcast
  end

  test "legacy fanout retry skips a stored recipient enrolled only outside CSG" do
    announcement = Announcement.create!(school_id: @csg.id, author: @csg_admin, title: "CSG update", body: "Words", audience: :global, status: :published)
    snapshot = [ @csg_student.id, @other_student.id ].sort
    announcement.update_columns(fanout_requested_at: 10.minutes.ago, fanout_recipient_ids: snapshot)
    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    2.times { AnnouncementFanoutJob.perform_now(announcement.id) }

    assert_equal [ @csg_student.id ], announcement.notifications.pluck(:user_id)
    assert_equal snapshot.last, announcement.reload.fanout_cursor
    assert_empty announcement.fanout_recipient_ids
    assert_not_nil announcement.fanout_settled_at
  end

  test "legacy push retry skips foreign-only recipients already in the outbox and settles" do
    announcement = Announcement.create!(school_id: @csg.id, author: @csg_admin, title: "CSG update", body: "Words", audience: :global, status: :published)
    announcement.update_columns(push_requested_at: 10.minutes.ago)
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    notices = [ @csg_student, @other_student ].map do |recipient|
      announcement.notifications.create!(user: recipient, notification_type: :announcement, title: announcement.title, path: "/announcements/#{announcement.id}")
    end
    providers = [ WebPushNotificationService, ExpoPushNotificationService ]
    originals = providers.to_h { |provider| [ provider, provider.method(:announcement_published) ] }
    deliveries = []
    providers.each do |provider|
      provider.define_singleton_method(:announcement_published) do |_announcement, eligible|
        deliveries << [ provider, eligible.pluck(:user_id) ]
      end
    end

    2.times { PushNotificationJob.perform_now("Announcement", announcement.id, notices.map(&:id)) }

    assert_equal providers.map { |provider| [ provider, [ @csg_student.id ] ] }, deliveries
    assert_not_nil announcement.reload.push_settled_at
    assert_equal [ notices.first.id ], announcement.web_push_attempted_notification_ids
    assert_equal [ notices.first.id ], announcement.expo_push_attempted_notification_ids
    refute ScheduledAnnouncementPublisher.push_due(Time.current).exists?(announcement.id)
  ensure
    originals&.each { |provider, method| provider.define_singleton_method(:announcement_published, method) }
  end

  test "Chicago release history counts a lesson claimed after nine CDT" do
    @other.update!(time_zone: "America/Chicago")
    claimed_at = Time.utc(2027, 3, 14, 15, 15)
    local_date = Date.new(2027, 3, 14)
    mod = @other_curriculum.modules.create!(name: "DST releases", school_id: @other.id, schedule_days: "daily")
    lesson = mod.lessons.create!(title: "DST lesson", school_id: @other.id, curriculum_id: @other_curriculum.id, release_day: 0)
    ScheduledNotificationAttempt.create!(key: DailyUnlockNotifications.digest_key(@other_enrollment.id, local_date), created_at: claimed_at)
    ScheduledNotificationAttempt.create!(key: DailyUnlockNotifications.claim_key(@other_enrollment.id, lesson.id), created_at: claimed_at)

    travel_to claimed_at + 1.minute do
      get "/api/v1/cohorts/#{@other_cohort.id}/release_communications", headers: auth(@other_admin, "hafa-other")
      assert_response :ok
      attempted = json.dig("release_communications", "recent_deliveries").find { |entry| entry["date"] == local_date.iso8601 }
      assert_equal [ "attempted", 1, 1 ], attempted.values_at("status", "recipient_count", "lesson_claim_count")
    end
  end

  test "activated release history shows a refused sender as unavailable and omits shared skips" do
    travel_to(Date.tomorrow.in_time_zone(@other.time_zone).change(hour: 12))
    today = LearningCalendar.today(school_id: @other.id)
    mod = @other_curriculum.modules.create!(name: "Release window", school_id: @other.id, schedule_days: "daily")
    mod.lessons.create!(title: "Today's lesson", school_id: @other.id, curriculum_id: @other_curriculum.id,
      release_day: (today - @other_cohort.start_date).to_i)
    ModuleAssignment.find_or_create_by!(enrollment: @other_enrollment, curriculum_module: mod) { |assignment| assignment.unlocked = true }
    ScheduledTaskRun.create!(name: "daily_unlocks", last_school_date: today, last_attempted_at: Time.current, last_succeeded_at: Time.current)
    assert_nil SchoolBranding.for_school(@other).email_sender

    get "/api/v1/cohorts/#{@other_cohort.id}/release_communications", headers: auth(@other_admin, "hafa-other")
    assert_response :ok
    recent = json.dig("release_communications", "recent_deliveries")
    assert_equal [ "unavailable" ], recent.pluck("status")
    assert_nil recent.first["attempted_at"]
    assert_equal "Sender not configured for this school.", recent.first["note"]

    @other_cohort.update!(status: :completed)
    get "/api/v1/cohorts/#{@other_cohort.id}/release_communications", headers: auth(@other_admin, "hafa-other")
    assert_response :ok
    assert_empty json.dig("release_communications", "recent_deliveries")
    assert_equal "platform", json.dig("release_communications", "scheduler_health", "scope")
  end

  test "message authors with inactive school memberships render as students" do
    message = @csg_channel.messages.create!(school_id: @csg.id, author: @csg_teacher, body: "Earlier staff message")
    @csg.school_memberships.find_by!(user: @csg_teacher).update!(state: :revoked)
    payload = MessageJson.render(message, current_user: @csg_admin, school_id: @csg.id, school_roles: {})
    assert_equal "student", payload.dig(:author, :role)
  end

  test "lesson attachment and both source reads use the explicit school context" do
    mod = @other_curriculum.modules.create!(name: "Hafa module", school_id: @other.id)
    lesson = mod.lessons.create!(title: "Hafa lesson", school_id: @other.id, curriculum_id: @other_curriculum.id, release_day: 1)
    ModuleAssignment.find_or_create_by!(enrollment: @other_enrollment, curriculum_module: mod) { |assignment| assignment.unlocked = true }
    context = SchoolContext.resolve(user: @other_student, selector: "hafa-other")
    message = SchoolContext::Request.set(context: context) do
      @other_dm.messages.create!(school_id: @other.id, author: @other_student, source: lesson, body: "Hafa lesson question")
    end

    [ nil, SchoolContext.resolve(user: @csg_student, selector: "csg") ].each do |ambient|
      SchoolContext::Request.set(context: ambient) do
        assert MessageSource.attachable?(lesson, author: @other_student, conversation: @other_dm, context: context)

        preloaded = MessageSource.preload([ message ], viewer: @other_student, context: context)
        assert preloaded.lesson_access.fetch([ lesson.id, @other_cohort.id ])
        assert_equal lesson.id, MessageSource.json(message, viewer: @other_student, preloaded: preloaded, context: context).fetch(:id)
        assert_equal lesson.id, MessageSource.json(message, viewer: @other_student, context: context).fetch(:id)
      end
    end
  end

  private

  def make_user(name, role)
    User.create!(clerk_id: "comm-#{name}", email: "comm-#{name}@example.test", first_name: name, last_name: "User", role: role)
  end

  def auth(user, slug = nil)
    headers = { "Authorization" => "Bearer #{user.clerk_id}" }
    headers["X-School-Slug"] = slug if slug
    headers
  end

  def accept_policy!(user, school)
    version = SchoolCommunityPolicy.find_by(school_id: school.id)&.version || CommunityPolicy::VERSION
    CommunityPolicyAcceptance.find_or_create_by!(school_id: school.id, user_id: user.id, version: version) do |row|
      row.accepted_at = Time.current
    end
  end

  def json
    JSON.parse(response.body)
  end

  def m4a_bytes(duration_seconds:)
    timescale = 1_000
    payload = [ 0, 0, 0, 0, 0, 0, timescale, (duration_seconds * timescale).round ].pack("C4N4")
    mp4_box("ftyp", "M4A \0\0\0\0M4A isom") + mp4_box("moov", mp4_box("mvhd", payload))
  end

  def mp4_box(type, payload)
    [ payload.bytesize + 8, type ].pack("Na4") + payload.b
  end

  def with_fake_s3
    orig_configured = S3Service.method(:configured?)
    orig_post = S3Service.method(:generate_presigned_post)
    orig_meta = S3Service.method(:object_metadata)
    orig_url = S3Service.method(:generate_presigned_url)

    fake_post = Struct.new(:url, :fields).new("https://s3.example.test/upload", { "key" => "ok" })
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:generate_presigned_post) { |*_a, **_kw| fake_post }
    S3Service.define_singleton_method(:object_metadata) { |_key| { content_type: "image/png", content_length: 120 } }
    S3Service.define_singleton_method(:generate_presigned_url) { |key, **_kw| "https://s3.example.test/#{key}" }
    yield
  ensure
    S3Service.define_singleton_method(:configured?, orig_configured)
    S3Service.define_singleton_method(:generate_presigned_post, orig_post)
    S3Service.define_singleton_method(:object_metadata, orig_meta)
    S3Service.define_singleton_method(:generate_presigned_url, orig_url)
  end
end
