require "test_helper"

class ChannelsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  def setup
    @curriculum = Curriculum.create!(name: "Bootcamp 2026")
    @cohort = Cohort.create!(curriculum: @curriculum, name: "Cohort 3", start_date: Date.current, status: :active)
    @other_cohort = Cohort.create!(curriculum: @curriculum, name: "Cohort 4", start_date: Date.current, status: :active)
    @channel = @cohort.channels.find_by!(name: "Class Chat")

    @student = User.create!(clerk_id: "clerk_student", email: "student@example.com", first_name: "Student", last_name: "One", role: :student)
    @other_student = User.create!(clerk_id: "clerk_other", email: "other@example.com", first_name: "Student", last_name: "Two", role: :student)
    @admin = User.create!(clerk_id: "clerk_admin", email: "admin@example.com", first_name: "Admin", last_name: "User", role: :admin)

    [ @student, @other_student, @admin ].each do |user|
      user.update!(community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    end

    Enrollment.create!(user: @student, cohort: @cohort, status: :active)
    Enrollment.create!(user: @other_student, cohort: @other_cohort, status: :active)
  end

  test "cohort creation creates default class chat channel" do
    assert_equal "Class Chat", @channel.name
    assert @channel.cohort?
    assert @channel.active?
  end

  test "student only sees channels for enrolled cohorts" do
    as_user(@student) do
      get "/api/v1/channels", headers: auth_headers
    end

    assert_response :success
    channels = JSON.parse(response.body).fetch("channels")
    assert_equal [ @channel.id ], channels.map { |channel| channel.fetch("id") }
    assert_not channels.sole.key?("can_post")
    assert_not channels.sole.key?("post_disabled_reason")

    as_user(@student) do
      get "/api/v1/channels/#{@channel.id}", headers: auth_headers
    end

    assert_response :success
    channel_payload = JSON.parse(response.body).fetch("channel")
    assert_not channel_payload.key?("can_post")
    assert_not channel_payload.key?("post_disabled_reason")
  end

  test "self paced learners cannot list or open class channels" do
    @cohort.update!(course_delivery: "self_paced")
    as_user(@student) { get "/api/v1/channels", headers: auth_headers }
    assert_response :success
    assert_empty JSON.parse(response.body).fetch("channels")
    as_user(@student) { get "/api/v1/channels/#{@channel.id}", headers: auth_headers }
    assert_response :forbidden
    as_user(@student) { get "/api/v1/cohorts/accessible", headers: auth_headers }
    assert_response :success
    assert_equal false, JSON.parse(response.body).dig("cohorts", 0, "capabilities", "live_support")
  end

  test "student sees a community channel without a cohort" do
    workspace = Workspace.create!(name: "CSG Community", slug: "csg-community-test", workspace_type: :community)
    workspace.workspace_memberships.create!(user: @student)
    community_channel = workspace.channels.create!(name: "General", visibility: :cohort, status: :active, position: 0)

    as_user(@student) { get "/api/v1/channels", headers: auth_headers }

    assert_response :success
    assert_includes JSON.parse(response.body).fetch("channels").pluck("id"), community_channel.id
  end

  test "flag-off channel JSON is byte-identical after stamping CSG ownership" do
    school = School.create!(id: School::CSG_ID, name: "Code School of Guam", slug: "csg", time_zone: "UTC")
    workspace = Workspace.create!(name: "Parity community", slug: "parity-community", workspace_type: :community)

    as_user(@admin) do
      post "/api/v1/channels", params: { workspace_id: workspace.id, name: "Parity channel" },
        headers: auth_headers, as: :json
      assert_response :created
      channel_id = response.parsed_body.dig("channel", "id")
      assert_nil Channel.find(channel_id).school_id

      get "/api/v1/channels/#{channel_id}", headers: auth_headers
      assert_response :ok
      legacy_body = response.body

      Workspace.transaction(requires_new: true) do
        connection = ActiveRecord::Base.connection
        connection.execute("SET CONSTRAINTS fk_channels_legacy_workspace DEFERRED")
        Workspace.where(id: workspace.id).update_all(school_id: school.id)
        Channel.where(id: channel_id).update_all(school_id: school.id)
        connection.execute("SET CONSTRAINTS fk_channels_legacy_workspace IMMEDIATE")
      end

      get "/api/v1/channels/#{channel_id}", headers: auth_headers
      assert_response :ok
      assert_equal legacy_body, response.body
    end
  end

  test "flag-off channel update and archive responses match for legacy and stamped ownership" do
    school = School.create!(id: School::CSG_ID, name: "Code School of Guam", slug: "csg", time_zone: "UTC")
    workspace = Workspace.create!(name: "Write parity", slug: "write-parity", workspace_type: :community)
    channel = workspace.channels.create!(name: "Write parity")

    as_user(@admin) do
      freeze_time do
        legacy_bodies = nil
        Channel.transaction(requires_new: true) do
          legacy_bodies = update_and_archive_for_parity(channel, school_id: nil)
          raise ActiveRecord::Rollback
        end

        connection = ActiveRecord::Base.connection
        connection.execute("SET CONSTRAINTS fk_channels_legacy_workspace DEFERRED")
        Workspace.where(id: workspace.id).update_all(school_id: school.id)
        Channel.where(id: channel.id).update_all(school_id: school.id)
        connection.execute("SET CONSTRAINTS fk_channels_legacy_workspace IMMEDIATE")
        assert_equal legacy_bodies, update_and_archive_for_parity(channel, school_id: school.id)
      end
    end
  end

  test "unenrolled student cannot read channel" do
    as_user(@other_student) do
      get "/api/v1/channels/#{@channel.id}", headers: auth_headers
    end

    assert_response :forbidden
  end

  test "student posts message and creates notification for classmates and staff" do
    second_student = User.create!(clerk_id: "clerk_second", email: "second@example.com", role: :student)
    Enrollment.create!(user: second_student, cohort: @cohort, status: :active)

    assert_enqueued_with(job: PushNotificationJob) do
      as_user(@student) do
        post "/api/v1/channels/#{@channel.id}/messages",
          params: { body: "Can someone share the Zoom link?" },
          headers: auth_headers,
          as: :json
      end
    end

    assert_response :created
    message = Message.last
    assert_equal @student, message.author
    assert_equal "Can someone share the Zoom link?", message.body
    assert_equal 0, @student.notifications.message.count
    assert_equal 1, second_student.notifications.message.unread.count
    assert_equal 1, @admin.notifications.message.unread.count
  end

  test "student post persists mention user ids" do
    second_student = User.create!(clerk_id: "clerk_mention_second", email: "mention-second@example.com", first_name: "Second", last_name: "Student", role: :student)
    Enrollment.create!(user: second_student, cohort: @cohort, status: :active)

    as_user(@student) do
      post "/api/v1/channels/#{@channel.id}/messages",
        params: { body: "@Second Student can you help?", mention_user_ids: [ second_student.id ] },
        headers: auth_headers,
        as: :json
    end

    assert_response :created
    body = JSON.parse(response.body)
    assert_equal [ second_student.id ], body.dig("message", "mention_user_ids")
    assert_equal [ second_student.id ], Message.last.mention_user_ids
  end

  test "mark read clears channel message notifications only" do
    message = Message.create!(channel: @channel, author: @admin, body: "Welcome to chat")
    NotificationDeliveryService.message_created(message)

    as_user(@student) do
      patch "/api/v1/channels/#{@channel.id}/read", headers: auth_headers
    end

    assert_response :success
    assert_equal 0, @student.notifications.message.unread.count
    state = @student.channel_read_states.find_by!(channel: @channel)
    assert_equal message, state.last_read_message
  end

  test "mark read through a message leaves newer messages unread and never moves backward" do
    older = Message.create!(channel: @channel, author: @admin, body: "Older", created_at: 2.minutes.ago)
    newer = Message.create!(channel: @channel, author: @admin, body: "Newer", created_at: 1.minute.ago)
    [ older, newer ].each { |message| NotificationDeliveryService.message_created(message) }

    as_user(@student) do
      patch "/api/v1/channels/#{@channel.id}/read", params: { message_id: older.id }, headers: auth_headers, as: :json
    end

    assert_response :success
    assert_equal 1, JSON.parse(response.body).dig("channel", "unread_count")
    assert_equal older, @student.channel_read_states.find_by!(channel: @channel).last_read_message
    assert_equal [ newer.id ], @student.notifications.message.unread.pluck(:notifiable_id)

    as_user(@student) do
      patch "/api/v1/channels/#{@channel.id}/read", params: { message_id: newer.id }, headers: auth_headers, as: :json
      patch "/api/v1/channels/#{@channel.id}/read", params: { message_id: older.id }, headers: auth_headers, as: :json
    end

    assert_response :success
    assert_equal newer, @student.channel_read_states.find_by!(channel: @channel).reload.last_read_message
    assert_equal 0, @student.notifications.message.unread.count
  end

  test "mark read rejects messages outside the visible channel" do
    foreign = Message.create!(channel: @other_cohort.channels.find_by!(name: "Class Chat"), author: @admin, body: "Foreign")

    as_user(@student) do
      patch "/api/v1/channels/#{@channel.id}/read", params: { message_id: foreign.id }, headers: auth_headers, as: :json
    end

    assert_response :unprocessable_entity
    assert_nil @student.channel_read_states.find_by(channel: @channel)
  end

  test "mark read through one of two messages with the same timestamp leaves the other unread" do
    timestamp = 1.minute.ago
    older = Message.create!(channel: @channel, author: @admin, body: "First", created_at: timestamp)
    newer = Message.create!(channel: @channel, author: @admin, body: "Second", created_at: timestamp)
    [ older, newer ].each { |message| NotificationDeliveryService.message_created(message) }

    as_user(@student) do
      patch "/api/v1/channels/#{@channel.id}/read", params: { message_id: older.id }, headers: auth_headers, as: :json
    end

    assert_response :success
    assert_equal 1, JSON.parse(response.body).dig("channel", "unread_count")
    assert_equal [ newer.id ], @student.notifications.message.unread.pluck(:notifiable_id)
  end

  test "mark read clears notifications for removed messages even when the cursor has not advanced" do
    removed = Message.create!(channel: @channel, author: @admin, body: "Removed", created_at: 2.minutes.ago)
    latest = Message.create!(channel: @channel, author: @admin, body: "Current", created_at: 1.minute.ago)
    [ removed, latest ].each { |message| NotificationDeliveryService.message_created(message) }
    removed.update!(deleted_at: Time.current)

    as_user(@student) do
      patch "/api/v1/channels/#{@channel.id}/read", params: { message_id: latest.id }, headers: auth_headers, as: :json
    end
    assert_empty @student.notifications.message.unread

    @student.notifications.message.find_by!(notifiable_id: removed.id).update!(read_at: nil)
    as_user(@student) do
      patch "/api/v1/channels/#{@channel.id}/read", params: { message_id: latest.id }, headers: auth_headers, as: :json
    end
    assert_empty @student.notifications.message.unread
  end

  test "student cannot post to staff-only channel" do
    staff_channel = @cohort.channels.create!(name: "Staff Room", visibility: :staff_only)

    as_user(@student) do
      post "/api/v1/channels/#{staff_channel.id}/messages",
        params: { body: "Hello?" },
        headers: auth_headers,
        as: :json
    end

    assert_response :forbidden
  end

  test "staff cannot post to archived channel" do
    @channel.update!(status: :archived)

    as_user(@admin) do
      post "/api/v1/channels/#{@channel.id}/messages",
        params: { body: "Is this still open?" },
        headers: auth_headers,
        as: :json
    end

    assert_response :forbidden
  end

  test "student cannot edit or delete messages after losing channel access" do
    message = Message.create!(channel: @channel, author: @student, body: "Before access changed")
    @student.enrollments.find_by!(cohort: @cohort).update!(status: :dropped)

    as_user(@student) do
      patch "/api/v1/messages/#{message.id}",
        params: { body: "After access changed" },
        headers: auth_headers,
        as: :json
    end

    assert_response :forbidden
    assert_equal "Before access changed", message.reload.body

    as_user(@student) do
      delete "/api/v1/messages/#{message.id}", headers: auth_headers
    end

    assert_response :forbidden
    assert_nil message.reload.deleted_at
  end

  test "cable token is short lived and single use" do
    as_user(@student) do
      post "/api/v1/cable_token", headers: auth_headers
    end

    assert_response :success
    body = JSON.parse(response.body)
    assert body.fetch("token").present?
    assert_equal CableToken::EXPIRES_IN.to_i, body.fetch("expires_in")

    assert_equal @student, CableToken.consume(body.fetch("token"))
    assert_nil CableToken.consume(body.fetch("token"))
  end

  test "expired cable tokens are rejected" do
    as_user(@student) do
      post "/api/v1/cable_token", headers: auth_headers
    end

    assert_response :success
    body = JSON.parse(response.body)

    travel 2.minutes do
      assert_nil CableToken.consume(body.fetch("token"))
    end
  end

  test "contract covers populated block list, policy, attachment signing and unpin" do
    UserBlock.create!(blocker: @student, blocked_user: @other_student)
    as_user(@student) do
      get "/api/v1/user_blocks", headers: auth_headers
      assert_response :ok
      assert_equal @other_student.id, response.parsed_body.fetch("blocked_users").first.fetch("id")
      get "/api/v1/community_policy", headers: auth_headers
      assert_response :ok
      assert response.parsed_body.fetch("community_policy").fetch("accepted")
    end
    message = Message.create!(channel: @channel, author: @admin, body: "Pinned contract", pinned_at: Time.current, pinned_by: @admin)
    as_user(@admin) do
      delete "/api/v1/messages/#{message.id}/pin", headers: auth_headers
      assert_response :ok
      assert_nil response.parsed_body.fetch("message").fetch("pinned_at")
    end
    original_configured = S3Service.method(:configured?)
    original_post = S3Service.method(:generate_presigned_post)
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:generate_presigned_post) do |*, **|
      Struct.new(:url, :fields).new("https://uploads.example.test", { "key" => "synthetic", "policy" => "synthetic" })
    end
    as_user(@student) do
      post "/api/v1/message_attachments/presign", params: { channel_id: @channel.id, filename: "synthetic.txt", content_type: "text/plain" }, headers: auth_headers, as: :json
      assert_response :ok
      assert_equal "synthetic", response.parsed_body.fetch("fields").fetch("policy")
    end
  ensure
    S3Service.define_singleton_method(:configured?, original_configured) if original_configured
    S3Service.define_singleton_method(:generate_presigned_post, original_post) if original_post
  end

  test "direct message acknowledges pending committed delivery" do
    conversation = DirectConversation.find_or_create_for!(workspace: @cohort.workspace, users: [ @student, @admin ])
    original_delivery = NotificationDeliveryService.method(:message_created)
    NotificationDeliveryService.define_singleton_method(:message_created) { |*, **| raise "synthetic delivery failure" }
    as_user(@student) do
      post "/api/v1/direct_conversations/#{conversation.id}/messages", params: { body: "Pending contract" }, headers: auth_headers, as: :json
      assert_response :accepted
      assert response.parsed_body.fetch("delivery_pending")
      assert_equal "Pending contract", response.parsed_body.fetch("message").fetch("body")
    end
  ensure
    NotificationDeliveryService.define_singleton_method(:message_created, original_delivery) if original_delivery
  end

  private

  def update_and_archive_for_parity(channel, school_id:)
    patch "/api/v1/channels/#{channel.id}", params: { description: "Updated" }, headers: auth_headers, as: :json
    assert_response :ok
    updated_body = response.body
    assert_equal "Updated", channel.reload.description
    school_id ? assert_equal(school_id, channel.school_id) : assert_nil(channel.school_id)

    delete "/api/v1/channels/#{channel.id}", headers: auth_headers
    assert_response :ok
    assert channel.reload.archived?
    school_id ? assert_equal(school_id, channel.school_id) : assert_nil(channel.school_id)
    [ updated_body, response.body ]
  end


  def auth_headers
    { "Authorization" => "Bearer test_token" }
  end

  def as_user(user)
    payload = {
      "sub" => user.clerk_id,
      "email" => user.email,
      "first_name" => user.first_name,
      "last_name" => user.last_name
    }

    original_verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original_verify)
  end
end
