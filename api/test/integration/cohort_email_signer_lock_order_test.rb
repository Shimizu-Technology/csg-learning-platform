require "test_helper"
require "minitest/mock"
require_relative "../support/lock_wait_helpers"

class CohortEmailSignerLockOrderTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include LockWaitHelpers
  include NonTransactionalTestCleanup

  setup do
    Rails.application.eager_load!
    @original_env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "RESEND_FROM_EMAIL")
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: "UTC") unless School.csg
    slug = "signer-race-#{SecureRandom.hex(4)}"
    @school = School.create!(slug: slug, name: "Signer Race School", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = slug
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    SchoolSetting.create!(school_id: @school.id, cohort_email_reply_to: "help@example.test", features: { "cohort_emails" => true })
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Signer race curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Signer race cohort",
      start_date: Date.new(2026, 1, 5), status: :active)
    @admin, @signer = %w[editor signer].map do |role|
      user = User.create!(clerk_id: "#{slug}-#{role}", email: "#{slug}-#{role}@example.test", role: :student)
      @school.school_memberships.create!(user: user, role: :admin, state: :active)
      user
    end
  end

  teardown do
    finish_test_threads(@writer)
    %w[ACTIVE_SCHOOL_SLUGS RESEND_FROM_EMAIL].each { |key| ENV[key] = @original_env[key] }
    if @school
      Cohort.where(school_id: @school.id).delete_all
      Curriculum.where(school_id: @school.id).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      SchoolSetting.where(school_id: @school.id).delete_all
      SchoolMembership.where(school_id: @school.id).delete_all
      @school.delete
    end
    delete_test_users(@admin, @signer)
    if @created_csg
      SchoolAuditEvent.where(school_id: @created_csg.id).delete_all
      @created_csg.delete
    end
  end

  test "signer save can wait on a user while the holder locks the cohort" do
    headers = { "X-School-Slug" => @school.slug, "Authorization" => "Bearer test_token" }
    path = "/api/v1/cohorts/#{@cohort.id}/email_role_assignments"
    token = { "sub" => @admin.clerk_id, "email" => @admin.email }
    ClerkAuth.stub(:verify, token) do
      get path, headers: headers
      assert_response :ok
      revision = response.parsed_body.fetch("revision")
      writer_session = open_session

      User.with_connection do |connection|
        User.transaction do
          connection.execute("SET LOCAL lock_timeout = '5s'")
          @signer.lock!("FOR NO KEY UPDATE")
          holder_pid = connection.select_value("SELECT pg_backend_pid()").to_i
          @writer = Thread.new do
            Thread.current.report_on_exception = false
            User.with_connection(prevent_permanent_checkout: true) do
              writer_session.patch path, headers: headers, as: :json, params: {
                revision: revision, assignments: { program_lead: { staff_user_id: @signer.id } }
              }
            end
          end

          ActiveSupport::Dependencies.interlock.permit_concurrent_loads do
            wait_for_lock_waiters(holder_pid, workers: [ @writer ], timeout: 10)
            @cohort.lock!("FOR NO KEY UPDATE")
          end
        end
      end

      assert @writer.join(10), "Signer save did not finish after the user lock was released"
      assert_equal 200, writer_session.response.status, writer_session.response.body
      assert_equal @signer.id, CohortEmailRoleAssignment.find_by!(cohort: @cohort, role_key: "program_lead").staff_user_id
    end
  end
end
