require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

class CohortEmailEnrollmentCaptureTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME

  setup do
    @threads = []
    @prefix = "email-enrollment-#{SecureRandom.hex(4)}"
    @env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", KEY_ENV)
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: School::CSG_TIME_ZONE) unless School.csg
    @schools = %w[east west].map { |side| School.create!(slug: "#{@prefix}-#{side}", name: side.capitalize, time_zone: "UTC") }
    ENV["ACTIVE_SCHOOL_SLUGS"] = @schools.map(&:slug).join(",")
    ENV[KEY_ENV] = { current: "test", keys: { test: "ab" * 32 } }.to_json
    @admins, @cohorts = @schools.map do |school|
      admin = account("admin-#{school.id}")
      SchoolMembership.create!(school:, user: admin, role: "admin", state: "active")
      SchoolSetting.create!(school_id: school.id, features: { "cohort_emails" => true })
      curriculum = Curriculum.create!(school_id: school.id, name: "Email enrollment curriculum")
      [ admin, Cohort.create!(school_id: school.id, curriculum:, name: "Email enrollment", start_date: 1.week.from_now.to_date) ]
    end.transpose
  end

  teardown do
    finish_test_threads(@threads)
    ids = Array(@schools).map(&:id)
    CohortEmailTriggerEvent.where(school_id: ids).delete_all
    Array(@cohorts).each(&:destroy!)
    Curriculum.where(school_id: ids).destroy_all
    SchoolMembership.where(school_id: ids).delete_all
    SchoolAuditEvent.where(school_id: ids).delete_all
    SchoolSetting.where(school_id: ids).delete_all
    School.where(id: ids).delete_all
    delete_test_users(User.where("email LIKE ?", "#{@prefix}-%@example.test").to_a)
    if @created_csg
      SchoolAuditEvent.where(school_id: @created_csg.id).delete_all
      @created_csg.delete
    end
    %w[ACTIVE_SCHOOL_SLUGS].push(KEY_ENV).each { |key| ENV[key] = @env[key] } if @env
  end

  test "single enrollment records once and restoring or importing it cannot trigger a second welcome" do
    learner = account("single")
    SchoolMembership.create!(school: @schools.first, user: learner, role: "student", state: "active")
    cohort = @cohorts.first
    verified do
      post "/api/v1/cohorts/#{cohort.id}/enrollments", params: { user_id: learner.id }, headers: headers(0), as: :json
      assert_response :created
      enrollment = cohort.enrollments.sole
      event = CohortEmailTriggerEvent.where(cohort_id: cohort.id).sole
      assert_equal [ "first_enrollment", learner.id ], event.values_at(:kind, :recipient_user_id)
      assert_match(/\Atest:[0-9a-f]{64}\z/, event.source_key)

      patch "/api/v1/enrollments/#{enrollment.id}", params: { status: "dropped" }, headers: headers(0), as: :json
      assert_response :ok
      post bulk_path(0), params: { rows: [ { email: learner.email } ] }, headers: headers(0), as: :json
      assert_response :ok
      assert_equal "previously_dropped", response.parsed_body.fetch("results").sole["status"]
      patch "/api/v1/enrollments/#{enrollment.id}", params: { status: "active" }, headers: headers(0), as: :json
      assert_response :ok
      assert_equal event.id, CohortEmailTriggerEvent.where(cohort_id: cohort.id).sole.id
    end
  end

  test "off-school enrollment remains available without a key ring and enabling cannot capture an older reimport" do
    school = @schools.first
    setting = SchoolSetting.find_by!(school_id: school.id)
    setting.update!(features: { "cohort_emails" => false })
    configured_key = ENV.delete(KEY_ENV)
    rows = [ { email: "#{@prefix}-disabled@example.test" } ]
    verified do
      post bulk_path(0), params: { rows: }, headers: headers(0), as: :json
      assert_response :ok
      assert_equal "enrolled", response.parsed_body.fetch("results").sole["status"]
      assert_empty CohortEmailTriggerEvent.where(school_id: school.id)

      ENV[KEY_ENV] = configured_key
      setting.update!(features: { "cohort_emails" => true })
      post bulk_path(0), params: { rows: }, headers: headers(0), as: :json
      assert_response :ok
      assert_equal "already_enrolled", response.parsed_body.fetch("results").sole["status"]
      assert_empty CohortEmailTriggerEvent.where(school_id: school.id)
    end
  end

  test "two schools enrolling the same initially missing addresses in reverse order commit both batches" do
    emails = [ "alpha", "zulu" ].map { |name| "#{@prefix}-#{name}@example.test" }
    ready = Queue.new
    resume = Queue.new
    sql = Queue.new
    barrier = lambda do |*, payload|
      next unless Thread.current[:enrollment_capture_worker]

      statement = payload.fetch(:sql)
      sql << [ Thread.current[:enrollment_capture_worker], statement ]
      next unless !Thread.current[:resolved_enrollment_emails] && statement.match?(/LOWER\(.*email.*\).* IN \(/i)

      Thread.current[:resolved_enrollment_emails] = true
      ready << true
      resume.pop
    end
    verified do
      ActiveSupport::Notifications.subscribed(barrier, "sql.active_record") do
        threads = [ emails, emails.reverse ].each_with_index.map do |addresses, index|
          in_thread do
            Thread.current[:enrollment_capture_worker] = index
            session = open_session
            session.post bulk_path(index), params: { rows: addresses.map { |email| { email: "  #{email.upcase}  " } } }, headers: headers(index), as: :json
            [ session.response.status, session.response.parsed_body ]
          end
        end
        2.times { Timeout.timeout(15) { ready.pop } }
        2.times { resume << true }
        threads.each_with_index do |thread, index|
          status, body = Timeout.timeout(25) { thread.value }
          assert_equal 200, status, body.inspect
          assert_equal %w[enrolled enrolled], body.fetch("results").pluck("status")
          assert_equal(index.zero? ? emails : emails.reverse, body.fetch("results").pluck("email"))
        end
      end
    end
    assert_equal 2, User.where(email: emails).count
    @cohorts.each do |cohort|
      assert_equal 2, cohort.enrollments.count
      assert_equal 2, CohortEmailTriggerEvent.where(cohort_id: cohort.id, kind: "first_enrollment").count
    end
    statements = []
    statements << sql.pop until sql.empty?
    statements.group_by(&:first).each_value do |worker|
      queries = worker.map(&:last)
      assert_equal 1, queries.count { |statement| statement.match?(/FROM "users".*ORDER BY "users"\."id" ASC FOR UPDATE/) }
      insertions = queries.grep(/INSERT INTO "users".*ON CONFLICT \("email"\) DO NOTHING/)
      assert_equal 2, insertions.size
      assert_operator queries.index(insertions.last), :<, queries.index { |statement| statement.match?(/FROM "users".*ORDER BY "users"\."id" ASC FOR UPDATE/) }
    end
  ensure
    2.times { resume << true } if resume
  end

  private

  def account(name)
    User.create!(email: "#{@prefix}-#{name}@example.test", clerk_id: "#{@prefix}-#{name}")
  end

  def bulk_path(index)
    "/api/v1/cohorts/#{@cohorts[index].id}/enrollments/bulk"
  end

  def headers(index)
    { "Authorization" => "Bearer #{@admins[index].clerk_id}", "X-School-Slug" => @schools[index].slug }
  end

  def verified(&block)
    verify = ->(token) { @admins.find { |admin| admin.clerk_id == token }&.then { |admin| { "sub" => admin.clerk_id, "email" => admin.email } } }
    ClerkAuth.stub(:verify, verify, &block)
  end
end
