require "test_helper"
require "csv"

class CohortGradeProgressExportTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.utc(2026, 11, 9, 12)
    curriculum = Curriculum.create!(name: "CSV course")
    @mod = curriculum.modules.create!(name: "Ruby", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = @mod.lessons.create!(title: "Arrays", position: 0, release_day: 0)
    @items = %w[First Second Third].each_with_index.map { |title, position| gradeable_item(@lesson, title, position) }
    @cohort = Cohort.create!(curriculum: curriculum, name: "CSV cohort", start_date: Date.current - 2,
      status: :active, settings: { time_zone: "America/New_York" })
    @other_cohort = Cohort.create!(curriculum: curriculum, name: "Other cohort", start_date: Date.current - 2, status: :active)
    @student = create_user("learner")
    @admin = create_user("admin", :admin)
    @teacher = create_user("assigned", :instructor)
    @unrelated = create_user("unrelated", :instructor)
    @assignment = CohortInstructorAssignment.create!(cohort: @cohort, user: @teacher)
    CohortInstructorAssignment.create!(cohort: @other_cohort, user: @unrelated)
    @enrollment = enroll(@student)
  end

  test "defaults off and the staff cohort response gates visibility" do
    as_user(@teacher) do
      get cohort_path, headers: auth_headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("cohort", "grade_progress_csv_available")
      assert_denied_export
      assert_equal "feature_disabled", response.parsed_body.fetch("code")
    end

    as_user(@admin) do
      patch "#{cohort_path}/feature_settings", params: { features: { grade_progress_csv: true } }, headers: auth_headers, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.dig("features", "grade_progress_csv")
      assert_equal false, response.parsed_body.dig("defaults", "grade_progress_csv")
    end

    as_user(@teacher) do
      get cohort_path, headers: auth_headers
      assert_response :success
      assert_equal true, response.parsed_body.dig("cohort", "grade_progress_csv_available")
      assert_not response.parsed_body.dig("cohort", "features").key?("grade_progress_csv")
    end
  end

  test "enabled export requires the current gradebook permission" do
    enable_export
    get csv_path
    assert_response :unauthorized

    [ @student, @unrelated ].each do |viewer|
      as_user(viewer) do
        get cohort_path, headers: auth_headers
        assert_response :forbidden
        assert_denied_export
        assert_not response.parsed_body.key?("code")
      end
    end

    as_user(@teacher) { assert_equal 3, download_csv.size }
    as_user(@admin) { assert_equal 3, download_csv.size }
    @assignment.destroy!
    as_user(@teacher) { assert_denied_export }
  end

  test "reconciles latest grades, progress, enrollment status and effective deadlines for only this cohort" do
    enable_export
    completed = enroll(create_user("alum"), status: :completed)
    elsewhere = enroll(@student, cohort: @other_cohort)
    old = submit(@enrollment, @items[0], grade: "R", feedback: "Earlier attempt")
    newest = submit(@enrollment, @items[0], grade: "B", feedback: "Published feedback",
      created_at: old.created_at, num_submissions: 2, graded_at: Time.iso8601("2026-11-08T02:03:04Z"))
    submit(@enrollment, @items[1], feedback: "Unpublished note", graded_at: newest.graded_at)
    submit(completed, @items[2], grade: "R", feedback: "Try again")
    submit(elsewhere, @items[2], grade: "A", feedback: "Other cohort")
    submit(@enrollment, @items[2], user: completed.user, grade: "C", feedback: "Wrong owner")
    submit(@enrollment, @items[2], enrollment: nil, grade: "A", feedback: "Unscoped historical record")

    draft = @mod.all_lessons.create!(title: "Draft", position: 1, release_day: 0, published: false)
    submit(@enrollment, gradeable_item(draft, "Unpublished item", 0), grade: "A")
    @lesson.content_blocks.create!(title: "Manual", block_type: :exercise, position: 3, submission_type: :manual_complete)

    deadline = Time.iso8601("2026-11-10T02:00:00Z")
    @cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: 1, submissions_close_at: deadline, created_by: @admin)
    @enrollment.learner_extensions.create!(scope: "lesson", lesson: @lesson, submissions_close_at: deadline + 1.day,
      reason: "Synthetic extension", granted_by: @admin, granted_at: Time.current)

    rows = as_user(@teacher) { download_csv }
    expected = [ @enrollment, completed ].product(@items)
    assert_equal expected.size, rows.size
    assert_equal expected.map { |enrollment, item| [ enrollment.id.to_s, item.id.to_s ] }, rows.map { |row| row.values_at("enrollment_id", "item_id") }
    records = Submission.where(enrollment_id: expected.map { |enrollment, _| enrollment.id }.uniq, content_block_id: @items.map(&:id))
    expected.zip(rows).each do |(enrollment, item), row|
      saved = records.where(enrollment_id: enrollment.id, content_block_id: item.id, user_id: enrollment.user_id).order(:created_at, :id).last
      assert_equal [ saved&.grade, saved&.num_submissions&.to_s ], row.values_at("grade", "attempt_number")
      assert_equal enrollment.status, row["enrollment_status"]
    end
    assert_equal %w[graded submitted missing missing missing redo_requested], rows.map { |row| row["status"] }
    assert_equal [ "Published feedback", nil, nil, nil, nil, "Try again" ], rows.map { |row| row["feedback"] }
    assert_nil rows[1]["graded_at_utc"]
    assert_equal [ "2026-11-08T02:03:04.000000+00:00", "2026-11-07T21:03:04.000000-05:00",
      "2026-11-11T02:00:00.000000+00:00", "2026-11-10T21:00:00.000000-05:00", "America/New_York" ],
      rows[0].values_at("graded_at_utc", "graded_at_cohort", "due_at_utc", "due_at_cohort", "cohort_time_zone")
    assert_equal "2026-11-09T21:00:00.000000-05:00", rows[3]["due_at_cohort"]
    assert_equal %w[in_progress 2 4 2 4 50.0], rows[0].values_at("lesson_progress_status",
      "lesson_steps_handed_in", "lesson_steps_total", "course_steps_handed_in", "course_steps_total", "course_progress_percent")
    assert_equal "0", rows[3]["course_steps_handed_in"]
  end

  test "neutralizes spreadsheet formula prefixes in text including names and feedback" do
    enable_export
    @student.update!(first_name: "=Learner", email: "+learner@example.invalid")
    @mod.update!(name: "-Module")
    @lesson.update!(title: "@Lesson")
    @items[0].update!(title: "\tItem")
    @items[1].update!(title: "\rItem")
    feedback = "=1+1, \"quoted\"\nSecond line"
    submit(@enrollment, @items[0], grade: "A", feedback: feedback)

    rows = as_user(@admin) { download_csv }
    assert_equal [ "'=Learner", "'+learner@example.invalid", "'-Module", "'@Lesson", "'\tItem", "'#{feedback}" ],
      rows[0].values_at("learner_name", "learner_email", "module_name", "lesson_title", "item_title", "feedback")
    assert_equal "'\rItem", rows[1]["item_title"]
  end

  private

  def as_user(user)
    @viewer = user
    yield
  ensure
    @viewer = nil
  end

  def auth_headers
    { "Authorization" => "Bearer test_token_#{@viewer.id}" }
  end

  def create_user(name, role = :student)
    User.create!(clerk_id: "csv_#{name}", email: "#{name}@example.invalid", first_name: name.capitalize, role: role)
  end

  def gradeable_item(lesson, title, position)
    lesson.content_blocks.create!(title: title, block_type: :exercise, position: position, submission_type: :text_submission)
  end

  def enroll(user, cohort: @cohort, status: :active)
    Enrollment.create!(user: user, cohort: cohort, status: status).tap do |enrollment|
      enrollment.module_assignments.find_or_create_by!(curriculum_module: @mod) { |assignment| assignment.unlocked = true }
    end
  end

  def submit(owner, item, **attributes)
    Submission.create!({ enrollment: owner, user: owner.user, content_block: item, text: "Synthetic answer" }.merge(attributes))
  end

  def enable_export
    @cohort.update!(settings: @cohort.settings.merge("features" => { "grade_progress_csv" => true }))
  end

  def cohort_path
    "/api/v1/cohorts/#{@cohort.id}"
  end

  def csv_path
    "#{cohort_path}/grade_progress.csv"
  end

  def assert_denied_export
    get csv_path, headers: auth_headers
    assert_response :forbidden
    assert_equal "application/json", response.media_type
    assert_nil response.headers["Content-Disposition"]
  end

  def download_csv
    get csv_path, headers: auth_headers
    assert_response :success
    assert_equal "text/csv", response.media_type
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal %(attachment; filename="cohort-#{@cohort.id}-grades.csv"), response.headers["Content-Disposition"]
    assert response.body.start_with?("\uFEFF")
    CSV.parse(response.body.delete_prefix("\uFEFF"), headers: true)
  end
end
