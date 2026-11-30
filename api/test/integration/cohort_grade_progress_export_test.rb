require "test_helper"
require "csv"
require_relative "../support/query_counter"

class CohortGradeProgressExportTest < ActionDispatch::IntegrationTest
  include QueryCounter

  setup do
    travel_to Time.utc(2026, 11, 9, 12)
    curriculum = Curriculum.create!(name: "CSV course")
    @mod = curriculum.modules.create!(name: "Ruby", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = @mod.lessons.create!(title: "Arrays", position: 0, release_day: 0)
    @items = %w[First Second Third].each_with_index.map { |title, position| gradeable_item(@lesson, title, position) }
    @cohort = Cohort.create!(curriculum: curriculum, name: "CSV Cohort", start_date: Date.current - 16, status: :active)
    @other_cohort = Cohort.create!(curriculum: curriculum, name: "Other cohort", start_date: Date.current - 2, status: :active)
    @student = create_user("learner")
    @admin = create_user("admin", :admin)
    @teacher = create_user("assigned", :instructor)
    @unrelated = create_user("unrelated", :instructor)
    @assignment = CohortInstructorAssignment.create!(cohort: @cohort, user: @teacher)
    CohortInstructorAssignment.create!(cohort: @other_cohort, user: @unrelated)
    @enrollment = enroll(@student)
  end

  test "the school and cohort must both opt in and cohort show and update agree" do
    as_user(@teacher) do
      assert_cohort_capability false
      assert_denied_export
      assert_equal "feature_disabled", response.parsed_body.fetch("code")
    end

    as_user(@admin) do
      set_features "#{cohort_path}/feature_settings", true
      assert_equal false, response.parsed_body.dig("features", "grade_progress_csv")
      assert_equal false, response.parsed_body.dig("defaults", "grade_progress_csv")
      assert_cohort_capability false, update: true

      set_features "#{cohort_path}/feature_settings", nil
      set_features "/api/v1/feature_settings", true
      assert_cohort_capability false
      assert_denied_export

      set_features "#{cohort_path}/feature_settings", true
      assert_cohort_capability true, update: true
      assert_cohort_capability true
      assert_not response.parsed_body.dig("cohort", "features").key?("grade_progress_csv")
      get "/api/v1/cohorts/#{@other_cohort.id}", headers: auth_headers
      assert_response :success
      assert_equal false, response.parsed_body.dig("cohort", "grade_progress_csv_available")
    end

    as_user(@teacher) { assert_cohort_capability true }
    as_user(@admin) { set_features "/api/v1/feature_settings", false }
    as_user(@teacher) { assert_denied_export }
  end

  test "enabled export requires the current gradebook permission and audits authorized requests" do
    enable_export
    get csv_path
    assert_response :unauthorized

    audit = ActivityEvent.where(event_type: %w[grade_progress_exported grade_progress_exported_with_former_learners])
    [ @student, @unrelated ].each do |viewer|
      as_user(viewer) do
        get cohort_path, headers: auth_headers
        assert_response :forbidden
        assert_denied_export
        assert_not response.parsed_body.key?("code")
        assert_denied_export(params: { include_former_learners: "1" })
      end
    end
    assert_empty audit

    [ @teacher, @admin ].each do |viewer|
      assert_difference -> { audit.where(actor: viewer, subject_user: viewer, cohort: @cohort).count }, 1 do
        as_user(viewer) { assert_equal 3, download_csv.size }
      end
    end
    @assignment.destroy!
    assert_no_difference -> { audit.count } do
      as_user(@teacher) { assert_denied_export }
    end
  end

  test "default and explicit off exports exclude archived learners and audit the default roster" do
    enable_export
    former = enroll(create_user("former"), status: :dropped)
    former.user.archive!
    audit = ActivityEvent.where(event_type: "grade_progress_exported", actor: @admin, cohort: @cohort)

    as_user(@admin) do
      [ {}, { include_former_learners: "" }, { include_former_learners: "0" } ].each do |params|
        assert_difference -> { audit.where(evidence: "server_record").count }, 1 do
          assert_equal [ @enrollment.id.to_s ], download_csv(params: params).map { |row| row["Enrollment ID"] }.uniq
        end
      end
    end
    as_user(@teacher) do
      assert_equal [ @enrollment.id.to_s ], download_csv(params: { include_former_learners: "0" }).map { |row| row["Enrollment ID"] }.uniq
    end
  end

  test "admins can include and audit archived learners only from the requested cohort" do
    enable_export
    former = enroll(create_user("former"))
    former.user.update!(first_name: "=Former", archived_at: Time.current)
    other = enroll(create_user("elsewhere"), cohort: @other_cohort)
    other.user.archive!
    submit(former, @items[0], grade: "A", feedback: "+Former feedback")

    rows = as_user(@admin) { download_csv(params: { include_former_learners: "1" }) }
    assert_equal [ former.id.to_s, @enrollment.id.to_s ].sort, rows.map { |row| row["Enrollment ID"] }.uniq.sort
    former_rows = rows.select { |row| row["Enrollment ID"] == former.id.to_s }
    assert_equal [ "'=Former", "Archived", "A", "'+Former feedback" ], former_rows.first.values_at("Learner", "Enrollment status", "Grade", "Feedback")
    assert_equal [ "Archived" ], former_rows.map { |row| row["Enrollment status"] }.uniq
    assert former_rows.all? { |row| row.values_at("Behind", "Weeks behind") == [ nil, nil ] }
    assert_equal [ "Active" ], rows.filter_map { |row| row["Enrollment status"] if row["Enrollment ID"] == @enrollment.id.to_s }.uniq
    type = "grade_progress_exported_with_former_learners"
    event = ActivityEvent.find_by!(event_type: type, actor: @admin, cohort: @cohort)
    assert_equal "server_record", event.evidence
    as_user(@admin) do
      get "/api/v1/activity_events", params: { feed: "cohort", cohort_id: @cohort.id, event_type: type }, headers: auth_headers
      assert_response :success
      feed_event = response.parsed_body.fetch("activity_events").sole
      assert_equal [ event.id, type, "server_record", @cohort.id ], feed_event.values_at("id", "event_type", "evidence", "cohort_id")
    end
  end

  test "both exports exclude active and archived learners with pending processing or completed deletion requests" do
    enable_export
    eligible = {}
    [ false, true ].product(DataDeletionRequest.statuses.keys).each do |archived, status|
      enrollment = enroll(create_user("deletion-#{archived}-#{status}"))
      learner = enrollment.user
      learner.archive! if archived
      learner.data_deletion_requests.create!(status: status, retention_note: "Synthetic resolution")
      eligible[archived] = enrollment.id.to_s if status == "declined"
    end
    # A later declined request leaves the completed request in force.
    excluded = enroll(create_user("deletion-multiple"))
    excluded.user.data_deletion_requests.create!(status: :completed, retention_note: "Synthetic resolution")
    excluded.user.data_deletion_requests.create!(status: :declined, retention_note: "Synthetic resolution")

    as_user(@admin) do
      assert_equal [ @enrollment.id.to_s, eligible.fetch(false) ].sort,
        download_csv.map { |row| row["Enrollment ID"] }.uniq.sort
      assert_equal [ @enrollment.id.to_s, *eligible.values ].sort,
        download_csv(params: { include_former_learners: "1" }).map { |row| row["Enrollment ID"] }.uniq.sort
    end
  end

  test "includes a blank item row for an archived learner without assignments" do
    enable_export
    former = Enrollment.create!(user: create_user("former-without-items"), cohort: @cohort, status: :active)
    former.user.archive!

    rows = as_user(@admin) { download_csv(params: { include_former_learners: "1" }) }
    row = rows.select { |item| item["Enrollment ID"] == former.id.to_s }.sole
    assert_equal [ "Archived", nil, nil, nil, nil, nil ],
      row.values_at("Enrollment status", "Module", "Item", "Status", "Behind", "Weeks behind")
  end

  test "rejects invalid former learner parameter values for admins and assigned instructors" do
    enable_export
    assert_no_difference -> { ActivityEvent.count } do
      [ @admin, @teacher ].each do |viewer|
        as_user(viewer) do
          [ "true", "yes", " ", "01", [ "1" ], { "value" => "1" } ].each do |value|
            get csv_path, params: { include_former_learners: value }, headers: auth_headers
            assert_response :unprocessable_entity
            assert_equal "include_former_learners must be empty, 0, or 1", response.parsed_body.fetch("error")
            assert_nil response.headers["Content-Disposition"]
          end
        end
      end
    end
  end

  test "including former learners requires an admin and still requires both switches" do
    enable_export
    params = { include_former_learners: "1" }
    assert_no_difference -> { ActivityEvent.count } do
      as_user(@teacher) { assert_denied_export(params: params) }
      assert_equal "Admin access required to include former learners", response.parsed_body.fetch("error")

      as_user(@admin) do
        set_features "#{cohort_path}/feature_settings", false
        assert_denied_export(params: params)
        assert_equal "feature_disabled", response.parsed_body.fetch("code")
        set_features "#{cohort_path}/feature_settings", true
        set_features "/api/v1/feature_settings", false
        assert_denied_export(params: params)
        assert_equal "feature_disabled", response.parsed_body.fetch("code")
      end
    end
  end

  test "a completed manual step still counts as handed in after it becomes review-required" do
    enable_export
    block = @items.first
    block.update!(submission_type: :manual_complete)
    Progress.create!(user: @student, enrollment: @enrollment, content_block: block, status: :completed)
    block.update!(submission_type: :text_submission)
    deadline = 1.hour.from_now
    close_week(deadline)

    as_user(@teacher) do
      rows = download_csv
      assert_equal [ "Marked complete (no submission)", "1", nil ], rows.first.values_at("Status", "Lesson steps handed in", "Attempt")
      assert_equal "Not submitted", rows[1]["Status"]

      travel_to deadline
      rows = download_csv
      assert_equal [ "Marked complete (no submission)", "1", nil ], rows.first.values_at("Status", "Lesson steps handed in", "Attempt")
      assert_equal "Missed (submissions closed)", rows[1]["Status"]
    end
  end

  test "reconciles latest grades, every completion step, progress and deadlines for only this cohort" do
    enable_export
    completed = enroll(create_user("alum"), status: :completed)
    elsewhere = enroll(@student, cohort: @other_cohort)
    old = submit(@enrollment, @items[0], grade: "R", feedback: "Earlier attempt")
    newest = submit(@enrollment, @items[0], grade: "B", feedback: "Published feedback",
      created_at: old.created_at, num_submissions: 2, graded_at: Time.iso8601("2026-11-08T02:03:04Z"))
    redo_attempt = submit(@enrollment, @items[1], grade: "R", feedback: "Previous redo", created_at: 1.day.ago)
    submit(@enrollment, @items[1], feedback: "Unpublished note", graded_at: newest.graded_at, num_submissions: 2)
    submit(completed, @items[2], grade: "R", feedback: "Try again")
    submit(elsewhere, @items[2], grade: "A", feedback: "Other cohort")
    submit(@enrollment, @items[2], user: completed.user, grade: "C", feedback: "Wrong owner")
    submit(@enrollment, @items[2], enrollment: nil, grade: "A", feedback: "Unscoped historical record")

    draft = @mod.all_lessons.create!(title: "Draft", position: 1, release_day: 0, published: false)
    submit(@enrollment, gradeable_item(draft, "Unpublished item", 0), grade: "A")
    manual = @lesson.content_blocks.create!(title: "Manual", block_type: :exercise, position: 3, submission_type: :manual_complete)
    check = @lesson.content_blocks.create!(title: "Knowledge check", block_type: :checkpoint, position: 4)
    Progress.create!(user: @student, enrollment: @enrollment, content_block: manual, status: :completed)
    Progress.create!(user: completed.user, enrollment: completed, content_block: manual, status: :in_progress)

    deadline = Time.iso8601("2026-11-09T02:00:00Z")
    close_week(deadline)
    @enrollment.learner_extensions.create!(scope: "lesson", lesson: @lesson, submissions_close_at: deadline + 1.day,
      reason: "Synthetic extension", granted_by: @admin, granted_at: Time.current)

    rows = as_user(@teacher) { download_csv }
    items = [ *@items, manual, check ]
    expected = [ completed, @enrollment ].product(items)
    assert_equal expected.size, rows.size
    assert_equal expected.map { |enrollment, item| [ enrollment.id.to_s, item.id.to_s ] }, rows.map { |row| row.values_at("Enrollment ID", "Item ID") }
    records = Submission.where(enrollment_id: [ completed.id, @enrollment.id ], content_block_id: items.map(&:id))
    expected.zip(rows).each do |(enrollment, item), row|
      saved = records.where(enrollment_id: enrollment.id, content_block_id: item.id, user_id: enrollment.user_id).order(:created_at, :id).last
      assert_equal [ saved&.grade && Submission.grade_label(saved.grade), saved&.num_submissions&.to_s ], row.values_at("Grade", "Attempt")
      assert_equal enrollment.status.humanize, row["Enrollment status"]
    end

    assert_equal [ "Missed (submissions closed)", "Missed (submissions closed)", "Redo requested", "In progress", "Not done yet",
      "Graded", "Waiting for review", "Not submitted", "Completed (no submission needed)", "Not done yet" ], rows.map { |row| row["Status"] }
    assert_equal [ "Try again", "Published feedback" ], rows.filter_map { |row| row["Feedback"] }
    assert_nil rows[6]["Graded (UTC)"]
    assert_operator Time.iso8601(rows[6]["Submitted at (UTC)"]), :>, redo_attempt.created_at
    assert_equal [ "2026-11-08T02:03:04Z", "2026-11-08 12:03", "2026-11-10T02:00:00Z", "2026-11-10 12:00", "Pacific/Guam" ],
      rows[5].values_at("Graded (UTC)", "Graded", "Due (UTC)", "Due", "School time zone")
    assert_equal "2026-11-09 12:00", rows[0]["Due"]
    assert_equal [ "In progress", "3", "5", "3", "5", "60.0", "0", "1", "Yes", "1", "Yes" ], rows[5].values_at(
      "Lesson progress", "Lesson steps handed in", "Lesson steps total", "Course steps handed in", "Course steps total",
      "Course progress (%)", "Lessons done", "Lessons total", "Behind", "Weeks behind", "Counts toward course progress")
    assert_equal [ "0", "5", "0", "1", nil, nil ], rows[0].values_at(
      "Course steps handed in", "Course steps total", "Lessons done", "Lessons total", "Behind", "Weeks behind")
  end

  test "a locked lesson stays upcoming even past its deadline and an expired learner has a row with no items" do
    enable_export
    locked = @mod.lessons.create!(title: "Locked", position: 1, release_day: 40)
    item = gradeable_item(locked, "Locked practice", 0)
    close_week(1.day.ago, week: 6)
    expired = Enrollment.create!(user: create_user("empty"), cohort: @cohort, status: :active, access_expires_at: 1.day.ago)

    rows = as_user(@teacher) { download_csv }
    assert_equal 5, rows.size
    assert_equal [ "Expired", nil, nil, nil, "0", "0", nil ], rows.first.values_at(
      "Enrollment status", "Module", "Item", "Status", "Course steps total", "Lessons total", "Item ID")
    assert_equal expired.id.to_s, rows.first["Enrollment ID"]
    assert_equal "Upcoming", rows.find { |row| row["Item ID"] == item.id.to_s }["Status"]
  end

  test "expired access blanks pace even for an enrollment with assigned work" do
    enable_export
    as_user(@admin) do
      assert_includes %w[Yes No], download_csv.first["Behind"]
      @enrollment.update!(access_expires_at: Time.current)
      rows = download_csv
      assert_equal 3, rows.size
      assert rows.all? { |row| row.values_at("Enrollment status", "Behind", "Weeks behind") == [ "Expired", nil, nil ] }
    end
  end

  test "uses the school learning zone and UTC disambiguates the Chicago fall DST transition" do
    enable_export
    @cohort.update!(settings: @cohort.settings.merge("time_zone" => "Asia/Tokyo"), name: "Café / Winter")
    @cohort.curriculum.update!(grading_scale: "pass_redo")
    first = Time.iso8601("2026-11-01T06:30:00Z")
    second = Time.iso8601("2026-11-01T07:30:00Z")
    submit(@enrollment, @items[0], grade: "P", graded_at: second, created_at: first)
    close_week(Time.iso8601("2026-11-01T08:30:00Z"))

    zone = Rails.application.config.x.school.time_zone
    assert_equal "Pacific/Guam", LearningCalendar.time_zone
    Rails.application.config.x.school.time_zone = "America/Chicago"
    rows = as_user(@teacher) { download_csv(filename: "cafe-winter-grades-2026-11-09.csv") }
    assert_equal [
      "Pass", "Pass / Redo", "2026-11-01 01:30", "2026-11-01 01:30", "2026-11-01 02:30", "America/Chicago",
      "2026-11-01T06:30:00Z", "2026-11-01T07:30:00Z", "2026-11-01T08:30:00Z", "2026-11-09T12:00:00Z"
    ], rows[0].values_at("Grade", "Grading scale", "Submitted at", "Graded", "Due", "School time zone",
      "Submitted at (UTC)", "Graded (UTC)", "Due (UTC)", "Exported at (UTC)")
  ensure
    Rails.application.config.x.school.time_zone = zone if zone
  end

  test "an activated Chicago cohort exports spring DST timestamps and its local filename date" do
    active_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    school = School.create!(name: "Actualize CSV", slug: "actualize-csv", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
    curriculum = Curriculum.create!(name: "Chicago curriculum", school_id: school.id)
    mod = curriculum.modules.create!(name: "Ruby", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = mod.lessons.create!(title: "Arrays", position: 0, release_day: 0)
    item = gradeable_item(lesson, "First", 0)
    cohort = Cohort.create!(curriculum: curriculum, school_id: school.id, name: "Chicago CSV",
      start_date: Date.new(2027, 3, 10), status: :active)
    school.school_memberships.create!(user: @student, role: :student, state: :active)
    school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    enrollment = Enrollment.create!(user: @student, cohort: cohort, status: :active)
    enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
    submit(enrollment, item, grade: "A", created_at: Time.utc(2027, 3, 14, 7, 59), graded_at: Time.utc(2027, 3, 14, 8))
    cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1,
      submissions_close_at: Time.utc(2027, 3, 15, 4, 59), created_by: @admin)

    export = CohortGradeProgressExport.new(cohort, school_features: FeatureSwitches::DEFAULTS, now: Time.utc(2027, 3, 15, 4, 59))
    assert_equal "chicago-csv-grades-2027-03-14.csv", export.filename
    row = CSV.parse(export.each.to_a.join.delete_prefix("\uFEFF"), headers: true).first
    assert_equal [
      "2027-03-14 01:59", "2027-03-14 03:00", "2027-03-14 23:59", school.time_zone,
      "2027-03-14T07:59:00Z", "2027-03-14T08:00:00Z", "2027-03-15T04:59:00Z", "2027-03-15T04:59:00Z"
    ], row.values_at("Submitted at", "Graded", "Due", "School time zone",
      "Submitted at (UTC)", "Graded (UTC)", "Due (UTC)", "Exported at (UTC)")
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = active_slugs
  end

  test "neutralizes spreadsheet formula prefixes in text including names and feedback" do
    enable_export
    @student.update!(first_name: "  =Learner", email: "+learner@example.invalid")
    @mod.update!(name: "-Module")
    @lesson.update!(title: "　＠Lesson")
    @items[0].update!(title: "\tItem")
    @items[1].update!(title: "\rItem")
    @items[2].update!(title: "\nItem")
    feedback = "- List item, \"quoted\"\nSecond line"
    submit(@enrollment, @items[0], grade: "A", feedback: feedback)
    submit(@enrollment, @items[1], grade: "A", feedback: "＝formula")
    submit(@enrollment, @items[2], grade: "A", feedback: "＋formula")
    extra = gradeable_item(@lesson, "－Item", 3)

    rows = as_user(@admin) { download_csv }
    assert_equal [ "'  =Learner", "'+learner@example.invalid", "'-Module", "'　＠Lesson", "'\tItem", "'#{feedback}" ],
      rows[0].values_at("Learner", "Email", "Module", "Lesson", "Item", "Feedback")
    assert_equal [ "'\rItem", "'＝formula" ], rows[1].values_at("Item", "Feedback")
    assert_equal [ "'\nItem", "'＋formula" ], rows[2].values_at("Item", "Feedback")
    assert_equal [ "'－Item", extra.id.to_s ], rows[3].values_at("Item", "Item ID")
  end

  test "query count grows by enrollment batch across the 100 learner boundary" do
    enable_export
    school_features = FeatureSwitches.school(read_only: true)
    query_set = -> { capture_queries { CohortGradeProgressExport.new(@cohort, school_features: school_features).each.to_a } }
    single = query_set.call
    99.times { |i| enroll(create_user("batch-#{i.to_s.rjust(3, '0')}")) }
    at_boundary = query_set.call
    assert_operator at_boundary.size, :<=, single.size
    enroll(create_user("batch-999"))
    over_boundary = query_set.call
    assert_operator over_boundary.size, :>, at_boundary.size
    assert_operator over_boundary.size - at_boundary.size, :<=, 18
    assert_equal 2, over_boundary.count { |sql| sql.match?(/SELECT.+FROM "progresses"/) }
    rows = as_user(@teacher) { download_csv }
    assert_equal 303, rows.size
    assert_equal "Total rows: 303", CSV.parse(response.body).last.first
    assert_equal rows.map { |row| row["Learner"] }.sort, rows.map { |row| row["Learner"] }
  end

  test "a mid-stream failure logs the cohort and omits the completion line" do
    logger = Rails.logger
    log = StringIO.new
    Rails.logger = ActiveSupport::Logger.new(log)
    export = CohortGradeProgressExport.new(@cohort, school_features: FeatureSwitches::DEFAULTS)
    original = export.method(:csv_row)
    export.define_singleton_method(:csv_row) do |values|
      raise IOError, "private learner value" if values.include?("Second")

      original.call(values)
    end
    chunks = export.each.to_a
    assert_equal 2, chunks.size
    assert_includes chunks.last, "First"
    assert_no_match(/Total rows:/, chunks.join)
    assert_match(/incomplete cohort_id=#{@cohort.id} rows_written=1 error=IOError/, log.string)
    assert_no_match(/private learner value/, log.string)
  ensure
    Rails.logger = logger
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

  def close_week(deadline, week: 1)
    @cohort.cohort_module_submission_windows.create!(curriculum_module: @mod, week_number: week, submissions_close_at: deadline, created_by: @admin)
  end

  def set_features(path, value)
    patch path, params: { features: { grade_progress_csv: value } }, headers: auth_headers, as: :json
    assert_response :success
  end

  def assert_cohort_capability(expected, update: false)
    if update
      patch cohort_path, params: { name: @cohort.name }, headers: auth_headers, as: :json
    else
      get cohort_path, headers: auth_headers
    end
    assert_response :success
    assert_equal expected, response.parsed_body.dig("cohort", "grade_progress_csv_available")
  end

  def enable_export
    SchoolSetting.current.update!(features: { "grade_progress_csv" => true })
    @cohort.update!(settings: @cohort.settings.merge("features" => { "grade_progress_csv" => true }))
  end

  def cohort_path
    "/api/v1/cohorts/#{@cohort.id}"
  end

  def csv_path
    "#{cohort_path}/grade_progress.csv"
  end

  def assert_denied_export(params: {})
    get csv_path, params: params, headers: auth_headers
    assert_response :forbidden
    assert_equal "application/json", response.media_type
    assert_nil response.headers["Content-Disposition"]
  end

  def download_csv(filename: "csv-cohort-grades-2026-11-09.csv", params: {})
    get csv_path, params: params, headers: auth_headers
    assert_response :success
    assert_equal "text/csv", response.media_type
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal %(attachment; filename="#{filename}"), response.headers["Content-Disposition"]
    assert response.body.start_with?("\uFEFF")
    rows = CSV.parse(response.body.delete_prefix("\uFEFF"), headers: true)
    completion = rows.delete(rows.size - 1)
    assert_equal "Total rows: #{rows.size}", completion.fields.first
    rows
  end
end
