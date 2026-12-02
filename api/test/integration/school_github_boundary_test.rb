require "test_helper"
require "openssl"
require_relative "../support/github_app_fixtures"
require_relative "../support/fake_github_user_authorization_client"

class SchoolGithubBoundaryTest < ActionDispatch::IntegrationTest
  include GithubAppFixtures

  FEATURES = %w[github_app github_webhooks github_reconciliation github_issue_delivery_v2 github_grade_suggestions].index_with(true).freeze
  SHA = "1" * 40

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: LearningCalendar.time_zone(school_id: nil))
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    @fake = FakeGithubAppClient.new
    @local = school_fixture(@csg, 24680)
    @foreign = school_fixture(@actualize, 24681)
    @observer = member(@csg, "observer")
  end

  teardown { ENV["ACTIVE_SCHOOL_SLUGS"] = @activation }

  test "CSG school admins can install and learners can bind and read checks" do
    local = @local
    with_app_provider do
      as_app_user(local[:admin]) do
        get installations_path(local[:cohort]), headers: headers(@csg)
        assert_response :ok
        post "#{installations_path(local[:cohort])}/prepare", headers: headers(@csg)
        assert_response :ok
        state = response.parsed_body.fetch("state")
        # Even a dual-school admin cannot replay a cohort's state in another school.
        @actualize.school_memberships.create!(user: local[:admin], role: :admin, state: :active)
        post "/api/v1/github_app/setup", headers: headers(@actualize), params: { state: state, installation_id: 123 }, as: :json
        assert_neutral_not_found
        post "/api/v1/github_app/setup", headers: headers(@csg), params: { state: state, installation_id: 123 }, as: :json
        assert_response :ok
      end
      as_app_user(local[:student]) do
        get bindings_path(local[:enrollment]), headers: headers(@csg)
        assert_response :ok
        post bindings_path(local[:enrollment]), headers: headers(@csg), as: :json,
          params: { github_app_installation_id: local[:installation].id, full_name: "app-learner/prework-exercises" }
        assert_response :ok
        post verify_path(local), headers: headers(@csg)
        assert_response :ok
        assert_equal "verified", response.parsed_body.dig("binding", "verification_state")
        get checks_path(local), headers: headers(@csg)
        assert_response :ok
        assert_empty response.parsed_body.dig("github_checks", "runs")
      end
      as_app_user(local[:admin]) do
        post checks_path(local), headers: headers(@csg)
        assert_response :ok
      end
    end
  end

  test "CSG learner can prove an account identity and callback rechecks the enrollment school membership" do
    student = @local[:student]
    oauth = FakeGithubUserAuthorizationClient.new
    stub_app_method(GithubAppCredentials, :oauth_configured?, true) do
      stub_app_method(GithubAppCredentials, :client_id, "synthetic-client") do
        stub_app_method(GithubUserAuthorizationClient, :new, oauth) do
          as_app_user(student) do
            prepare = "/api/v1/enrollments/#{@local[:enrollment].id}/github_identity/prepare"
            post prepare, headers: headers(@actualize)
            assert_neutral_not_found
            post prepare, headers: headers(@csg)
            assert_response :ok
            state = URI.decode_www_form(URI(response.parsed_body.fetch("authorization_url")).query).to_h.fetch("state")
            callback = "/api/v1/github_identity/callback"
            post callback, headers: headers(@csg), params: { state: state, code: "synthetic" }, as: :json
            assert_response :ok
            assert_equal "24680", response.parsed_body.dig("github_identity", "id")

            post prepare, headers: headers(@csg)
            assert_response :ok
            state = URI.decode_www_form(URI(response.parsed_body.fetch("authorization_url")).query).to_h.fetch("state")
            student.school_memberships.find_by!(school: @csg).update!(state: :revoked)
            post callback, headers: headers(@csg), params: { state: state, code: "synthetic" }, as: :json
            assert_neutral_not_found
            assert_equal 1, oauth.calls.count { |call| call.first == :identity }
          end
        end
      end
    end
  end

  test "foreign resource IDs return neutral 404s in both directions" do
    [ [ @csg, @local, @foreign ], [ @actualize, @foreign, @local ] ].each do |school, local, foreign|
      as_app_user(local[:admin]) do
        get installations_path(foreign[:cohort]), headers: headers(school)
        assert_neutral_not_found
        get bindings_path(foreign[:enrollment]), headers: headers(school)
        assert_neutral_not_found
        post "#{bindings_path(local[:enrollment])}/#{foreign[:binding].id}/verify", headers: headers(school)
        assert_neutral_not_found
        post bindings_path(local[:enrollment]), headers: headers(school), as: :json,
          params: { github_app_installation_id: foreign[:installation].id, full_name: foreign[:binding].full_name }
        assert_neutral_not_found
        get checks_path(foreign), headers: headers(school)
        assert_neutral_not_found
        post checks_path(foreign), headers: headers(school)
        assert_neutral_not_found
      end
    end
    assert_empty @fake.calls
  end

  test "all GitHub actions deny observers before record or provider access" do
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    rows = @local
    installation = installations_path(rows[:cohort])
    binding = bindings_path(rows[:enrollment])
    as_app_user(@observer) do
      [
        [ :get, installation ], [ :post, installation ], [ :post, "#{installation}/prepare" ],
        [ :post, "/api/v1/github_app/setup" ],
        [ :post, "/api/v1/enrollments/#{rows[:enrollment].id}/github_identity/prepare" ],
        [ :post, "/api/v1/github_identity/callback" ],
        [ :get, binding ], [ :post, binding ], [ :post, verify_path(rows) ],
        [ :get, checks_path(rows) ], [ :post, checks_path(rows) ]
      ].each do |method, path|
        public_send(method, path, headers: headers(@csg))
        assert_response :forbidden
        assert_equal "observer_read_only", response.parsed_body.fetch("code")
      end
    end
    assert_empty @fake.calls
  end

  test "signed webhook honors each school's opt-in even when external IDs overlap" do
    SchoolSetting.for_school_id(@csg.id).update!(features: FEATURES.merge("github_webhooks" => false))
    [ @local, @foreign ].each do |rows|
      rows[:submission].update!(github_repository_id: 98765)
    end
    body = {
      action: "completed", installation: { id: 123 }, repository: { id: 98765, full_name: "app-learner/prework-exercises" },
      check_run: { id: 44, name: "tests", head_sha: SHA, status: "completed", conclusion: "success" }
    }.to_json
    post_signed_webhook("check_run", body, "school-owned-1")
    assert_response :ok
    assert_equal "processed", response.parsed_body.fetch("status")
    assert_empty @local[:submission].github_check_runs
    assert_equal 44, @foreign[:submission].github_check_runs.sole.external_id
  end

  test "signed installation events revoke opted-in Actualize records and leave opted-out CSG records alone" do
    SchoolSetting.for_school_id(@csg.id).update!(features: FEATURES.merge("github_webhooks" => false))
    updated_at = 1.minute.from_now.iso8601
    removed = { action: "removed", installation: { id: 123, updated_at: updated_at },
      repositories_removed: [ { id: 98765 } ] }.to_json
    deleted = { action: "deleted", installation: { id: 123, updated_at: updated_at } }.to_json

    post_signed_webhook("installation_repositories", removed, "school-owned-removal")
    assert_response :ok
    assert_equal "processed", response.parsed_body.fetch("status")
    assert_equal "failed", @foreign[:binding].reload.verification_state
    assert_equal "verified", @local[:binding].reload.verification_state

    post_signed_webhook("installation", deleted, "school-owned-deletion")
    assert_response :ok
    assert_equal "processed", response.parsed_body.fetch("status")
    assert_equal "failed", @foreign[:installation].reload.connection_state
    assert_equal "connected", @local[:installation].reload.connection_state
  end

  test "workers use the owning school's settings without a request context" do
    SchoolSetting.for_school_id(@csg.id).update!(features: {})
    assert_nil SchoolContext.current
    assert_equal [ @foreign[:cohort].id ], GithubReconciliationService.opted_in_active_cohort_ids(school: nil, now: Time.current)
    assert_equal :skipped, GithubReconciliationService.new(client: @fake).reconcile_binding!(@local[:binding])
    @fake.repository_owner_id = 24681
    assert_equal :ok, GithubReconciliationService.new(client: @fake).reconcile_binding!(@foreign[:binding])
    assert @foreign[:binding].github_reconciliation_state.reload.last_reconciled_at
    assert_nil GithubGradeSuggestionEvaluator.evaluate_submission!(@local[:submission])
    assert_equal @actualize.id, GithubGradeSuggestionEvaluator.evaluate_submission!(@foreign[:submission]).school_id
    assert_nil GithubIssueDeliveryPlanner.record!(submission: @local[:submission], grade: "R", feedback: "Redo")
    latest_submission = @foreign[:submission].latest_attempt
    latest_submission.update!(grade: "R", feedback: "Redo")
    delivery = GithubIssueDeliveryPlanner.record!(submission: latest_submission, grade: "R", feedback: "Redo")
    assert_equal [ delivery.id ], GithubIssueDeliveryDrain.due_deliveries(Time.current).pluck(:id)
    assert_equal 1, GithubIssueDeliveryDrain.new(client: @fake).call[:sent]
    assert delivery.reload.delivered?
    assert latest_submission.reload.github_issue_url.present?
    assert_nil @local[:submission].reload.github_issue_url
  end

  private

  def post_signed_webhook(event, body, delivery_id)
    secret = "synthetic-school-webhook"
    signature = OpenSSL::HMAC.hexdigest("SHA256", secret, body)
    stub_app_method(GithubAppCredentials, :webhook_secret, secret) do
      post "/api/v1/webhooks/github", params: body, headers: {
        "CONTENT_TYPE" => "application/json", "X-GitHub-Event" => event,
        "X-GitHub-Delivery" => delivery_id, "X-Hub-Signature-256" => "sha256=#{signature}",
        SchoolContext::SELECTOR_HEADER => "csg"
      }
    end
  end

  def member(school, role)
    key = "#{school.slug}-github-#{role}"
    user = User.create!(clerk_id: key, email: "#{key}@example.test", role: :student)
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def school_fixture(school, github_id)
    settings = school.id == School::CSG_ID ? SchoolSetting.current : SchoolSetting.find_or_initialize_by(school_id: school.id)
    settings.update!(features: FEATURES)
    admin = member(school, "admin")
    student = member(school, "student")
    student.record_verified_github_identity!(id: github_id.to_s, login: "app-learner")
    curriculum = Curriculum.create!(name: "GitHub #{school.slug}", school_id: school.id)
    mod = curriculum.modules.create!(name: "Exercise module", position: 0)
    lesson = mod.lessons.create!(title: "Exercise lesson", position: 0, release_day: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, submission_type: :prework_github_sync, filename: "111.rb", position: 0)
    cohort = Cohort.create!(name: "GitHub #{school.slug}", school_id: school.id, curriculum: curriculum,
      start_date: Date.new(2026, 11, 1), status: :active, settings: { features: FEATURES })
    enrollment = cohort.enrollments.create!(user: student, status: :active)
    installation = cohort.github_app_installations.create!(app_id: 12345, installation_id: 123,
      account_id: github_id, account_login: "app-learner", account_type: "User", repository_selection: "selected",
      connected_at: Time.current, checked_at: Time.current)
    binding = enrollment.github_repository_bindings.create!(github_app_installation: installation, full_name: "app-learner/prework-exercises",
      repository_id: 98765, github_user_id: github_id.to_s, github_username: "app-learner", verification_state: "verified",
      verified_at: Time.current, checked_at: Time.current)
    submission = Submission.create!(user: student, enrollment: enrollment, content_block: block,
      submission_type: :prework_github_sync, commit_sha: SHA, repo_url: "https://github.com/app-learner/prework-exercises")
    { admin: admin, student: student, cohort: cohort, enrollment: enrollment, installation: installation, binding: binding, submission: submission }
  end

  def headers(school) = app_headers.merge(SchoolContext::SELECTOR_HEADER => school.slug)
  def verify_path(rows) = "#{bindings_path(rows[:enrollment])}/#{rows[:binding].id}/verify"
  def checks_path(rows) = "/api/v1/submissions/#{rows[:submission].id}/github_checks"

  def assert_neutral_not_found
    assert_response :not_found
    assert_equal '{"error":"Not found"}', response.body
  end
end
