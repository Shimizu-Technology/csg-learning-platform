require "test_helper"

# Captured on origin/fix/hafa-school-context-helpers at 54cda9e95a3bd86a71d67585100815144462aa64
# (PR #455, the base of Wave 2 slice 7). To regenerate, export that commit into
# a disposable scratch directory (git archive <sha> api docs | tar -x -C "$scratch"),
# copy this test to the same path inside "$scratch/api", assert and print both
# DATABASE_URL and PRIMARY_DATABASE_URL for a unique local test DB, then run
# RAILS_ENV=test bin/rails db:schema:load and:
# CAPTURE_RECORDS_AND_DASHBOARD_GOLDENS=/absolute/path/to/school_records_and_dashboard_legacy.json \
#   bin/rails test test/integration/school_records_and_dashboard_legacy_parity_test.rb
# Point the output at api/test/fixtures in the PR worktree, update the baseline
# SHA above, and drop the disposable database. CI reads the committed fixture.
class SchoolRecordsAndDashboardLegacyParityTest < ActionDispatch::IntegrationTest
  # x-maintenance-mode reports the platform maintenance switch on every response; maintenance_mode_test covers it.
  VOLATILE_HEADERS = %w[x-request-id x-runtime date x-maintenance-mode].freeze
  SEQUENCE_TABLES = %w[activity_events notifications progresses].freeze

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

  test "flag-off CSG Today, search, records, activity, insights and grade CSV bytes survive memberships, other-school roles and stale selectors" do
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(id: 47001, email: "parity-r-admin@example.test", clerk_id: "parity-r-admin", role: :admin, first_name: "Parity", last_name: "Admin")
      teacher = User.create!(id: 47002, email: "parity-r-teacher@example.test", clerk_id: "parity-r-teacher", role: :instructor, first_name: "Parity", last_name: "Teacher")
      student = User.create!(id: 47003, email: "parity-r-student@example.test", clerk_id: "parity-r-student", role: :student, first_name: "Parity", last_name: "Learner")
      student2 = User.create!(id: 47004, email: "parity-r-student2@example.test", clerk_id: "parity-r-student2", role: :student, first_name: "Second", last_name: "Learner")
      other = School.create!(id: 47501, name: "Other school", slug: "other-r", time_zone: "UTC")

      setting = SchoolSetting.current
      setting.update!(features: setting.features.merge("grade_progress_csv" => true))
      curriculum = Curriculum.create!(id: 47101, name: "Parity Records Curriculum", description: "Parity course", status: :active)
      mod = curriculum.modules.create!(id: 47201, name: "Parity Week", description: "First week", position: 0, day_offset: 0, schedule_days: "daily")
      lesson = mod.all_lessons.create!(id: 47301, title: "Parity Loops", lesson_type: :exercise, position: 0, release_day: 0, published: true)
      rubric = curriculum.rubrics.create!(id: 47401, title: "Parity Rubric", rubric_criteria_attributes: [ { title: "Clarity", description: "Clear code", position: 0 } ])
      rubric.rubric_criteria.sole.update_columns(id: 47402)
      exercise = lesson.content_blocks.create!(id: 47501, block_type: :exercise, position: 0, title: "Parity Exercise",
        body: "Write a loop", filename: "loop.rb", submission_type: :text_submission, rubric: rubric)
      lesson.content_blocks.create!(id: 47502, block_type: :text, position: 1, title: "Parity Reading", body: "Read this")
      cohort = Cohort.create!(id: 47601, name: "Parity Cohort", curriculum: curriculum, start_date: Date.new(2026, 11, 2), status: :active,
        settings: { "features" => { "grade_progress_csv" => true } })
      cohort.cohort_instructor_assignments.create!(id: 47651, user: teacher)
      enrollment = cohort.enrollments.create!(id: 47701, user: student, status: :active, enrolled_at: Time.utc(2026, 11, 2))
      enrollment.module_assignments.create!(id: 47751, curriculum_module: mod, unlocked: true)
      enrollment2 = cohort.enrollments.create!(id: 47702, user: student2, status: :active, enrolled_at: Time.utc(2026, 11, 2))
      enrollment2.module_assignments.create!(id: 47752, curriculum_module: mod, unlocked: true)
      submission = Submission.create!(id: 47801, user: student, enrollment: enrollment, content_block: exercise, text: "parity loop answer")
      graded = Submission.create!(id: 47802, user: student2, enrollment: enrollment2, content_block: exercise, text: "second parity answer")
      graded.update_columns(grade: "A", feedback: "Nice", graded_by_id: teacher.id, graded_at: Time.utc(2026, 11, 20))
      help = HelpRequest.create!(id: 47901, student: student, cohort: cohort, context_type: :lesson, context_source: :primary, context_id: lesson.id,
        context_label: "Parity Loops", context_path: "/lessons/#{lesson.id}", category: :concept, message: "Parity help please")
      ActivityEvent.create!(id: 47951, event_type: "submission_created", actor: student, subject_user: student, cohort: cohort, record_type: "Submission", record_id: submission.id)
      ActivityEvent.create!(id: 47952, event_type: "account_signed_in", actor: student, subject_user: student)
      ActivityEvent.create!(id: 47953, event_type: "submission_graded", actor: teacher, subject_user: student2, cohort: cohort, record_type: "Submission", record_id: graded.id)

      requests = [
        [ :get, "/api/v1/dashboard", admin, :ok ],
        [ :get, "/api/v1/dashboard?cohort_id=#{cohort.id}", teacher, :ok ],
        [ :get, "/api/v1/dashboard", teacher, :ok ],
        [ :get, "/api/v1/dashboard", student, :ok ],
        [ :get, "/api/v1/dashboard?cohort_id=#{cohort.id}", student, :ok ],
        [ :get, "/api/v1/search?q=parity", admin, :ok ],
        [ :get, "/api/v1/search?q=learner", teacher, :ok ],
        [ :get, "/api/v1/search?q=parity", student, :ok ],
        [ :get, "/api/v1/records/student/#{student.id}/summary?cohort_id=#{cohort.id}", admin, :ok ],
        [ :get, "/api/v1/records/lesson/#{lesson.id}/summary", teacher, :ok ],
        [ :get, "/api/v1/records/lesson/#{lesson.id}/summary", student, :ok ],
        [ :get, "/api/v1/records/cohort/#{cohort.id}/summary", teacher, :ok ],
        [ :get, "/api/v1/records/submission/#{submission.id}/related", teacher, :ok ],
        [ :get, "/api/v1/records/help_request/#{help.id}/related", admin, :ok ],
        [ :get, "/api/v1/records/student/#{student.id}/related?cohort_id=#{cohort.id}", admin, :ok ],
        [ :get, "/api/v1/records/cohort/#{cohort.id}/related", admin, :ok ],
        [ :get, "/api/v1/records/lesson/#{lesson.id}/related", teacher, :ok ],
        [ :get, "/api/v1/records/lesson/#{lesson.id}/related?cohort_id=#{cohort.id}", student, :ok ],
        [ :get, "/api/v1/records/curriculum/#{curriculum.id}/usage", admin, :ok ],
        [ :get, "/api/v1/records/module/#{mod.id}/usage", teacher, :ok ],
        [ :get, "/api/v1/records/lesson/#{lesson.id}/usage", admin, :ok ],
        [ :get, "/api/v1/records/rubric/#{rubric.id}/detail", teacher, :ok ],
        [ :get, "/api/v1/records/activity_event/47953/detail", admin, :ok ],
        [ :get, "/api/v1/records/activity_event/47952/detail", teacher, :not_found ],
        [ :get, "/api/v1/activity_events?feed=school", admin, :ok ],
        [ :get, "/api/v1/activity_events?feed=cohort&cohort_id=#{cohort.id}", teacher, :ok ],
        [ :get, "/api/v1/activity_events?user_id=#{student.id}", teacher, :ok ],
        [ :get, "/api/v1/activity_events", student, :ok ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/learning_insights", teacher, :ok ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/learning_insights?user_id=#{student.id}", admin, :ok ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/grade_progress.csv", teacher, :ok ],
        [ :patch, "/api/v1/dashboard/start_here", student, :ok, { cohort_id: cohort.id } ]
      ]

      baseline = legacy_responses(requests)
      [ admin, teacher, student, student2 ].each do |user|
        school.school_memberships.create!(user: user, role: user.role, state: :active)
      end
      other.school_memberships.create!(user: admin, role: :student, state: :revoked)
      other.school_memberships.create!(user: student, role: :admin, state: :active)
      stale_selector = legacy_responses(requests, selector: "stale-school")

      if (output = ENV["CAPTURE_RECORDS_AND_DASHBOARD_GOLDENS"]).present?
        File.write(output, JSON.pretty_generate(baseline) + "\n")
      end
      golden_path = output.presence || Rails.root.join("test/fixtures/school_records_and_dashboard_legacy.json")
      expected = JSON.parse(File.read(golden_path))
      assert_equal expected.size, baseline.size
      requests.each_with_index do |(method, path), idx|
        assert_equal expected[idx], baseline[idx], "#{method} #{path}"
        assert_equal expected[idx], stale_selector[idx], "#{method} #{path} with memberships and stale selector"
      end
    end
  end

  private

  def legacy_responses(requests, selector: nil)
    captured = nil
    reset_deterministic_sequences!
    ActiveRecord::Base.transaction(requires_new: true) do
      captured = requests.map do |method, path, user, expected_status, params|
        headers = { "Authorization" => "Bearer #{user.clerk_id}" }
        headers["X-School-Slug"] = selector if selector
        public_send(method, path, headers: headers, params: params, as: (:json if params))
        assert_response expected_status, "#{method} #{path}"
        [ response.status, response.body.dup, normalized_headers(response) ]
      end
      raise ActiveRecord::Rollback
    end
    captured
  end

  def reset_deterministic_sequences!
    conn = ActiveRecord::Base.connection
    SEQUENCE_TABLES.each do |table|
      max_id = conn.select_value("SELECT COALESCE(MAX(id), 0) FROM #{conn.quote_table_name(table)}").to_i
      seq = conn.default_sequence_name(table, "id")
      conn.execute("SELECT setval(#{conn.quote(seq)}, #{max_id > 0 ? max_id : 1}, #{max_id > 0})")
    end
  end

  def normalized_headers(resp)
    resp.headers.to_h.reject { |key, _| VOLATILE_HEADERS.include?(key.downcase) }.sort.to_h
  end
end
