require "test_helper"
require_relative "../support/query_counter"

# Wave 2 slice 7 under activation: Today, search, record pages, activity,
# learning insights and the grade CSV stay inside the selected school.
class SchoolRecordsAndDashboardTest < ActionDispatch::IntegrationTest
  include QueryCounter

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    SchoolCommunityPolicy.create!(school: @actualize, version: "2026-12-01", privacy_url: "https://example.test/privacy",
      terms_url: "https://example.test/terms", deletion_url: "https://example.test/deletion")

    @admin = person("csg-admin", "Guam", "Admin", { @csg => :admin })
    @teacher = person("csg-teacher", "Guam", "Teacher", { @csg => :instructor })
    @learner = person("csg-learner", "Guam", "Learner", { @csg => :student })
    @observer = person("csg-observer", "Guam", "Observer", { @csg => :observer })
    @foreign_admin = person("act-admin", "Chicago", "Admin", { @actualize => :admin })
    @foreign_teacher = person("act-teacher", "Chicago", "Teacher", { @actualize => :instructor })
    @foreign_learner = person("act-learner", "Chicago", "Learner", { @actualize => :student })
    # Stored role admin; a learner at CSG and an admin at Actualize.
    @dual = person("dual", "Dual", "Member", { @csg => :student, @actualize => :admin }, role: :admin)

    @csg_tree = tree(@csg, "Guam", @teacher, [ @learner, @dual ])
    @act_tree = tree(@actualize, "Chicago", @foreign_teacher, [ @foreign_learner ])
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "CSG Today, search, records, activity, insights and grade CSV work under activation" do
    csg = @csg_tree
    get "/api/v1/dashboard", headers: auth(@learner, "csg")
    assert_response :ok
    assert_equal csg[:cohort].id, body.dig("dashboard", "cohort", "id")
    assert_equal "student", body.dig("dashboard", "user", "role")

    patch "/api/v1/dashboard/start_here", params: { cohort_id: csg[:cohort].id }, headers: auth(@learner, "csg"), as: :json
    assert_response :ok

    [ @admin, @teacher ].each do |staff|
      get "/api/v1/dashboard", headers: auth(staff, "csg")
      assert_response :ok, staff.email
      assert_equal [ csg[:cohort].id ], body.dig("dashboard", "cohorts").map { |row| row.dig("cohort", "id") }
      assert_equal true, body.dig("dashboard", "user", "is_staff")
    end

    get "/api/v1/search", params: { q: "Guam" }, headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes result_ids(body, "student"), @learner.id.to_s
    assert_includes result_ids(body, "staff"), @teacher.id.to_s
    assert_includes result_ids(body, "cohort"), csg[:cohort].id.to_s
    assert_includes result_ids(body, "lesson"), csg[:lesson].id.to_s

    get "/api/v1/search", params: { q: "Guam" }, headers: auth(@learner, "csg")
    assert_response :ok
    assert_includes result_ids(body, "lesson"), csg[:lesson].id.to_s
    assert_nil body["groups"].find { |group| group["type"] == "student" }

    # Lesson number search finds own accessible lesson and never leaks another school's lesson by id.
    [ csg[:lesson].id.to_s, "##{csg[:lesson].id}", "lesson #{csg[:lesson].id}" ].each do |query|
      get "/api/v1/search", params: { q: query }, headers: auth(@learner, "csg")
      assert_response :ok
      assert_equal csg[:lesson].id.to_s, result_ids(body, "lesson").first
    end
    [ @act_tree[:lesson].id.to_s, "##{@act_tree[:lesson].id}", "lesson #{@act_tree[:lesson].id}" ].each do |query|
      get "/api/v1/search", params: { q: query }, headers: auth(@learner, "csg")
      assert_response :ok
      refute_includes result_ids(body, "lesson"), @act_tree[:lesson].id.to_s
      refute_includes response.body, @act_tree[:lesson].title

      get "/api/v1/search", params: { q: query }, headers: auth(@admin, "csg")
      assert_response :ok
      refute_includes result_ids(body, "lesson"), @act_tree[:lesson].id.to_s
      refute_includes response.body, @act_tree[:lesson].title
    end

    get "/api/v1/records/student/#{@learner.id}/summary", params: { cohort_id: csg[:cohort].id }, headers: auth(@teacher, "csg")
    assert_response :ok
    get "/api/v1/records/lesson/#{csg[:lesson].id}/summary", headers: auth(@learner, "csg")
    assert_response :ok
    get "/api/v1/records/cohort/#{csg[:cohort].id}/related", headers: auth(@admin, "csg")
    assert_response :ok
    get "/api/v1/records/curriculum/#{csg[:curriculum].id}/usage", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal [ csg[:cohort].id ], body.dig("usage", "cohorts").pluck("id")
    get "/api/v1/records/activity_event/#{csg[:event].id}/detail", headers: auth(@admin, "csg")
    assert_response :ok

    get "/api/v1/activity_events", params: { feed: "school" }, headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal [ csg[:sign_in].id, csg[:event].id ].sort, body["activity_events"].pluck("id").sort
    get "/api/v1/activity_events", params: { user_id: @learner.id }, headers: auth(@teacher, "csg")
    assert_response :ok
    assert_equal [ csg[:event].id ], body["activity_events"].pluck("id")

    get "/api/v1/cohorts/#{csg[:cohort].id}/learning_insights", headers: auth(@teacher, "csg")
    assert_response :ok

    enable_grade_csv(csg[:cohort])
    get "/api/v1/cohorts/#{csg[:cohort].id}/grade_progress.csv", headers: auth(@teacher, "csg")
    assert_response :ok
    assert_includes response.body, "Guam Learner"
    refute_includes response.body, "Chicago"
  end

  test "an Actualize admin never reaches CSG people, content, work or activity" do
    csg = @csg_tree
    act = @act_tree
    headers = auth(@foreign_admin, "actualize")

    get "/api/v1/dashboard", headers: headers
    assert_response :ok
    assert_equal [ act[:cohort].id ], body.dig("dashboard", "cohorts").map { |row| row.dig("cohort", "id") }
    get "/api/v1/dashboard", params: { cohort_id: csg[:cohort].id }, headers: headers
    assert_response :forbidden

    get "/api/v1/search", params: { q: "Guam" }, headers: headers
    assert_response :ok
    assert_equal [], body["groups"], "Actualize search returned CSG rows: #{body}"
    get "/api/v1/search", params: { q: "Chicago" }, headers: headers
    assert_includes result_ids(body, "student"), @foreign_learner.id.to_s
    assert_includes result_ids(body, "lesson"), act[:lesson].id.to_s

    [
      "/api/v1/records/student/#{@learner.id}/summary?cohort_id=#{csg[:cohort].id}",
      "/api/v1/records/student/#{@learner.id}/summary",
      "/api/v1/records/lesson/#{csg[:lesson].id}/summary",
      "/api/v1/records/cohort/#{csg[:cohort].id}/summary",
      "/api/v1/records/submission/#{csg[:submission].id}/related",
      "/api/v1/records/help_request/#{csg[:help].id}/related",
      "/api/v1/records/student/#{@learner.id}/related?cohort_id=#{csg[:cohort].id}",
      "/api/v1/records/cohort/#{csg[:cohort].id}/related",
      "/api/v1/records/lesson/#{csg[:lesson].id}/related",
      "/api/v1/records/curriculum/#{csg[:curriculum].id}/usage",
      "/api/v1/records/module/#{csg[:module].id}/usage",
      "/api/v1/records/lesson/#{csg[:lesson].id}/usage",
      "/api/v1/records/rubric/#{csg[:rubric].id}/detail",
      "/api/v1/records/activity_event/#{csg[:event].id}/detail",
      "/api/v1/records/activity_event/#{csg[:sign_in].id}/detail",
      "/api/v1/records/offering/#{csg[:cohort].id}/detail"
    ].reject do |path|
      get path, headers: headers
      response.status == 404
    end.then { |leaked| assert_empty leaked, "Expected 404 for another school's records" }

    get "/api/v1/activity_events", params: { feed: "school" }, headers: headers
    assert_response :ok
    assert_equal [ act[:sign_in].id, act[:event].id ].sort, body["activity_events"].pluck("id").sort
    get "/api/v1/activity_events", params: { feed: "cohort", cohort_id: csg[:cohort].id }, headers: headers
    assert_response :not_found
    get "/api/v1/activity_events", params: { user_id: @learner.id }, headers: headers
    assert_response :not_found
    get "/api/v1/activity_events", params: { feed: "school", user_id: @learner.id }, headers: headers
    assert_response :not_found

    get "/api/v1/cohorts/#{csg[:cohort].id}/learning_insights", headers: headers
    assert_response :not_found
    enable_grade_csv(csg[:cohort])
    get "/api/v1/cohorts/#{csg[:cohort].id}/grade_progress.csv", headers: headers
    assert_response :not_found
    get "/api/v1/cohorts/#{csg[:cohort].id}/modules/#{csg[:module].id}/submissions", headers: headers
    assert_response :not_found
    post "/api/v1/cohorts/#{act[:cohort].id}/modules/#{act[:module].id}/sync_github", headers: headers
    assert_response :forbidden
    assert_equal "school_integration_unavailable", body["code"]
  end

  test "staff curriculum data stays inside the admin's active school" do
    local, foreign = @csg_tree, @act_tree
    headers = auth(@admin, "csg")

    get "/api/v1/course_outline", params: { cohort_id: local[:cohort].id, student_id: @learner.id }, headers: headers
    assert_response :ok
    assert_equal local[:cohort].id, body.dig("outline", "cohort", "id")

    [
      "/api/v1/course_outline?cohort_id=#{foreign[:cohort].id}&student_id=#{@foreign_learner.id}",
      "/api/v1/progress/student/#{@foreign_learner.id}?cohort_id=#{foreign[:cohort].id}",
      "/api/v1/submissions?cohort_id=#{foreign[:cohort].id}&user_id=#{@foreign_learner.id}",
      "/api/v1/watch_progress/student/#{@foreign_learner.id}/lesson_videos?cohort_id=#{foreign[:cohort].id}",
      "/api/v1/lessons/#{foreign[:lesson].id}?cohort_id=#{foreign[:cohort].id}&view=student"
    ].each do |path|
      get path, headers: headers
      assert_response :not_found, path
    end
  end

  test "a CSG admin never reaches Actualize data" do
    act = @act_tree
    headers = auth(@admin, "csg")

    get "/api/v1/search", params: { q: "Chicago" }, headers: headers
    assert_response :ok
    assert_equal [], body["groups"]
    [
      "/api/v1/records/student/#{@foreign_learner.id}/summary",
      "/api/v1/records/lesson/#{act[:lesson].id}/summary",
      "/api/v1/records/cohort/#{act[:cohort].id}/related",
      "/api/v1/records/curriculum/#{act[:curriculum].id}/usage",
      "/api/v1/records/activity_event/#{act[:event].id}/detail",
      "/api/v1/records/activity_event/#{act[:sign_in].id}/detail"
    ].reject do |path|
      get path, headers: headers
      response.status == 404
    end.then { |leaked| assert_empty leaked, "Expected 404 for another school's records" }
    get "/api/v1/activity_events", params: { feed: "school" }, headers: headers
    refute_includes body["activity_events"].pluck("id"), act[:event].id
    refute_includes body["activity_events"].pluck("id"), act[:sign_in].id
    get "/api/v1/cohorts/#{act[:cohort].id}/learning_insights", headers: headers
    assert_response :not_found
  end

  test "a dual member gets each school's role, never the stored one" do
    csg = @csg_tree
    act = @act_tree

    get "/api/v1/dashboard", headers: auth(@dual, "csg")
    assert_response :ok
    assert_equal csg[:cohort].id, body.dig("dashboard", "cohort", "id")
    assert_equal({ "role" => "student", "is_admin" => false, "is_staff" => false }, body.dig("dashboard", "user").slice("role", "is_admin", "is_staff"))
    get "/api/v1/search", params: { q: "Guam" }, headers: auth(@dual, "csg")
    assert_nil body["groups"].find { |group| %w[student staff].include?(group["type"]) }
    get "/api/v1/records/cohort/#{csg[:cohort].id}/summary", headers: auth(@dual, "csg")
    assert_response :not_found
    get "/api/v1/activity_events", params: { feed: "school" }, headers: auth(@dual, "csg")
    assert_response :forbidden

    get "/api/v1/dashboard", headers: auth(@dual, "actualize")
    assert_response :ok
    assert_equal [ act[:cohort].id ], body.dig("dashboard", "cohorts").map { |row| row.dig("cohort", "id") }
    get "/api/v1/search", params: { q: "Guam" }, headers: auth(@dual, "actualize")
    assert_equal [], body["groups"]
  end

  test "observers keep their read families and are refused the rest" do
    csg = @csg_tree
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    headers = auth(@observer, "csg")

    get "/api/v1/dashboard", headers: headers
    assert_response :ok
    assert_equal({ "cohort_count" => 1, "learner_count" => 2 }, body)
    get "/api/v1/cohorts/#{csg[:cohort].id}/modules/#{csg[:module].id}/submissions", headers: headers
    assert_response :ok
    enable_grade_csv(csg[:cohort])
    assert_difference -> { SchoolAccessAudit.count }, 1 do
      get "/api/v1/cohorts/#{csg[:cohort].id}/grade_progress.csv", headers: headers
    end
    assert_response :ok

    [
      "/api/v1/search?q=Guam",
      "/api/v1/records/lesson/#{csg[:lesson].id}/summary",
      "/api/v1/records/cohort/#{csg[:cohort].id}/related",
      "/api/v1/records/curriculum/#{csg[:curriculum].id}/usage",
      "/api/v1/records/rubric/#{csg[:rubric].id}/detail",
      "/api/v1/activity_events?feed=school",
      "/api/v1/cohorts/#{csg[:cohort].id}/learning_insights"
    ].each do |path|
      get path, headers: headers
      assert_response :forbidden, path
      assert_equal "observer_read_only", body["code"], path
    end
    patch "/api/v1/dashboard/start_here", params: { cohort_id: csg[:cohort].id }, headers: headers, as: :json
    assert_response :forbidden
  end

  test "an inactive learning plan can't name or read another school's lessons" do
    csg = @csg_tree
    act = @act_tree
    enrollment = act[:cohort].enrollments.find_by!(user: @foreign_learner)
    plan = { active: false, title: "Paused plan", target_date: (Date.current + 30).iso8601,
      milestones: [ { title: "Peek", due_on: (Date.current + 7).iso8601, lesson_ids: [ csg[:lesson].id ] } ], lesson_overrides: [] }
    put "/api/v1/enrollments/#{enrollment.id}/learning_plan", params: { learning_plan: plan }, headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :unprocessable_entity
    assert_nil enrollment.reload.learning_plan

    # A row saved before the check (or by any other path) still never shows the title.
    saved = LearningPlan.new(enrollment: enrollment, active: false, title: "Old plan", milestones: plan[:milestones].map(&:stringify_keys), lesson_overrides: [])
    saved.save!(validate: false)
    get "/api/v1/records/learning_plan/#{saved.id}/detail", headers: auth(@foreign_admin, "actualize")
    assert_response :ok
    assert_equal [], body.dig("detail", "milestones", 0, "lessons")
    refute_includes response.body, "Guam Loops"

    own = plan.merge(lock_version: saved.reload.lock_version, milestones: [ { title: "Own", due_on: (Date.current + 7).iso8601, lesson_ids: [ act[:lesson].id ] } ])
    put "/api/v1/enrollments/#{enrollment.id}/learning_plan", params: { learning_plan: own }, headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :ok
  end

  test "cohort-less events show only active members' sign-ins, and roles come from the school" do
    act = @act_tree
    # A dual member's content audit event whose cohort was deleted (cohort_id nulled).
    orphan = ActivityEvent.create!(event_type: "lesson_editing_granted", actor: @dual, subject_user: @dual)
    revoked = person("csg-revoked", "Guam", "Former", { @csg => :student })
    revoked.school_memberships.update_all(state: "revoked")
    stale_sign_in = ActivityEvent.create!(event_type: "account_signed_in", actor: revoked, subject_user: revoked)

    get "/api/v1/activity_events", params: { feed: "school", category: "content" }, headers: auth(@foreign_admin, "actualize")
    assert_response :ok
    refute_includes body["activity_events"].pluck("id"), orphan.id
    get "/api/v1/activity_events", params: { feed: "school", category: "content" }, headers: auth(@admin, "csg")
    refute_includes body["activity_events"].pluck("id"), orphan.id
    get "/api/v1/activity_events", params: { feed: "school" }, headers: auth(@admin, "csg")
    refute_includes body["activity_events"].pluck("id"), stale_sign_in.id
    [ [ @foreign_admin, "actualize", orphan ], [ @admin, "csg", orphan ], [ @admin, "csg", stale_sign_in ] ].each do |viewer, slug, event|
      get "/api/v1/records/activity_event/#{event.id}/detail", headers: auth(viewer, slug)
      assert_response :not_found, "#{slug} #{event.event_type}"
    end

    dual_sign_in = ActivityEvent.create!(event_type: "account_signed_in", actor: @dual, subject_user: @dual)
    { "csg" => [ @admin, "student" ], "actualize" => [ @foreign_admin, "admin" ] }.each do |slug, (viewer, role)|
      get "/api/v1/activity_events", params: { feed: "school" }, headers: auth(viewer, slug)
      row = body["activity_events"].find { |event| event["id"] == dual_sign_in.id }
      assert_equal [ role, role ], [ row.dig("actor", "role"), row.dig("subject_user", "role") ], slug
      get "/api/v1/records/activity_event/#{dual_sign_in.id}/detail", headers: auth(viewer, slug)
      assert_equal [ role, role ], [ body.dig("detail", "actor", "role"), body.dig("detail", "subject", "role") ], slug
    end
    get "/api/v1/records/activity_event/#{act[:event].id}/detail", headers: auth(@foreign_admin, "actualize")
    assert_equal "student", body.dig("detail", "subject", "role")
  end

  test "GitHub sync for one learner gives one 404 for missing, foreign and unenrolled people" do
    csg = @csg_tree
    path = "/api/v1/cohorts/#{csg[:cohort].id}/modules/#{csg[:module].id}/sync_github"
    responses = [ @foreign_learner.id, User.maximum(:id) + 1000, @teacher.id ].map do |user_id|
      post "#{path}/#{user_id}", headers: auth(@teacher, "csg")
      [ response.status, response.body ]
    end
    assert_equal 1, responses.uniq.size, responses.inspect
    assert_equal 404, responses.first.first
  end

  test "a recording page counts a dual member who is a learner in this school" do
    csg = @csg_tree
    recording = csg[:cohort].recordings.create!(title: "Guam capture", source_kind: "external", source_url: "https://example.test/guam", status: :published)
    get "/api/v1/records/recording/#{recording.id}/detail", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal 2, body.dig("detail", "students_count")
  end

  test "staff Today, search and the activity feed do not add queries per record under activation" do
    csg = @csg_tree
    measure = lambda do
      [
        count_queries { get("/api/v1/dashboard", headers: auth(@admin, "csg")) },
        count_queries { get("/api/v1/search", params: { q: "Guam" }, headers: auth(@admin, "csg")) },
        count_queries { get("/api/v1/activity_events", params: { feed: "school" }, headers: auth(@admin, "csg")) }
      ]
    end
    measure.call
    before = measure.call
    3.times do |index|
      user = person("csg-extra-#{index}", "Guam", "Extra#{index}", { @csg => :student })
      enrollment = csg[:cohort].enrollments.create!(user: user, status: :active)
      enrollment.module_assignments.create!(curriculum_module: csg[:module], unlocked: true)
      Submission.create!(user: user, enrollment: enrollment, content_block: csg[:block], text: "Guam extra answer #{index}")
      ActivityEvent.create!(event_type: "submission_created", actor: user, subject_user: user, cohort: csg[:cohort])
      ActivityEvent.create!(event_type: "account_signed_in", actor: user, subject_user: user)
    end
    assert_equal before, measure.call
  end

  private

  def person(handle, first, last, memberships, role: nil)
    stored = role || memberships.values.first
    stored = :student if stored == :observer
    user = User.create!(email: "#{handle}@slice7.example.test", clerk_id: "slice7-#{handle}", role: stored, first_name: first, last_name: last)
    memberships.each { |school, member_role| school.school_memberships.create!(user: user, role: member_role, state: :active) }
    user
  end

  def tree(school, label, teacher, learners)
    curriculum = Curriculum.create!(name: "#{label} Curriculum", status: :active, school_id: school.id)
    mod = curriculum.modules.create!(name: "#{label} Week", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = mod.all_lessons.create!(title: "#{label} Loops", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    rubric = curriculum.rubrics.create!(title: "#{label} Rubric", rubric_criteria_attributes: [ { title: "Clarity", description: "Clear", position: 0 } ])
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "#{label} Exercise", body: "Write a loop",
      filename: "loop.rb", submission_type: :text_submission, rubric: rubric)
    cohort = Cohort.create!(name: "#{label} Cohort", curriculum: curriculum, school_id: school.id, start_date: Date.current - 5, status: :active)
    cohort.cohort_instructor_assignments.create!(user: teacher)
    enrollments = learners.map do |learner|
      cohort.enrollments.create!(user: learner, status: :active).tap do |enrollment|
        enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
      end
    end
    learner = learners.first
    submission = Submission.create!(user: learner, enrollment: enrollments.first, content_block: block, text: "#{label} answer")
    help = HelpRequest.create!(student: learner, cohort: cohort, context_type: :lesson, context_source: :primary, context_id: lesson.id,
      context_label: "#{label} Loops", context_path: "/lessons/#{lesson.id}", category: :concept, message: "#{label} help")
    event = ActivityEvent.create!(event_type: "submission_created", actor: learner, subject_user: learner, cohort: cohort,
      record_type: "Submission", record_id: submission.id)
    sign_in = ActivityEvent.create!(event_type: "account_signed_in", actor: learner, subject_user: learner)
    { curriculum: curriculum, module: mod, lesson: lesson, rubric: rubric, block: block, cohort: cohort,
      submission: submission, help: help, event: event, sign_in: sign_in }
  end

  def enable_grade_csv(cohort)
    setting = SchoolSetting.for_school_id(cohort.school_id) || SchoolSetting.current
    setting.update!(features: setting.features.merge("grade_progress_csv" => true))
    cohort.update!(settings: cohort.settings.merge("features" => { "grade_progress_csv" => true }))
  end

  def result_ids(payload, type)
    payload["groups"].find { |group| group["type"] == type }&.fetch("results")&.pluck("id") || []
  end

  def body = response.parsed_body

  def auth(user, slug)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => slug }
  end
end
