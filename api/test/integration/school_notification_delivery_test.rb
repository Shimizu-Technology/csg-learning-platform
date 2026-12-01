require "test_helper"
require "webmock"
require "minitest/mock"

class SchoolNotificationDeliveryTest < ActionDispatch::IntegrationTest
  include WebMock::API
  setup do
    @env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "RESEND_API_KEY", "RESEND_FROM_EMAIL", "PUBLIC_FRONTEND_URL")
    ENV.update("ACTIVE_SCHOOL_SLUGS" => "csg,actualize", "RESEND_API_KEY" => "re_test",
      "RESEND_FROM_EMAIL" => SchoolBranding::SCHOOL_FROM_MAILBOX, "PUBLIC_FRONTEND_URL" => "https://learn.example.test")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      { "sub" => token, "email" => User.find_by!(clerk_id: token).email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago",
      accent_color: "#0f766e", logo_url: "https://actualize.example.test/logo.png",
      support_email: "support@actualize.example.test", email_sender_name: "Actualize Class")
    @dual = account("notif-dual", @csg, @actualize)
    @single = account("notif-single", @actualize)
    @csg_staff = account("notif-csg", @csg)
    @message = message_for(@actualize, @single, @dual)
  end

  teardown do
    %w[ACTIVE_SCHOOL_SLUGS RESEND_API_KEY RESEND_FROM_EMAIL PUBLIC_FRONTEND_URL].each { |key| ENV[key] = @env[key] }
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "actual event school supplies branding, links and multi-school prefixes" do
    requests = []
    original_send = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) { |params, options: {}| requests << params; { id: "mock-send" } }

    assert NotificationEmailService.send_message_mention(user: @dual, message: @message)
    assert NotificationEmailService.send_message_mention(user: @single, message: @message)
    assert_equal "[Actualize] notif-single Staff mentioned you - Actualize", requests[0][:subject]
    assert_equal "notif-single Staff mentioned you - Actualize", requests[1][:subject]
    requests.each do |payload|
      assert_equal @actualize.support_email, payload.fetch(:reply_to)
      assert_equal '"Actualize Class" <noreply@shimizu-technology.com>', payload[:from]
      assert_includes payload[:html], "school_slug=actualize"
      assert_includes payload[:html], @actualize.logo_url
      assert_includes payload[:html], @actualize.support_email
      assert_includes payload[:html], School.action_color(@actualize.accent_color)
    end

    [ @dual, @single ].each do |recipient|
      notice = notification_for(@message, recipient)
      payload = notice.push_school_fields({ title: "New message", body: "Hello", data: { path: "/updates" } }, native: true)
      assert_equal recipient == @dual ? "[Actualize] New message" : "New message", payload[:title]
      assert_equal recipient == @dual ? "Hello" : "Actualize · Hello", payload[:body]
      assert_equal "actualize", payload.dig(:data, :school_slug)
      assert_equal @actualize.logo_url, notice.push_school_fields({ title: "New message" })[:icon]
    end
  ensure
    Resend::Emails.define_singleton_method(:send, original_send) if original_send
  end

  test "a complaint skips Actualize mail but leaves CSG mail and notification records available" do
    WebMock.enable!
    previous_api_key = Resend.api_key
    Resend.api_key = "re_test"
    SchoolMailDelivery.record_acceptance(@actualize.id, @dual.email, "actualize-accepted")
    ResendMailEvent.create!(webhook_id: "complaint", provider_id: "actualize-accepted",
      recipient_digest: SchoolMailDelivery.recipient_digest(@dual.email), kind: "email.complained", suppress: true)
    csg_message = message_for(@csg, @csg_staff, @dual)
    csg_notice = notification_for(csg_message, @dual)
    actualize_notice = notification_for(@message, @dual)
    accepted = stub_request(:post, "https://api.resend.com/emails").with { |request|
      JSON.parse(request.body).then { |payload| payload["to"] == @dual.email && !payload.key?("reply_to") }
    }.to_return(status: 200, body: '{"id":"csg-accepted"}', headers: { "Content-Type" => "application/json" })

    refute NotificationEmailService.send_message_notification(user: @dual, message: @message, notification: actualize_notice)
    SchoolMailDelivery.stub(:record_acceptance, ->(*) { raise ActiveRecord::ConnectionNotEstablished }) do
      assert NotificationEmailService.send_message_notification(user: @dual, message: csg_message, notification: csg_notice)
    end
    assert_requested accepted, times: 1
    assert actualize_notice.reload.persisted?
  ensure
    Resend.api_key = previous_api_key
    WebMock.reset!
    WebMock.disable!
  end

  test "inbox JSON and school choices keep pending counts and destinations school-scoped" do
    csg_message = message_for(@csg, @csg_staff, @dual)
    notification_for(csg_message, @dual, type: :direct_message)
    notice = notification_for(@message, @dual, type: :direct_message)
    course = Curriculum.create!(school_id: @actualize.id, name: "Actualize course")
    @dual.notifications.create!(school_id: @actualize.id, notifiable: course, notification_type: :system,
      title: "Course notice", path: "/dashboard")

    get "/api/v1/notifications", headers: auth(@dual, "actualize")
    assert_response :ok
    assert_equal [ "actualize", "actualize" ], response.parsed_body.fetch("notifications").pluck("school_slug")
    assert_equal "[#{SchoolBrand.current.short_name}] New message", notification_for(csg_message, @dual).push_school_fields({ title: "New message" })[:title]

    get "/api/v1/my_schools", headers: auth(@dual)
    assert_response :ok
    schools = response.parsed_body.fetch("schools").index_by { |school| school.fetch("slug") }
    assert_equal [ 0, 1 ], schools.fetch("csg").values_at("unread_notification_count", "unread_dm_count")
    assert_equal [ 1, 1 ], schools.fetch("actualize").values_at("unread_notification_count", "unread_dm_count")

    UserBlock.create!(blocker: @dual, blocked_user: @csg_staff)
    notice.mark_read!
    @message.direct_conversation.direct_conversation_members.find_by!(user: @dual).update!(
      last_read_at: @message.created_at, last_read_message_id: @message.id
    )
    get "/api/v1/my_schools", headers: auth(@dual)
    schools = response.parsed_body.fetch("schools").index_by { |school| school.fetch("slug") }
    assert_equal [ 0, 0 ], schools.fetch("csg").values_at("unread_notification_count", "unread_dm_count")
    assert_equal [ 1, 0 ], schools.fetch("actualize").values_at("unread_notification_count", "unread_dm_count")
    get "/api/v1/my_schools", headers: auth(@single)
    assert_response :ok
    refute response.parsed_body.fetch("schools").first.key?("unread_dm_count")
  end

  private

  def account(id, *schools)
    user = User.create!(clerk_id: id, email: "#{id}@example.test", first_name: id, last_name: "Staff", role: :admin,
      community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    user.clerk_identities.create!(issuer: "https://test.clerk.invalid", clerk_user_id: id, last_seen_at: Time.current)
    schools.each { |school| school.school_memberships.create!(user: user, role: :admin, state: :active) }
    user
  end

  def auth(user, slug = nil)
    { "Authorization" => "Bearer #{user.clerk_id}" }.tap { |headers| headers["X-School-Slug"] = slug if slug }
  end

  def message_for(school, author, recipient)
    workspace = Workspace.create!(name: school.name, slug: "#{school.slug}-notification-test", school_id: school.id, workspace_type: :community)
    [ author, recipient ].each do |user|
      workspace.workspace_memberships.create!(user: user, role: :manager, school_id: school.id)
    end
    dm = DirectConversation.find_or_create_for!(workspace: workspace, users: [ author, recipient ])
    dm.messages.create!(author: author, body: "Hello", school_id: school.id)
  end

  def notification_for(message, recipient, type: :direct_message)
    recipient.notifications.find_or_create_by!(notifiable: message, notification_type: type, school_id: message.school_id) do |notice|
      notice.assign_attributes(actor: message.author, title: "New message", path: "/messages/dm/#{message.direct_conversation_id}")
    end
  end
end
