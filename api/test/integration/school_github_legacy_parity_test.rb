require "test_helper"
require_relative "../support/github_app_fixtures"

# Captured with ACTIVE_SCHOOL_SLUGS unset on origin/main at 13444c76.
class SchoolGithubLegacyParityTest < ActionDispatch::IntegrationTest
  include GithubAppFixtures

  GOLDEN = Rails.root.join("test/fixtures/school_github_legacy.json")

  test "flag-off GitHub requests retain their status and response bytes" do
    previous_activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    actual = {}
    travel_to Time.utc(2026, 11, 30, 10) do
      build_github_app_fixture
      submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block,
        submission_type: :prework_github_sync, commit_sha: "1" * 40, repo_url: "https://github.com/app-learner/prework-exercises")
      headers = app_headers.merge(SchoolContext::SELECTOR_HEADER => "stale-school")
      with_app_provider do
        as_app_user(@admin) do
          get installations_path, headers: headers
          record(actual, "installations.index", "id" => @installation.id, "cohort_id" => @cohort.id)
          stub_app_method(GithubAppCredentials, :configured?, false) do
            post "#{installations_path}/prepare", headers: headers
            record(actual, "installations.prepare")
          end
          post installations_path, headers: headers, params: { state: "invalid" }, as: :json
          record(actual, "installations.create")
          post "/api/v1/github_app/setup", headers: headers, params: { state: "invalid" }, as: :json
          record(actual, "installations.callback")
        end
        as_app_user(@student) do
          stub_app_method(GithubAppCredentials, :oauth_configured?, false) do
            post "/api/v1/enrollments/#{@enrollment.id}/github_identity/prepare", headers: headers
            record(actual, "identity.prepare")
            get bindings_path, headers: headers
            record(actual, "bindings.index", "id" => "__list_ids__", "enrollment_id" => @enrollment.id)
          end
          post "/api/v1/github_identity/callback", headers: headers, params: { state: "invalid" }, as: :json
          record(actual, "identity.callback")
          post bindings_path, headers: headers, as: :json,
            params: { github_app_installation_id: 0, full_name: "app-learner/prework-exercises" }
          record(actual, "bindings.create")
          post "#{bindings_path}/#{@binding.id}/verify", headers: headers
          record(actual, "bindings.verify", "id" => @binding.id, "enrollment_id" => @enrollment.id,
            "github_app_installation_id" => @installation.id)
          get "/api/v1/submissions/#{submission.id}/github_checks", headers: headers
          record(actual, "checks.show")
          post "/api/v1/submissions/#{submission.id}/github_checks", headers: headers
          record(actual, "checks.create")
        end
      end
    end
    if ENV["CAPTURE_SCHOOL_GITHUB_GOLDEN"]
      File.write(ENV.fetch("CAPTURE_SCHOOL_GITHUB_GOLDEN"), JSON.pretty_generate(actual) + "\n")
    else
      assert_equal JSON.parse(GOLDEN.read), actual
    end
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_activation
  end

  private

  def record(actual, action, ids = {})
    body = response.body
    if ids["id"] == "__list_ids__"
      ids = ids.except("id").merge("github_app_installation_id" => @installation.id)
      ids_in_order = [ [ "id", @binding.id, "binding_id" ], [ "id", @installation.id, "installation_id" ], [ "id", @mod.id, "module_id" ] ]
      ids_in_order.each_with_index do |(key, value, label), index|
        # Replace the first remaining unnormalized ID in serializer order.
        body = body.sub(/"#{key}":\d+/) do |match|
          assert_equal %("#{key}":#{value}), match, "ID at position #{index}"
          %("#{key}":<#{label}>)
        end
      end
    end
    ids.each do |key, value|
      body = body.gsub(/"#{key}":#{value}(?=[,}])/, %("#{key}":<#{key}>))
    end
    actual[action] = [ response.status, body ]
  end
end
