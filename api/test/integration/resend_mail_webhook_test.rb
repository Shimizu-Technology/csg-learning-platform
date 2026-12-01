require "test_helper"
require "base64"
require "openssl"
require "minitest/mock"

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
    assert_response :no_content
    assert_equal 1, ResendMailEvent.count
  end

  test "signed complaints over the rate trip an active school's send hold, once" do
    previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,test-mail-ops"
    60.times { |index| SchoolMailDelivery.record_acceptance(@school.id, "student@example.test", "complaint_#{index}") }
    3.times do |index|
      body = payload(kind: "email.complained", provider_id: "complaint_#{index}")
      post PATH, params: body, headers: signed(body, id: "msg_complaint_#{index}")
      assert_response :no_content
      assert_equal index == 2, SchoolSendHold.active_for(@school.id).present?
    end
    assert_equal "complaint_rate", SchoolSendHold.active_for(@school.id).reason
    assert_nil SchoolSendHold.active_for(@csg.id)

    body = payload(kind: "email.complained", provider_id: "complaint_3")
    post PATH, params: body, headers: signed(body, id: "msg_complaint_3")
    assert_response :no_content
    assert_equal 1, SchoolSendHold.where(school_id: @school.id).count
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
  end

  test "a failed reputation check still acknowledges the stored event, and the tick retries it" do
    previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,test-mail-ops"
    60.times { |index| SchoolMailDelivery.record_acceptance(@school.id, "student@example.test", "retry_#{index}") }
    3.times do |index|
      body = payload(kind: "email.complained", provider_id: "retry_#{index}")
      SendBudget.stub(:evaluate_mail_reputation, ->(*, **) { raise ActiveRecord::ConnectionNotEstablished }) do
        post PATH, params: body, headers: signed(body, id: "msg_retry_#{index}")
      end
      assert_response :no_content
    end
    assert_equal 3, ResendMailEvent.where(reputation_checked_at: nil).count
    assert_nil SchoolSendHold.active_for(@school.id)

    run_mail_recovery
    assert_equal "complaint_rate", SchoolSendHold.active_for(@school.id).reason
    assert_equal 0, ResendMailEvent.where(reputation_checked_at: nil).count
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
  end

  test "complaints that arrive before their accepted send are evaluated after acceptance recovery" do
    previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,test-mail-ops"
    57.times { |index| SchoolMailDelivery.record_acceptance(@school.id, "student@example.test", "early_ok_#{index}") }
    3.times do |index|
      body = payload(kind: "email.complained", provider_id: "early_#{index}")
      post PATH, params: body, headers: signed(body, id: "msg_early_#{index}")
      assert_response :no_content
      PendingSchoolMailAcceptance.enqueue!(@school.id, "student@example.test", "early_#{index}")
    end
    foreign = payload(kind: "email.complained", provider_id: "other_app_send")
    post PATH, params: foreign, headers: signed(foreign, id: "msg_other_app")
    assert_equal 4, ResendMailEvent.where(reputation_checked_at: nil).count
    assert_nil SchoolSendHold.active_for(@school.id)

    run_mail_recovery
    assert_equal "complaint_rate", SchoolSendHold.active_for(@school.id).reason
    assert_equal [ "other_app_send" ], ResendMailEvent.where(reputation_checked_at: nil).pluck(:provider_id),
      "an event with no send of ours waits until it can no longer count"
    run_mail_recovery(now: 8.days.from_now)
    assert_equal 0, ResendMailEvent.where(reputation_checked_at: nil).count
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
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

  test "throttled requests stop before rewinding or reading the body" do
    previous = ENV["RATE_LIMIT_PUBLIC_BUCKETS"]
    ENV["RATE_LIMIT_PUBLIC_BUCKETS"] = "on"
    ip = "198.51.100.77"
    policy = ApiRateLimits::PUBLIC.fetch(:resend_webhooks)
    ApiRateLimits::STORE.write("rate-limit:public-api:resend_webhooks:#{ip}", policy.fetch(:to),
      expires_in: policy.fetch(:within))
    input = StringIO.new("ignored")
    input.define_singleton_method(:read) { |*| raise "throttled request read the body" }
    input.define_singleton_method(:rewind) { raise "throttled request touched the body" }
    env = Rack::MockRequest.env_for(PATH, method: "POST").merge("REMOTE_ADDR" => ip, "rack.input" => input)

    assert_equal [ 429, { "retry-after" => "60" }, [] ], ResendMailWebhookEndpoint.new.call(env)
  ensure
    ENV["RATE_LIMIT_PUBLIC_BUCKETS"] = previous
  end

  test "a consumed body is rewound and a failed write can be retried" do
    body = payload(kind: "email.complained")
    input = StringIO.new(body)
    input.read
    env = Rack::MockRequest.env_for(PATH, method: "POST").merge("rack.input" => input)
    signed(body).each { |header, value| env["HTTP_#{header.upcase.tr('-', '_')}"] = value }
    endpoint = ResendMailWebhookEndpoint.new

    ResendMailEvent.stub(:insert_all, ->(*) { raise ActiveRecord::ConnectionNotEstablished }) do
      assert_equal 503, endpoint.call(env).first
    end
    assert_equal 204, endpoint.call(env).first
    assert_equal 1, ResendMailEvent.count
  end

  test "audited reversal affects current events for just one school and address" do
    address = "student@example.test"
    SchoolMailDelivery.record_acceptance(@school.id, address, "email_test")
    SchoolMailDelivery.record_acceptance(@csg.id, address, "csg_email")
    csg_body = payload(kind: "email.complained", provider_id: "csg_email")
    post PATH, params: csg_body, headers: signed(csg_body, id: "msg_csg")
    assert_response :no_content
    body = payload(kind: "email.complained")
    post PATH, params: body, headers: signed(body)
    assert_response :no_content

    original_events = ResendMailEvent.order(:id).map(&:attributes)
    options = { school: @school, address: " STUDENT@example.test ", operator: "ops", reason: "Mailbox reverified" }
    assert_equal 1, SchoolMailSuppressionReversal.unsuppress!(**options)
    assert_equal 0, SchoolMailSuppressionReversal.unsuppress!(**options)
    assert_equal original_events, ResendMailEvent.order(:id).map(&:attributes)
    assert_equal [ "ops", "Mailbox reverified" ], SchoolMailSuppressionReversal.sole.attributes.values_at("operator", "reason")
    refute SchoolMailDelivery.suppressed?(@school.id, address)
    assert SchoolMailDelivery.suppressed?(@csg.id, address)

    post PATH, params: body, headers: signed(body, id: "msg_new")
    assert_response :no_content
    assert SchoolMailDelivery.suppressed?(@school.id, address)
  end

  private

  def run_mail_recovery(now: Time.current)
    task = ScheduledTick::TASKS.find { |entry| entry.name == "school_mail_acceptance_recovery" }
    assert ScheduledTick.new(now: now, tasks: [ task ], dry_run: false).call
  end

  def payload(kind:, bounce: nil, provider_id: "email_test")
    { type: kind, data: { email_id: provider_id, to: [ "student@example.test" ],
                         bounce: { type: bounce }, tags: { school_id: @csg.id } } }.to_json
  end

  def signed(body, id: "msg_bounce", timestamp: Time.now.to_i)
    digest = OpenSSL::HMAC.digest("SHA256", KEY, "#{id}.#{timestamp}.#{body}")
    { "Content-Type" => "application/json", "svix-id" => id, "svix-timestamp" => timestamp.to_s,
      "svix-signature" => "v1,#{Base64.strict_encode64(digest)}" }
  end
end
