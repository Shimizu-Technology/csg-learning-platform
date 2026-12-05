require "test_helper"
require "minitest/mock"
require_relative "../support/cohort_deletion_history_fixtures"

class AppReviewSandboxTest < ActionDispatch::IntegrationTest
  include CohortDeletionHistoryFixtures

  setup do
    CsgSchoolBootstrap.new(apply: true).run
    @staff = User.create!(email: "sandbox-test-admin@example.com", clerk_id: "sandbox_test_admin", role: :admin)
    @staff.school_memberships.find_or_create_by!(school: School.csg) do |membership|
      membership.assign_attributes(role: :admin, state: :active)
    end
    @learner = User.create!(email: "sandbox-test-learner@example.com", clerk_id: "sandbox_test_learner", role: :student)
    curriculum = Curriculum.create!(name: "Fixture curriculum", school_id: School::CSG_ID)
    @real_cohort = Cohort.create!(curriculum: curriculum, school_id: School::CSG_ID, name: "Fixture cohort", start_date: Date.current)
    @real_cohort.enrollments.create!(user: @learner)
    @sandbox = AppReviewSandbox.new
  end

  test "stable read-only plan, idempotent apply and scoped removal" do
    baseline = counts
    plan = @sandbox.plan
    assert_equal plan, AppReviewSandbox.new(now: 1.hour.from_now).plan
    assert_equal baseline, counts
    assert_empty plan.fetch(:existing)
    assert_equal 18, plan.fetch(:writes).sum { |write| write.fetch(:count) }

    assert_equal plan, @sandbox.apply
    after_apply = counts
    assert_empty @sandbox.apply.fetch(:writes)
    assert_equal after_apply, counts
    assert_equal 18, @sandbox.plan.fetch(:existing).size
    assert @sandbox.verify.values.all?, @sandbox.verify.inspect
    assert_equal after_apply, counts

    @sandbox.remove
    assert_equal baseline, counts
    archived = User.find_by!(email: AppReviewSandbox::DEFAULT_EMAIL)
    assert archived.archived?
    assert_includes @sandbox.plan.fetch(:conflicts), "users##{archived.id}.archived_at"
    assert_raises(AppReviewSandbox::Refused) { @sandbox.apply }
    @sandbox.remove
    assert_equal baseline, counts
  end

  %i[create_email_history create_skip_date].each do |create_history|
    test "sandbox remove task preserves #{create_history.to_s.delete_prefix('create_').tr('_', ' ')}" do
      @sandbox.apply
      cohort = Cohort.find_by!(public_slug: AppReviewIsolation::KEY)
      history = public_send(create_history, cohort)
      state = counts

      with_remove_task do |task|
        _, stderr = capture_io do
          assert_equal 1, assert_raises(SystemExit) { task.invoke }.status
        end
        assert_match(/app review sandbox refused.*cohort history.*revoke reviewer access/i, stderr)
      end

      assert_equal state, counts
      assert history.reload
      assert cohort.reload
      assert @sandbox.verify.values.all?
    end
  end

  test "sandbox remove task deletes a cohort without history" do
    @sandbox.apply
    cohort = Cohort.find_by!(public_slug: AppReviewIsolation::KEY)

    with_remove_task do |task|
      stdout, = capture_io { task.invoke }
      assert_equal "removed", JSON.parse(stdout).fetch("status")
    end

    assert_not Cohort.exists?(cohort.id)
  end

  test "a real learner cannot see or reach the sandbox in learning and communications endpoints" do
    @sandbox.apply
    cohort = Cohort.find_by!(public_slug: AppReviewIsolation::KEY)
    workspace = cohort.workspace
    reviewer = User.find_by!(email: AppReviewSandbox::DEFAULT_EMAIL)

    with_user(@learner) do
      assert_equal [ @real_cohort.id ], get_list("/api/v1/cohorts/accessible", "cohorts").pluck("id")
      assert_equal [ @real_cohort.workspace.id ], get_list("/api/v1/workspaces", "workspaces").pluck("id")
      assert_equal @real_cohort.channels.ids, get_list("/api/v1/channels", "channels").pluck("id")
      assert_empty get_list("/api/v1/direct_conversations", "direct_conversations")
      assert_equal [ @staff.id ], get_list("/api/v1/direct_conversations/available_users", "users",
        workspace_id: @real_cohort.workspace.id).pluck("id")
      get "/api/v1/direct_conversations/available_users", params: { workspace_id: workspace.id }, headers: headers
      assert_response :forbidden
      post "/api/v1/direct_conversations", params: { workspace_id: workspace.id, user_ids: [ @staff.id ] }, headers: headers, as: :json
      assert_response :forbidden
      get "/api/v1/course_outline", params: { cohort_id: cohort.id }, headers: headers
      assert_response :forbidden
    end

    public_ids = get_list("/api/v1/course_offerings", "offerings").pluck("id")
    assert_not_includes public_ids, cohort.id
    get "/api/v1/course_offerings/#{AppReviewIsolation::KEY}"
    assert_response :not_found

    assert_equal [ @learner.id, @staff.id ].sort, Announcement.new(audience: :global).recipients.ids.sort
    assert_equal [ @learner.id ], Announcement.new(audience: :cohort, cohort: @real_cohort).recipients.ids
    assert_not_includes SchoolRecipients.school_wide.ids, reviewer.id
    assert_equal [ @learner.id ], @real_cohort.roster(context: nil).pluck(:user_id)
  end

  test "reviewer opens their course and can only start a DM with active CSG admins" do
    @sandbox.apply
    reviewer = User.find_by!(email: AppReviewSandbox::DEFAULT_EMAIL)
    cohort = Cohort.find_by!(public_slug: AppReviewIsolation::KEY)
    workspace = cohort.workspace
    second_admin = User.create!(email: "sandbox-second-admin@example.com", clerk_id: "sandbox_second_admin", role: :admin)
    User.create!(email: "sandbox-archived-admin@example.com", clerk_id: "sandbox_archived_admin", role: :admin, archived_at: Time.current)
    User.create!(email: "sandbox-instructor@example.com", clerk_id: "sandbox_instructor", role: :instructor)
    exercise = ContentBlock.find_by!(lesson_id: cohort.teaching_lessons(context: nil).select(:id), block_type: :exercise)
    global = Announcement.create!(title: "Fixture global", body: "Fixture", author: @staff, audience: :global)
    assert_includes Announcement.visible_for(@learner).ids, global.id

    with_user(reviewer, attach_identity: true) do
      assert_equal [ cohort.id ], get_list("/api/v1/cohorts/accessible", "cohorts").pluck("id")
      assert_equal [ workspace.id ], get_list("/api/v1/workspaces", "workspaces").pluck("id")
      assert_empty get_list("/api/v1/channels", "channels")
      assert_empty get_list("/api/v1/announcements", "announcements")
      assert_equal [ @staff.id, second_admin.id ].sort,
        get_list("/api/v1/direct_conversations/available_users", "users", workspace_id: workspace.id).pluck("id").sort
      get "/api/v1/course_outline", params: { cohort_id: cohort.id }, headers: headers
      assert_response :success
      assert_includes response.body, "Quick quiz"
      assert_includes response.body, "Write your own pattern"
      post "/api/v1/submissions", params: { content_block_id: exercise.id, cohort_id: cohort.id, text: "A sample answer" },
        headers: headers, as: :json
      assert_response :created

      post "/api/v1/direct_conversations", params: { workspace_id: workspace.id, user_ids: [ @learner.id ] }, headers: headers, as: :json
      assert_response :not_found
      post "/api/v1/direct_conversations", params: { workspace_id: workspace.id, user_ids: [ @staff.id ] }, headers: headers, as: :json
      assert_response :created
    end
    conversation = workspace.direct_conversations.sole
    assert_equal [ @staff.id, reviewer.id ].sort, conversation.recipients.ids.sort
    assert conversation.can_post?(reviewer)
    [ reviewer, @staff ].each do |user|
      user.update!(community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
      with_user(user) do
        post "/api/v1/direct_conversations/#{conversation.id}/messages",
          params: { body: "Synthetic review message" }, headers: headers, as: :json
        assert_response :created
      end
    end
    reported_message = conversation.messages.find_by!(author: @staff)
    with_user(reviewer) do
      post "/api/v1/content_reports", params: { content_report: { message_id: reported_message.id, reason: "other" } },
        headers: headers, as: :json
      assert_response :created
    end
    report = ContentReport.find_by!(message: reported_message)
    submission = Submission.find_by!(content_block: exercise)
    progress = Progress.find_by!(content_block: exercise)
    NotificationDeliveryService.new.submission_created(submission, push: false)
    assert Notification.exists?(notifiable: submission)

    school = SchoolSetting.current
    school.update!(features: school.features.merge("grade_progress_csv" => true))
    original_settings = cohort.settings
    cohort.update!(settings: original_settings.deep_merge("features" => { "grade_progress_csv" => true }))
    with_user(@staff) do
      get "/api/v1/cohorts/#{cohort.id}/grade_progress.csv", headers: headers
      assert_response :success
    end
    cohort.update!(settings: original_settings)
    export = ActivityEvent.find_by!(cohort: cohort, event_type: "grade_progress_exported", actor: @staff)
    outside_audit = ActivityEvent.record!(event_type: "grade_progress_exported", actor: @staff, cohort: @real_cohort)
    assert @sandbox.verify.values.all?, @sandbox.verify.inspect

    @sandbox.remove
    assert_not Submission.exists?(submission.id)
    assert_not Progress.exists?(progress.id)
    assert_not Notification.exists?(notifiable: submission)
    assert_not ContentReport.exists?(report.id)
    assert_not Message.exists?(reported_message.id)
    assert_not DirectConversation.exists?(conversation.id)
    assert_not ActivityEvent.exists?(export.id)
    assert ActivityEvent.exists?(outside_audit.id)
  end

  test "refuses to take over a real user and refuses removal if a learner was added" do
    before = counts
    assert_raises(AppReviewSandbox::Refused) { AppReviewSandbox.new(email: @learner.email).apply }
    assert_equal before, counts

    @sandbox.apply
    cohort = Cohort.find_by!(public_slug: AppReviewIsolation::KEY)
    accidental = cohort.enrollments.create!(user: @learner)
    assert_includes @sandbox.verify.values, false
    before_remove = counts
    assert_raises(AppReviewSandbox::Refused) { @sandbox.remove }
    assert_equal before_remove, counts
    assert Enrollment.exists?(accidental.id)
  end

  test "Clerk lease precedes the HTTP call and attachment follows it" do
    @sandbox.apply
    cohort = Cohort.find_by!(public_slug: AppReviewIsolation::KEY)
    reviewer = User.find_by!(email: AppReviewSandbox::DEFAULT_EMAIL)
    environment = ClerkEnvironment.new(name: "production", issuer: "https://sandbox-clerk.invalid", secret_key: "synthetic-key")
    transaction_depth = ApplicationRecord.connection.open_transactions
    password = "synthetic-lease-password"
    verified = {
      "id" => "user_sandbox", "external_id" => reviewer.id.to_s,
      "primary_email_address_id" => "email_sandbox",
      "email_addresses" => [ { "id" => "email_sandbox", "email_address" => reviewer.email, "verification" => { "status" => "verified" } } ]
    }
    provider_lookup = lambda do |_url, **_options|
      assert_equal transaction_depth, ApplicationRecord.connection.open_transactions
      assert cohort.reload.settings.key?(AppReviewSandbox::CLERK_CLAIM)
      assert_empty reviewer.clerk_identities
      assert_raises(AppReviewSandbox::Refused) { AppReviewSandbox.new.remove }
      Struct.new(:parsed_response) { def success? = true }.new([ verified ])
    end
    ClerkEnvironment.stub(:all, [ environment ]) do
      HTTParty.stub(:get, provider_lookup) do
        assert_equal "attached", @sandbox.provision_clerk(password: password)
      end
      HTTParty.stub(:get, ->(*) { flunk "unexpected Clerk lookup" }) do
        assert_equal "already attached (password unchanged)", @sandbox.provision_clerk(password: password)
      end
    end
    assert_equal "user_sandbox", reviewer.clerk_identities.sole.clerk_user_id
    assert_not cohort.reload.settings.key?(AppReviewSandbox::CLERK_CLAIM)
  end

  test "rake guards refuse unconfirmed writes and let dry run take precedence" do
    require "rake"
    application = Rake::Application.new
    Rake.with_application(application) do
      application.define_task(Rake::Task, :environment)
      load Rails.root.join("lib/tasks/app_review_sandbox.rake")
      with_sandbox_flags("APPLY" => "1", "DRY_RUN" => "1") do
        stdout, = capture_io { application["app_review_sandbox:apply"].invoke }
        assert_equal 18, JSON.parse(stdout).fetch("writes").size
      end
      assert_not User.exists?(clerk_id: AppReviewIsolation::REVIEWER_LOCAL_ID)

      %w[apply remove clerk_user].each do |task|
        rake_task = application["app_review_sandbox:#{task}"]
        rake_task.reenable
        with_sandbox_flags("APPLY" => "1", "CONFIRM" => "wrong") do
          _, stderr = capture_io { assert_raises(SystemExit) { rake_task.invoke } }
          assert_includes stderr, "Applying requires CONFIRM="
        end
      end
    end
  end

  private

  def with_remove_task
    require "rake"
    application = Rake::Application.new
    Rake.with_application(application) do
      application.define_task(Rake::Task, :environment)
      load Rails.root.join("lib/tasks/app_review_sandbox.rake")
      with_sandbox_flags("APPLY" => "1", "CONFIRM" => "remove-app-review-sandbox") do
        yield application["app_review_sandbox:remove"]
      end
    end
  end

  def with_user(user, attach_identity: false, &block)
    issuer = "https://app-review-test.clerk.invalid"
    subject = "user_#{user.id}"
    user.clerk_identities.find_or_create_by!(issuer: issuer, clerk_user_id: subject) if attach_identity
    payload = { "iss" => issuer, "sub" => subject, "email" => user.email }
    ClerkAuth.stub(:verify, payload, &block)
  end

  def with_sandbox_flags(flags)
    keys = %w[APPLY DRY_RUN CONFIRM]
    previous = keys.to_h { |key| [ key, ENV[key] ] }
    keys.each { |key| ENV[key] = flags[key] }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end

  def headers = { "Authorization" => "Bearer synthetic-token" }

  def get_list(path, key, **params)
    get path, params: params, headers: headers
    assert_response :success
    response.parsed_body.fetch(key)
  end

  def counts
    [ Curriculum, CurriculumModule, Lesson, ContentBlock, Cohort, Workspace, User.not_archived,
      SchoolMembership, Enrollment, ModuleAssignment, Channel ].map(&:count)
  end
end
