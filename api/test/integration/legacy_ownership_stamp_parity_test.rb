require "test_helper"
require_relative "../support/legacy_ownership_seed"

# Flag-off reads serve legacy CSG rows whether school_id is NULL or 1, so the
# stamp must not change a single flag-off response.
class LegacyOwnershipStampParityTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
    @dir = Dir.mktmpdir("ownership-stamp-parity")
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
    FileUtils.remove_entry(@dir) if @dir
  end

  test "flag-off responses are identical before and after stamping and after rollback" do
    travel_to Time.utc(2026, 11, 30, 10) do
      s = LegacyOwnershipSeed.build
      requests = [
        [ s[:admin], "/api/v1/cohorts/#{s[:cohort].id}" ],
        [ s[:admin], "/api/v1/curricula/#{s[:curriculum].id}" ],
        [ s[:admin], "/api/v1/enrollments/#{s[:enrollment].id}" ],
        [ s[:student], "/api/v1/announcements" ],
        [ s[:admin], "/api/v1/announcements/#{s[:announcement].id}" ],
        [ s[:student], "/api/v1/notifications" ],
        [ s[:student], "/api/v1/workspaces" ],
        [ s[:student], "/api/v1/channels/#{s[:channel].id}" ],
        [ s[:student], "/api/v1/messages/#{s[:message].id}/thread" ],
        [ s[:admin], "/api/v1/submissions/#{s[:submission].id}" ]
      ]
      capture(requests) # first sign-in and last-seen writes happen here
      before = capture(requests)
      assert_equal [ 200 ], before.map { |row| row[:status] }.uniq, "the parity requests reach real data"

      result = LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION,
        ledger_path: File.join(@dir, "stamp.jsonl"), output: StringIO.new).run
      assert_operator result[:summary][:stamped], :>, 20
      assert_equal before, capture(requests)

      LegacyOwnershipUnstamp.new(ledger_path: result[:summary][:ledger], apply: true,
        confirm: LegacyOwnershipUnstamp::CONFIRMATION, output: StringIO.new).run
      assert_equal before, capture(requests)
    end
  end

  private

  def capture(requests)
    requests.map do |actor, path|
      get path, headers: { "Authorization" => "Bearer #{actor.clerk_id}" }
      { path: path, status: response.status, body: response.parsed_body }
    end
  end
end
