require "test_helper"
require "minitest/mock"

class AppReviewSandboxTest < ActionDispatch::IntegrationTest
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
    assert User.find_by!(email: AppReviewSandbox::DEFAULT_EMAIL).archived?
    @sandbox.remove
    assert_equal baseline, counts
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
    assert @sandbox.verify.values.all?, @sandbox.verify.inspect

    @sandbox.remove
    assert_not Submission.exists?(content_block_id: exercise.id)
    assert_not DirectConversation.exists?(conversation.id)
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

  private

  def with_user(user, attach_identity: false, &block)
    issuer = "https://app-review-test.clerk.invalid"
    subject = "user_#{user.id}"
    user.clerk_identities.create!(issuer: issuer, clerk_user_id: subject) if attach_identity
    payload = { "iss" => issuer, "sub" => subject, "email" => user.email }
    ClerkAuth.stub(:verify, payload, &block)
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
