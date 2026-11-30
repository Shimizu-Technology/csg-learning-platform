require "test_helper"

class SchoolNotificationPayloadLegacyParityTest < ActiveSupport::TestCase
  test "flag-off web push, Expo and email payload bytes match the CSG baseline" do
    keys = %w[ACTIVE_SCHOOL_SLUGS RESEND_API_KEY RESEND_FROM_EMAIL PUBLIC_FRONTEND_URL]
    env = ENV.to_h.slice(*keys)
    ENV.update("ACTIVE_SCHOOL_SLUGS" => "", "RESEND_API_KEY" => "re_test", "RESEND_FROM_EMAIL" => "CSG <notify@example.test>",
      "PUBLIC_FRONTEND_URL" => "https://learn.example.test")
    user = User.create!(id: 381_171, clerk_id: "notification-parity", email: "recipient@example.test", first_name: "Remy")
    user.mobile_push_tokens.create!(token: "ExpoPushToken[notification-parity]", platform: "ios", last_seen_at: Time.current)
    user.push_subscriptions.create!(endpoint: "https://push.example.test/notification-parity", p256dh: "public", auth: "mock")
    record = Curriculum.create!(id: 381_172, name: "Parity course")
    notice = user.notifications.create!(notifiable: record, notification_type: :system, title: "Meeting moved",
      body: "Monday at 3 PM", path: "/meetings?cohort_id=2&booking_id=7&week=3")

    payloads = {}
    original_send = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) { |payload| payloads["email"] = payload.to_json; { id: "mock" } }
    original_batches = ExpoPushNotificationService.instance_method(:deliver_batches)
    ExpoPushNotificationService.define_method(:deliver_batches) do |batches|
      payloads["expo"] = batches.flatten(1).map { |_, payload, _| payload }.to_json
      []
    end
    web = WebPushNotificationService.new
    web.define_singleton_method(:deliver) { |_, payload| payloads["web"] = payload }

    assert NotificationEmailService.send_learner_nudge(user: user, cohort: Struct.new(:name, :school_id).new("Parity cohort", nil),
      title: "Meeting moved", body: "Monday at 3 PM", path: notice.path, essential: false)
    assert ExpoPushNotificationService.system_notice(record, [ notice ])
    web.system_notice(record, [ notice ])

    # Captured using the three delivery services from 6079491c.
    assert_equal JSON.parse(File.read(Rails.root.join("test/fixtures/school_notification_payload_legacy.json"))), payloads
  ensure
    keys&.each { |key| ENV[key] = env[key] }
    Resend::Emails.define_singleton_method(:send, original_send) if original_send
    ExpoPushNotificationService.define_method(:deliver_batches, original_batches) if original_batches
  end
end
