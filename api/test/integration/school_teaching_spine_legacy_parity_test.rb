require "test_helper"

class SchoolTeachingSpineLegacyParityTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "flag-off CSG bytes survive equivalent memberships, other-school roles and stale selectors" do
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
        [ :patch, "/api/v1/lesson_assignments/#{lesson_assignment.id}", teacher, { unlocked: true } ]
      ]

      baseline = legacy_responses(requests)
      assert_equal "self_paced", JSON.parse(baseline[14][1]).dig("outline", "mode")
      other = School.create!(name: "Other school", slug: "other", time_zone: "UTC")
      [ admin, student, teacher ].each do |user|
        school.school_memberships.create!(user: user, role: user.role, state: :active)
      end
      other.school_memberships.create!(user: admin, role: :student, state: :revoked)
      other.school_memberships.create!(user: student, role: :admin, state: :active)
      assert_equal baseline, legacy_responses(requests, selector: "stale-school")
    end
  end

  private

  def legacy_responses(requests, selector: nil)
    requests.map do |method, path, user, params|
      headers = { "Authorization" => "Bearer #{user.clerk_id}" }
      headers["X-School-Slug"] = selector if selector
      public_send(method, path, headers: headers, params: params, as: :json)
      assert_response :ok, "#{method} #{path}"
      [ response.status, response.body.dup ]
    end
  end
end
