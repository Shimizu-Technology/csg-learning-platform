require "test_helper"

class SchoolTeachingSpineLegacyParityTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @old_details = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @old_details
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  GOLDENS = Rails.root.join("test/fixtures/school_teaching_spine_legacy.json")
  VOLATILE_HEADERS = %w[x-request-id x-runtime date].freeze
  TRACKED_WRITES = {
    User => %i[id email invite_delivery_status], Enrollment => %i[id user_id cohort_id status joined_at],
    Cohort => %i[id name curriculum_id], ModuleAssignment => %i[id enrollment_id module_id unlocked],
    LessonAssignment => %i[id enrollment_id lesson_id unlocked],
    CohortModuleSubmissionWindow => %i[id cohort_id module_id submissions_close_at],
    Notification => %i[id user_id actor_id notifiable_type notifiable_id]
  }.freeze

  %w[no_memberships csg_memberships].each do |scenario|
    test "flag off matches main with #{scenario}" do
      check_scenario(scenario)
    end
  end

  private

  def check_scenario(scenario)
    restart_fixture_sequences
    original_clerk = ClerkInvitationService.instance_method(:configured?)
    ClerkInvitationService.define_method(:configured?) { false }
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(email: "admin@example.test", clerk_id: "parity-admin", role: :admin)
      student = User.create!(email: "student@example.test", clerk_id: "parity-student", role: :student)
      teacher = User.create!(email: "teacher@example.test", clerk_id: "parity-teacher", role: :instructor)
      curriculum = Curriculum.create!(name: "Self-paced curriculum")
      mod = curriculum.modules.create!(name: "Week one")
      lesson = mod.lessons.create!(title: "First lesson")
      lesson.content_blocks.create!(block_type: :text, title: "Read this")
      cohort = Cohort.create!(name: "CSG self-paced", curriculum: curriculum, start_date: Date.current - 2, course_delivery: :self_paced)
      cohort.cohort_instructor_assignments.create!(user: teacher)
      cohort.update!(support_instructor: teacher)
      enrollment = cohort.enrollments.create!(user: student)
      enrollment.mark_joined!
      mod_assignment = enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
      lesson_assignment = enrollment.lesson_assignments.create!(lesson: lesson, unlocked: true)
      cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1,
        submissions_close_at: "2026-12-02T00:00:00Z", created_by: admin, updated_by: admin)
      pending = User.create!(email: "invite@example.test", clerk_id: "pending_fixture", role: :student)
      foreign_bulk = User.create!(email: "foreign-bulk@example.test", clerk_id: "foreign-bulk", role: :student)
      foreign_single = User.create!(email: "foreign-single@example.test", clerk_id: "foreign-single", role: :student)
      if scenario == "csg_memberships"
        other = School.create!(name: "Other school", slug: "other", time_zone: "UTC")
        [ admin, student, teacher ].each do |user|
          school.school_memberships.create!(user: user, role: user.role, state: :active)
        end
        school.school_memberships.create!(user: pending, role: :student, state: :pending)
        [ foreign_bulk, foreign_single ].each do |user|
          other.school_memberships.create!(user: user, role: :student, state: :active)
        end
      end
      course = "/api/v1/cohorts/#{cohort.id}"
      learner = "/api/v1/enrollments/#{enrollment.id}"
      requests = [
        [ :get, "/api/v1/cohorts", admin ],
        [ :get, "/api/v1/cohorts/accessible", student ],
        [ :get, course, teacher ],
        [ :get, "#{course}/home", admin ],
        [ :get, "#{course}/home", student ],
        [ :get, "#{course}/student_view", teacher ],
        [ :post, "#{course}/setup_readiness", admin, { curriculum_id: curriculum.id } ],
        [ :get, "#{course}/instructor_assignments", admin ],
        [ :get, "#{course}/enrollments", admin ],
        [ :get, learner, admin ],
        [ :get, "#{learner}/module_assignments", teacher ],
        [ :get, "/api/v1/module_assignments/#{mod_assignment.id}", teacher ],
        [ :get, "#{learner}/lesson_assignments", teacher ],
        [ :get, "/api/v1/lesson_assignments/#{lesson_assignment.id}", teacher ],
        [ :get, "/api/v1/course_outline", student ],
        [ :patch, "#{course}/modules/#{mod.id}/submission_windows", admin, { windows: [ { week_number: 1, submissions_close_at: "2026-12-02T00:00:00Z" } ] } ],
        [ :patch, "/api/v1/module_assignments/#{mod_assignment.id}", teacher, { unlocked: true } ],
        [ :patch, "/api/v1/lesson_assignments/#{lesson_assignment.id}", teacher, { unlocked: true } ],
        [ :post, "#{course}/enrollments/bulk", admin, { rows: [ { email: "new@example.test" } ], send_invite: true } ],
        [ :post, "#{course}/enrollments", admin, { user_id: pending.id, send_invite: true } ],
        [ :post, "#{course}/enrollments/bulk", admin, { rows: [ { email: pending.email } ], dispatch_only: true, send_invite: true } ],
        [ :post, "#{course}/enrollments/bulk", admin, { rows: [ { email: "missing@example.test" } ], dispatch_only: true } ],
        [ :post, "/api/v1/cohorts", admin, { name: "Another cohort", curriculum_id: curriculum.id, start_date: Date.current.iso8601 } ],
        [ :post, "#{learner}/module_assignments", teacher, { module_id: mod.id, unlocked: false } ],
        [ :post, "#{learner}/lesson_assignments", teacher, { lesson_id: lesson.id, unlocked: false } ],
        [ :get, "/api/v1/cohorts/999999", teacher ],
        [ :post, "#{course}/enrollments", admin, { user_id: 999999 } ],
        [ :post, "#{course}/enrollments/bulk", admin, { rows: [ { email: foreign_bulk.email } ] } ],
        [ :post, "#{course}/enrollments", admin, { user_id: foreign_single.id } ]
      ]

      actual = requests.map { |method, path, actor, params| capture_request(method, path, actor, params) }
      if ENV["CAPTURE_TEACHING_SPINE_GOLDENS"]
        assert actual.any?
        File.write(File.join(ENV.fetch("CAPTURE_TEACHING_SPINE_GOLDENS"), "#{scenario}.json"), JSON.pretty_generate(actual) + "\n")
      else
        expected = JSON.parse(GOLDENS.read).fetch(scenario)
        if scenario == "csg_memberships"
          # Main enrolls both foreign-only users. The reviewed isolation change
          # refuses those two requests, leaving all tracked rows untouched.
          foreign_bulk_result = [ { row: 1, email: foreign_bulk.email, status: "error", error: "Learner not found" } ]
          body = JSON.generate(results: foreign_bulk_result)
          bulk_headers = expected[-2].fetch("headers").merge(
            "etag" => %(W/"#{Digest::SHA256.hexdigest(body)[0, 32]}"),
            "content-length" => body.bytesize.to_s
          )
          expected[-2] = { "status" => 200, "headers" => bulk_headers, "body" => body, "writes" => {} }
          expected[-1] = expected[-3]
        end
        assert_equal expected.size, actual.size
        requests.zip(expected, actual).each do |request, golden, observed|
          assert_equal golden, observed, "#{scenario} #{request[0]} #{request[1]} #{request[3]}"
        end
      end
    end
  ensure
    ClerkInvitationService.define_method(:configured?, original_clerk) if original_clerk
  end

  def restart_fixture_sequences
    connection = ApplicationRecord.connection
    # RESTART is transactional. Rollback restores each worker database's
    # sequences, and raw response bytes can retain real IDs and ETags.
    %w[users curricula modules lessons content_blocks cohorts enrollments
       cohort_instructor_assignments cohort_module_submission_windows
       module_assignments lesson_assignments workspaces channels notifications].each do |table|
      connection.execute("ALTER SEQUENCE #{connection.quote_table_name("#{table}_id_seq")} RESTART WITH 900001")
    end
  end

  def capture_request(method, path, actor, params)
    before = write_snapshot
    public_send(method, path, headers: { "Authorization" => "Bearer #{actor.clerk_id}", "X-School-Slug" => "stale-school" },
      params: params, as: :json)
    changed = write_snapshot.reject { |name, rows| rows == before.fetch(name) }
    {
      "status" => response.status,
      "headers" => response.headers.to_h.transform_keys(&:downcase).except(*VOLATILE_HEADERS).sort.to_h,
      "body" => response.body,
      "writes" => changed
    }.as_json
  end

  def write_snapshot
    TRACKED_WRITES.to_h { |model, columns| [ model.name, model.where(id: 900001..).order(:id).pluck(*columns) ] }
  end
end
