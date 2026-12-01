require "test_helper"
require "base64"
require "openssl"

class ResendMailWebhookTest < ActionDispatch::IntegrationTest
  KEY = "test signing key".freeze
  PATH = "/api/v1/webhooks/resend".freeze

  setup do
    @previous_secret = ENV["RESEND_WEBHOOK_SECRET"]
    ENV["RESEND_WEBHOOK_SECRET"] = "whsec_#{Base64.strict_encode64(KEY)}"
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: "Code School of Guam", time_zone: "UTC")
    @school = School.create!(id: 91, slug: "test-mail-ops", name: "Mail Ops", time_zone: "UTC")
  end

  teardown { ENV["RESEND_WEBHOOK_SECRET"] = @previous_secret }

  test "signed hard bounce is isolated by accepted delivery and recipient, even if it arrives first" do
    body = payload(kind: "email.bounced", bounce: "Permanent")
    post PATH, params: body, headers: signed(body)
    assert_response :no_content

    SchoolMailDelivery.record_acceptance(@school.id, " Student@EXAMPLE.test ", "email_test")
    SchoolMailDelivery.record_acceptance(@csg.id, "student@example.test", "other_email")
    assert SchoolMailDelivery.suppressed?(@school.id, "student@example.test")
    refute SchoolMailDelivery.suppressed?(@csg.id, "student@example.test")
    refute SchoolMailDelivery.suppressed?(@school.id, "other@example.test")

    post PATH, params: body, headers: signed(body)
    assert_response :conflict
    assert_equal 1, ResendMailEvent.count
  end

  test "unsigned, tampered and stale requests are rejected" do
    body = payload(kind: "email.complained")
    post PATH, params: body, headers: { "Content-Type" => "application/json" }
    assert_response :unauthorized
    post PATH, params: "#{body} ", headers: signed(body)
    assert_response :unauthorized
    post PATH, params: body, headers: signed(body, timestamp: 6.minutes.ago.to_i)
    assert_response :unauthorized
    assert_equal 0, ResendMailEvent.count
  end

  test "soft bounces are recorded while complaints suppress" do
    SchoolMailDelivery.record_acceptance(@school.id, "student@example.test", "email_test")
    bounced = payload(kind: "email.bounced", bounce: "Transient")
    post PATH, params: bounced, headers: signed(bounced)
    assert_response :no_content
    assert ResendMailEvent.exists?(kind: "email.bounced", suppress: false)
    refute SchoolMailDelivery.suppressed?(@school.id, "student@example.test")

    complained = payload(kind: "email.complained")
    post PATH, params: complained, headers: signed(complained, id: "msg_complaint")
    assert_response :no_content
    assert SchoolMailDelivery.suppressed?(@school.id, "student@example.test")
  end

  private

  def payload(kind:, bounce: nil)
    { type: kind, data: { email_id: "email_test", to: [ "student@example.test" ],
                         bounce: { type: bounce }, tags: { school_id: @csg.id } } }.to_json
  end

  def signed(body, id: "msg_bounce", timestamp: Time.now.to_i)
    digest = OpenSSL::HMAC.digest("SHA256", KEY, "#{id}.#{timestamp}.#{body}")
    { "Content-Type" => "application/json", "svix-id" => id, "svix-timestamp" => timestamp.to_s,
      "svix-signature" => "v1,#{Base64.strict_encode64(digest)}" }
  end
end
