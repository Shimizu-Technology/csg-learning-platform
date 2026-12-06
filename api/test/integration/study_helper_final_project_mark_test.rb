require "test_helper"
require_relative "../support/legacy_csg_stamp"

class StudyHelperFinalProjectMarkTest < ActionDispatch::IntegrationTest
  include LegacyCsgStamp

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    ensure_csg_school!
    @curriculum = Curriculum.create!(name: "Synthetic Python Lab")
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Python basics", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @text = @lesson.content_blocks.create!(block_type: :text, position: 0, title: "Why loops", body: "Repeat work.")
    @exercise = @lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Sum a list", body: "Write `total(items)`.")
    @project_lesson = Lesson.create!(curriculum_module: @module, title: "Project", position: 1, release_day: 1)
    @project = @project_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Expense summary", body: "Build it.")

    @owner = user(:admin, "owner")
    @admin = user(:admin, "admin")
    @student = user(:student, "student")
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    SchoolAuditEvent.delete_all
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "only the owner marks a final project, a new mark moves it within the course, and each change is audited" do
    lesson_version = @lesson.reload.updated_at

    mark(@admin, @exercise, true)
    assert_response :forbidden
    refute @exercise.reload.study_helper_final_project

    mark(@owner, @exercise, true)
    assert_response :success
    OpenapiContract.validate_request!(request)
    assert_equal({ "content_block" => { "id" => @exercise.id, "study_helper_final_project" => true }, "cleared_block_ids" => [] }, response.parsed_body)
    assert @exercise.reload.study_helper_final_project
    assert_equal lesson_version, @lesson.reload.updated_at, "the mark isn't lesson content, so an open editor stays current"

    other_course = Curriculum.create!(name: "Other course")
    other_module = CurriculumModule.create!(curriculum: other_course, name: "Other", position: 0, day_offset: 0, schedule_days: "weekdays")
    other_lesson = Lesson.create!(curriculum_module: other_module, title: "Other project", position: 0, release_day: 0)
    other_block = other_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Other final")
    mark(@owner, other_block, true)
    assert_response :success

    mark(@owner, @project, true)
    assert_response :success
    assert_equal [ @exercise.id ], response.parsed_body.fetch("cleared_block_ids")
    refute @exercise.reload.study_helper_final_project
    assert @project.reload.study_helper_final_project
    assert other_block.reload.study_helper_final_project, "a mark in another course is left alone"
    assert_equal @project, @curriculum.study_helper_final_project_block

    mark(@owner, @project, false)
    assert_response :success
    refute @project.reload.study_helper_final_project
    assert_nil @curriculum.study_helper_final_project_block

    events = SchoolAuditEvent.where(action: "study_helper.final_project_marked").order(:id).to_a
    assert_equal [ @exercise.id, other_block.id, @exercise.id, @project.id, @project.id ], events.map(&:subject_id)
    assert_equal [ [ false, true ], [ false, true ], [ true, false ], [ false, true ], [ true, false ] ],
      events.map { |event| event.changeset.fetch("study_helper_final_project") }
    assert events.all? { |event| event.actor_id == @owner.id && event.actor_kind == "platform_owner" }
    assert_equal({ "lesson_id" => @lesson.id, "curriculum_id" => @curriculum.id }, events.first.details)
  end

  test "the mark is refused on a non-exercise block or without a boolean" do
    mark(@owner, @text, true)
    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch("errors"), "Study helper final project can only mark an exercise or code challenge block"
    refute @text.reload.study_helper_final_project

    as_user(@owner) { patch "/api/v1/content_blocks/#{@exercise.id}/study_helper_final_project", params: { marked: "true" }, headers: auth_headers, as: :json }
    assert_response :unprocessable_entity
    refute @exercise.reload.study_helper_final_project
    assert_empty SchoolAuditEvent.where(action: "study_helper.final_project_marked")

    mark(@student, @exercise, true)
    assert_response :forbidden
  end

  test "the mark survives editor saves, staff see it, students don't, and other write paths can't set it" do
    mark(@owner, @exercise, true)
    assert_response :success

    as_user(@admin) { get "/api/v1/lessons/#{@lesson.id}/block_editor", headers: auth_headers }
    assert_response :success
    blocks = response.parsed_body.dig("lesson", "content_blocks").index_by { |item| item["id"] }
    assert_equal true, blocks.fetch(@exercise.id)["study_helper_final_project"]
    refute blocks.fetch(@text.id).key?("study_helper_final_project")

    body = {
      base_updated_at: @lesson.reload.updated_at.iso8601(6), title: "Loops, revised", required: true,
      blocks: @lesson.content_blocks.reload.map do |block|
        { id: block.id, block_type: block.block_type, title: "#{block.title} (edited)", body: block.body, submission_type: block.submission_type }
      end
    }
    as_user(@admin) { put "/api/v1/lessons/#{@lesson.id}/block_editor", params: { lesson: body }, headers: auth_headers, as: :json }
    assert_response :success
    assert_equal "Sum a list (edited)", @exercise.reload.title
    assert @exercise.study_helper_final_project, "an editor save keeps the mark"

    as_user(@admin) { patch "/api/v1/content_blocks/#{@project.id}", params: { study_helper_final_project: true, title: "Expense summary v2" }, headers: auth_headers, as: :json }
    assert_response :success
    assert_equal "Expense summary v2", @project.reload.title
    refute @project.study_helper_final_project, "the block update endpoint ignores the mark"
    assert_equal [ @exercise.id ], SchoolAuditEvent.where(action: "study_helper.final_project_marked").pluck(:subject_id)

    cohort = Cohort.create!(curriculum: @curriculum, name: "Cohort 1", start_date: Date.current, status: :active)
    enrollment = Enrollment.create!(user: @student, cohort: cohort, status: :active)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @module, unlocked: true)
    as_user(@student) { get "/api/v1/lessons/#{@lesson.id}", headers: auth_headers }
    assert_response :success
    assert response.parsed_body.dig("lesson", "content_blocks").none? { |item| item.key?("study_helper_final_project") }
  end

  test "the lookup sees only active lessons" do
    @project.update!(study_helper_final_project: true)
    assert_equal [ @project ], @curriculum.study_helper_final_project_blocks.to_a

    @project_lesson.update!(published: false)
    assert_nil @curriculum.study_helper_final_project_block
    @project_lesson.update!(published: true, archived_at: Time.current)
    assert_nil @curriculum.study_helper_final_project_block
    @project_lesson.update!(archived_at: nil)
    assert_equal @project, @curriculum.study_helper_final_project_block
  end

  test "a duplicated lesson is never marked" do
    @project.update!(study_helper_final_project: true)
    SchoolAuditEvent.delete_all

    copy = LessonDuplicate.new(lesson: @project_lesson, user: @admin).duplicate!

    assert @project.reload.study_helper_final_project
    refute copy.content_blocks.sole.study_helper_final_project
    assert_empty SchoolAuditEvent.where(action: "study_helper.final_project_marked")
  end

  test "with school context on, the owner marks only blocks in the selected school" do
    csg = School.csg
    other = School.create!(slug: "final-project-other", name: "Final Project Other", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{csg.slug},#{other.slug}"
    [ csg, other ].each { |school| school.school_memberships.create!(user: @owner, role: :admin, state: :active) }
    csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    curriculum = Curriculum.create!(name: "Scoped course", school_id: csg.id)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Scoped module", position: 0, day_offset: 0, schedule_days: "weekdays")
    lesson = Lesson.create!(curriculum_module: mod, title: "Scoped project", position: 0, release_day: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Scoped final")

    scoped_mark(@owner, other, block)
    assert_response :not_found
    scoped_mark(@admin, csg, block)
    assert_response :forbidden
    refute block.reload.study_helper_final_project

    scoped_mark(@owner, csg, block)
    assert_response :success
    assert block.reload.study_helper_final_project
    assert_equal [ csg.id ], SchoolAuditEvent.where(action: "study_helper.final_project_marked").pluck(:school_id)
  end

  private

  def scoped_mark(person, school, block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => person.clerk_id, "email" => person.email, "iss" => "https://test.clerk.invalid" } }
    patch "/api/v1/content_blocks/#{block.id}/study_helper_final_project", params: { marked: true },
      headers: { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }, as: :json
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end

  def mark(person, block, marked)
    as_user(person) { patch "/api/v1/content_blocks/#{block.id}/study_helper_final_project", params: { marked: marked }, headers: auth_headers, as: :json }
  end

  def user(role, slug)
    User.create!(clerk_id: "clerk_final_project_#{slug}", email: "#{slug}-final-project@example.invalid", first_name: slug.titleize, last_name: "Tester", role: role)
  end

  def auth_headers = { "Authorization" => "Bearer test_token" }

  def as_user(person)
    payload = { "sub" => person.clerk_id, "email" => person.email, "first_name" => person.first_name, "last_name" => person.last_name }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
