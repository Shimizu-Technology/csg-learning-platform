require "test_helper"
require "minitest/mock"

class CohortEmailRoleAssignmentsTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID RESEND_FROM_EMAIL EMAIL_SENDER_NAME].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run
    @school, @other = %w[North West].map do |direction|
      School.create!(name: "#{direction} Demo School", slug: "#{direction.downcase}-demo", time_zone: "America/Chicago")
    end
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other.slug ].join(",")
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV.delete("EMAIL_SENDER_NAME")
    @setting = SchoolSetting.create!(school_id: @school.id, cohort_email_reply_to: "help@example.test",
      features: { "cohort_emails" => true })
    @setting.update!(cohort_email_defaults: { "roles" => {
      "school" => { "label" => "School", "title" => "Learning team" },
      "mentor" => { "label" => "Mentor", "title" => "Cohort mentor" }
    } })
    @cohort = create_cohort(@school, "Morning cohort")
    @foreign = create_cohort(@other, "Foreign cohort")
    @admin = person("Demo Admin", @school, :admin)
    @teacher = person("Demo Teacher", @school, :instructor)
    @student = person("Demo Learner", @school, :student)
    @foreign_staff = person("Foreign Teacher", @other, :instructor)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "assigns two staff, resolves school and custom titles, and removes only the named mapping" do
    show
    assert_response :ok
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal [ @admin.id, @teacher.id ], response.parsed_body.fetch("staff").pluck("id")
    assert_equal({ "name" => @school.name, "title" => "Learning team" }, role("school").fetch("signature"))
    assert_nil role("school").fetch("staff_user_id")
    assert_equal "unmapped_signer", role("mentor").dig("issue", "code")

    assert_difference "CohortEmailRoleAssignment.count", 2 do
      update("mentor" => { staff_user_id: @teacher.id }, "program_lead" => { staff_user_id: @admin.id, title_override: "  Program director " })
      assert_response :ok
    end
    OpenapiContract.validate_request!(request)
    assert_equal({ "name" => @teacher.full_name, "title" => "Cohort mentor" }, role("mentor").fetch("signature"))
    assert_equal({ "name" => @admin.full_name, "title" => "Program director" }, role("program_lead").fetch("signature"))
    event = SchoolAuditEvent.find_by!(action: "cohort_email.signers_updated", subject_id: @cohort.id)
    assert_equal({ "role_keys" => %w[mentor program_lead] }, event.details)

    renamed = CohortEmails::SchoolDefaults.new(@setting.cohort_email_defaults).apply(
      "roles" => { "mentor" => { "label" => "Learning coach", "title" => "Cohort mentor" } }
    )
    @setting.update!(cohort_email_defaults: renamed)
    show
    assert_equal "Learning coach", role("mentor").fetch("label")
    assert_equal @teacher.id, role("mentor").fetch("staff_user_id")

    assert_difference "CohortEmailRoleAssignment.count", -1 do
      update("mentor" => nil)
      assert_response :ok
    end
    assert_equal "unmapped_signer", role("mentor").dig("issue", "code")
    assert_nil role("mentor").fetch("signature")
    assert_equal @admin.id, role("program_lead").fetch("staff_user_id")
  end

  test "pending and processing deletion preserve authority, completed deletion and revoked membership invalidate it" do
    update("mentor" => { staff_user_id: @teacher.id }, "program_lead" => { staff_user_id: @admin.id })
    assert_response :ok
    deletion = DataDeletionRequest.create!(user: @teacher)
    show
    assert_equal @teacher.full_name, role("mentor").dig("signature", "name")
    deletion.update!(status: :processing)
    show
    assert_equal @teacher.full_name, role("mentor").dig("signature", "name")
    deletion.update!(status: :completed, retention_note: "Completed synthetic deletion")
    @admin.school_memberships.find_by!(school: @school).revoked!

    show(user: person("Other Admin", @school, :admin))
    assert_response :ok
    %w[mentor program_lead].each do |key|
      assert_equal "unavailable_signer", role(key).dig("issue", "code")
      assert_nil role(key).fetch("signature")
    end
    assert_empty response.parsed_body.fetch("staff").pluck("id") & [ @teacher.id, @admin.id ]
    assert_equal 2, CohortEmailRoleAssignment.count
  end

  test "an unavailable signer or invalid role refuses the entire update" do
    @teacher.update!(archived_at: Time.current)
    assert_no_difference "CohortEmailRoleAssignment.count" do
      [ @teacher, @foreign_staff, @student ].each do |ineligible|
        update("mentor" => { staff_user_id: ineligible.id }, "program_lead" => { staff_user_id: @admin.id })
        assert_response :unprocessable_entity
      end
      %w[school foreign_role].each do |key|
        update(key => { staff_user_id: @admin.id })
        assert_response :unprocessable_entity
      end
      update("mentor" => { staff_user_id: @admin.id, title_override: "First\nSecond" })
      assert_response :unprocessable_entity
    end
  end

  test "selected enabled school admins and the platform owner can use the scoped endpoints" do
    both_methods(cohort: @foreign) { assert_response :not_found }
    both_methods(user: @foreign_staff) { assert_response :forbidden }
    both_methods(user: @teacher) { assert_response :forbidden }
    both_methods(user: @student) { assert_response :forbidden }
    ENV["PLATFORM_OWNER_USER_ID"] = @teacher.id.to_s
    both_methods(user: @teacher) { assert_response :ok }
    both_methods(user: @teacher, cohort: @foreign) { assert_response :not_found }

    @setting.update!(features: { "cohort_emails" => false })
    both_methods(user: @teacher) do
      assert_response :forbidden
      assert_equal "cohort_email_unavailable", response.parsed_body.fetch("code")
    end
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    legacy_admin = User.create!(clerk_id: "legacy-signer-admin", email: "legacy-signer-admin@example.test", role: :admin)
    both_methods(user: legacy_admin) do
      assert_response :forbidden
      assert_equal "cohort_email_unavailable", response.parsed_body.fetch("code")
    end
  end

  test "both methods exercise authentication, rate limits and unavailable storage responses" do
    policy = ApiRateLimits::AUTHENTICATED.fetch(:all)
    ApiRateLimits::STORE.write("rate-limit:authenticated-api:all:#{@admin.id}", policy.fetch(:to), expires_in: policy.fetch(:within))
    both_methods(user: nil) { assert_response :unauthorized }
    both_methods { assert_response :too_many_requests }
    ApiRateLimits::STORE.clear

    CohortEmailRoleAssignment.stub(:table_exists?, false) do
      both_methods { assert_response :service_unavailable }
    end
  end

  private

  def create_cohort(school, name)
    curriculum = Curriculum.create!(school_id: school.id, name: "#{name} curriculum")
    Cohort.create!(school_id: school.id, curriculum: curriculum, name: name, start_date: Date.current, status: :active)
  end

  def person(name, school, role)
    key = name.parameterize
    first_name, last_name = name.split
    user = User.create!(clerk_id: key, email: "#{key}@example.test", first_name: first_name, last_name: last_name, role: :student)
    SchoolMembership.create!(school: school, user: user, role: role, state: :active)
    user
  end

  def request_signers(verb, user:, cohort:, assignments: {})
    path = "/api/v1/cohorts/#{cohort.id}/email_role_assignments"
    token = user && { "sub" => user.clerk_id, "email" => user.email }
    headers = { "X-School-Slug" => @school.slug }
    headers["Authorization"] = "Bearer test_token" if user
    options = verb == :patch ? { params: { assignments: assignments }, as: :json } : {}
    ClerkAuth.stub(:verify, token) { public_send(verb, path, headers: headers, **options) }
  end

  def both_methods(user: @admin, cohort: @cohort)
    %i[get patch].each do |verb|
      request_signers(verb, user: user, cohort: cohort)
      yield
    end
  end

  def show(user: @admin)
    request_signers(:get, user: user, cohort: @cohort)
  end

  def update(assignments)
    request_signers(:patch, user: @admin, cohort: @cohort, assignments: assignments)
  end

  def role(key)
    response.parsed_body.fetch("roles").find { |item| item.fetch("role_key") == key }
  end
end
