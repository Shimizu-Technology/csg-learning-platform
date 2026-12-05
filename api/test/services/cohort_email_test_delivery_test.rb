require "test_helper"
require "minitest/mock"

class CohortEmailTestDeliveryTest < ActiveSupport::TestCase
  setup do
    @provider_key = ENV["RESEND_API_KEY"]
    ENV["RESEND_API_KEY"] = "test-provider-key"
    @message = {
      to: "admin@example.test", from: "school@example.test", reply_to: "replies@example.test",
      preview: { subject: "Welcome &amp; thanks", body: "Hello Sample Learner", signature: { name: "School" }, footer: "<p>Essential class information</p>" }
    }
  end

  teardown do
    ENV["RESEND_API_KEY"] = @provider_key
  end

  test "provider requests have a five-second timeout and cannot follow redirects" do
    post = Minitest::Mock.new
    post.expect(:call, Struct.new(:code, :parsed_response).new(201, { "id" => "accepted" }),
      [ URI.join(Resend::Request::BASE_URL, "emails").to_s ], timeout: 5, follow_redirects: false,
      headers: { "Authorization" => "Bearer test-provider-key", "Content-Type" => "application/json" },
      body: ->(json) {
        payload = JSON.parse(json)
        assert payload.fetch("html").end_with?("<p>School</p><p>Essential class information</p>")
        payload.values_at("to", "from", "reply_to", "subject") ==
          [ @message[:to], @message[:from], @message[:reply_to], "[Test] Welcome & thanks" ]
      })

    Rails.env.stub(:local?, false) do
      HTTParty.stub(:post, post) { CohortEmails::TestDelivery.call(**@message) }
    end
    assert post.verify
  end

  test "provider timeout or a non-success response fails without confirming delivery" do
    responses = [
      ->(*) { raise Net::ReadTimeout },
      Struct.new(:code, :parsed_response).new(302, { "id" => "unexpected" }),
      Struct.new(:code, :parsed_response).new(200, {})
    ]
    Rails.env.stub(:local?, false) do
      responses.each do |response|
        HTTParty.stub(:post, response) do
          assert_raises(CohortEmails::TestDelivery::Failed) { CohortEmails::TestDelivery.call(**@message) }
        end
      end
    end
  end
end
