require "test_helper"
require_relative "../support/legacy_csg_stamp"

class CourseReviewWorkTest < ActionDispatch::IntegrationTest
  include LegacyCsgStamp

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    ensure_csg_school!
    @csg = School.csg
    @other_school = School.create!(slug: "review-work-other", name: "Review Work Other", time_zone: "America/Chicago")

    @admin = create_user(:admin, "admin", school: @csg)
    @editor_instructor = create_user(:instructor, "editor", school: @csg)
    @plain_instructor = create_user(:instructor, "plain", school: @csg)
    @other_admin = create_user(:admin, "other-admin", school: @other_school)
    @student = create_user(:student, "student", school: @csg)

    @curriculum = Curriculum.create!(name: "Synthetic Web Lab", school_id: @csg.id, status: :active)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Unit 1", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Practice", position: 0, release_day: 0, published: true)
    @text_block = @lesson.content_blocks.create!(block_type: :text, position: 0, title: "Intro", body: "Read first.")
    @exercise = @lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Warmup exercise", body: "Write code.", submission_type: :text_submission)
    @project_lesson = Lesson.create!(curriculum_module: @module, title: "Capstone", position: 1, release_day: 0, published: true)
    @project_block = @project_lesson.content_blocks.create!(block_type: :code_challenge, position: 0, title: "Capstone project", body: "Build it.", submission_type: :repo_url_submission)

    SchoolSetting.current.update!(school_id: @csg.id, review_response_time: "usually reviewed within 2 days")
    SchoolAuditEvent.delete_all
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "with and without ACTIVE_SCHOOL_SLUGS, staff mark, refuse second mark, move it, and audit changes" do
    [ nil, "csg" ].each do |slugs|
      ENV["ACTIVE_SCHOOL_SLUGS"] = slugs
      slug = slugs ? "csg" : nil
      SchoolAuditEvent.delete_all
      ContentBlock.where(id: [ @exercise.id, @project_block.id ]).update_all(course_review_work: false, study_helper_final_project: false)
      @exercise.update_columns(title: "Warmup exercise")
      @exercise.reload
      @project_block.reload

      cohort = Cohort.create!(curriculum: @curriculum, school_id: @csg.id, name: "Mark Cohort #{slugs || 'legacy'}", start_date: Date.current, status: :active)
      cohort.cohort_instructor_assignments.create!(user: @editor_instructor, school_id: @csg.id, can_edit_lessons: true, edit_granted_by: @admin, edit_granted_at: Time.current)
      cohort.cohort_instructor_assignments.create!(user: @plain_instructor, school_id: @csg.id, can_edit_lessons: false)

      lesson_version = @lesson.reload.updated_at

      # Instructor without edit grant and student are refused
      patch_mark(@plain_instructor, @exercise, { marked: true }, school_slug: slug)
      assert_response :forbidden
      patch_mark(@student, @exercise, { marked: true }, school_slug: slug)
      assert_response :forbidden
      refute @exercise.reload.course_review_work

      # Non-exercise block and non-boolean params are refused
      patch_mark(@admin, @text_block, { marked: true }, school_slug: slug)
      assert_response :unprocessable_entity
      assert_includes response.parsed_body.fetch("errors"), "Course review work can only mark an exercise or code challenge block"
      patch_mark(@admin, @exercise, { marked: "true" }, school_slug: slug)
      assert_response :unprocessable_entity
      patch_mark(@admin, @exercise, { marked: true, move: "yes" }, school_slug: slug)
      assert_response :unprocessable_entity
      patch_mark(@admin, @exercise, { marked: true, move: nil }, school_slug: slug)
      assert_response :unprocessable_entity
      patch_mark(@admin, @exercise, { marked: true, move: true, replace_block_id: "1" }, school_slug: slug)
      assert_response :unprocessable_entity
      refute @exercise.reload.course_review_work

      # Ordinary staff with edit access marks the first block (independent of study_helper_final_project)
      @project_block.update!(study_helper_final_project: true)
      patch_mark(@editor_instructor, @exercise, { marked: true }, school_slug: slug)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal({ "content_block" => { "id" => @exercise.id, "course_review_work" => true }, "cleared_block_ids" => [] }, response.parsed_body)
      assert @exercise.reload.course_review_work
      refute @exercise.study_helper_final_project
      assert @project_block.reload.study_helper_final_project, "course review mark never touches study_helper_final_project"
      assert_equal lesson_version, @lesson.reload.updated_at

      # Marking a second block in the same curriculum is refused with 409 naming the current block
      patch_mark(@admin, @project_block, { marked: true }, school_slug: slug)
      assert_response :conflict
      OpenapiContract.validate_request!(request)
      assert_equal "course_review_work_already_marked", response.parsed_body.fetch("code")
      assert_equal({
        "id" => @exercise.id,
        "title" => "Warmup exercise",
        "lesson_id" => @lesson.id,
        "lesson_title" => "Practice"
      }, response.parsed_body.fetch("current_block"))
      assert_includes response.parsed_body.fetch("error"), "Warmup exercise"
      assert_includes response.parsed_body.fetch("error"), "Practice"
      assert @exercise.reload.course_review_work
      refute @project_block.reload.course_review_work

      # Moving needs the block staff were shown: a missing or different one asks again
      patch_mark(@admin, @project_block, { marked: true, move: true }, school_slug: slug)
      assert_response :conflict
      patch_mark(@admin, @project_block, { marked: true, move: true, replace_block_id: @project_block.id }, school_slug: slug)
      assert_response :conflict
      assert_equal @exercise.id, response.parsed_body.dig("current_block", "id")
      assert @exercise.reload.course_review_work
      refute @project_block.reload.course_review_work

      # Explicitly moving the mark clears the previous block and marks the new one
      patch_mark(@admin, @project_block, { marked: true, move: true, replace_block_id: @exercise.id }, school_slug: slug)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal({ "content_block" => { "id" => @project_block.id, "course_review_work" => true }, "cleared_block_ids" => [ @exercise.id ] }, response.parsed_body)
      refute @exercise.reload.course_review_work
      assert @project_block.reload.course_review_work

      # Editor saves preserve the mark and direct block updates cannot change it
      as_user(@admin) do
        get "/api/v1/lessons/#{@project_lesson.id}/block_editor", headers: auth_headers(school_slug: slug)
      end
      assert_response :ok
      assert_equal true, response.parsed_body.dig("lesson", "content_blocks").first.fetch("course_review_work")
      assert_equal @project_block.id, response.parsed_body.dig("context", "course_review_work_block", "id")

      as_user(@admin) do
        patch "/api/v1/content_blocks/#{@exercise.id}", params: { course_review_work: true, title: "Warmup v2" },
          headers: auth_headers(school_slug: slug), as: :json
      end
      assert_response :ok
      assert_equal "Warmup v2", @exercise.reload.title
      refute @exercise.course_review_work

      # Clearing the mark works and is audited
      patch_mark(@admin, @project_block, { marked: false }, school_slug: slug)
      assert_response :ok
      refute @project_block.reload.course_review_work

      events = SchoolAuditEvent.where(action: "course_review.work_marked").order(:id).to_a
      assert_equal [ @exercise.id, @exercise.id, @project_block.id, @project_block.id ], events.map(&:subject_id)
      assert_equal [ [ false, true ], [ true, false ], [ false, true ], [ true, false ] ],
        events.map { |event| event.changeset.fetch("course_review_work") }

      cohort.destroy!
    end
  end

  test "another school's staff cannot mark a block" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@other_school.slug}"
    patch_mark(@other_admin, @exercise, { marked: true }, school_slug: @other_school.slug)
    assert_response :not_found
    refute @exercise.reload.course_review_work
    assert_empty SchoolAuditEvent.where(action: "course_review.work_marked")
  end

  test "two cohorts sharing one curriculum and one student in two courses see their own cohort review offer" do
    [ nil, "csg" ].each do |slugs|
      ENV["ACTIVE_SCHOOL_SLUGS"] = slugs
      slug = slugs ? "csg" : nil

      @project_block.update!(course_review_work: true)
      @exercise.update!(course_review_work: false)

      project_cohort = Cohort.create!(curriculum: @curriculum, school_id: @csg.id, name: "Project Cohort #{slugs || 'legacy'}",
        start_date: Date.current, status: :active, review_offer: "project", review_response_time: "within 5 Guam business days")
      none_cohort = Cohort.create!(curriculum: @curriculum, school_id: @csg.id, name: "No Review Cohort #{slugs || 'legacy'}",
        start_date: Date.current, status: :active, review_offer: "none", review_response_time: "within 1 day")
      check_card_blank_time = Cohort.create!(curriculum: @curriculum, school_id: @csg.id, name: "Check Card Blank #{slugs || 'legacy'}",
        start_date: Date.current, status: :active, review_offer: "check_card", review_response_time: nil)
      unset_cohort = Cohort.create!(curriculum: @curriculum, school_id: @csg.id, name: "Unset Cohort #{slugs || 'legacy'}",
        start_date: Date.current, status: :active, review_offer: nil, review_response_time: nil)

      # One student enrolled in all four cohorts sharing the same curriculum
      [ project_cohort, none_cohort, check_card_blank_time, unset_cohort ].each do |cohort|
        enrollment = Enrollment.create!(user: @student, cohort: cohort, status: :active)
        ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @module, unlocked: true)
      end

      # Project cohort on marked lesson: sees project offer, cohort's own reply time, and course_review_included: true
      as_user(@student) { get "/api/v1/lessons/#{@project_lesson.id}", params: { cohort_id: project_cohort.id }, headers: auth_headers(school_slug: slug) }
      assert_response :ok
      lesson = response.parsed_body.fetch("lesson")
      assert_equal "project", lesson.fetch("review_offer")
      assert_equal "within 5 Guam business days", lesson.fetch("instructor_response_target")
      block = lesson.fetch("content_blocks").sole
      assert_equal true, block.fetch("course_review_included")
      refute block.key?("course_review_work"), "students never receive the raw staff mark"

      # A marked block students no longer submit work on promises nothing
      @project_block.update!(submission_type: :manual_complete)
      as_user(@student) { get "/api/v1/lessons/#{@project_lesson.id}", params: { cohort_id: project_cohort.id }, headers: auth_headers(school_slug: slug) }
      assert_equal false, response.parsed_body.dig("lesson", "content_blocks").sole.fetch("course_review_included")
      @project_block.update!(submission_type: :repo_url_submission)

      # Project cohort on unmarked lesson: course_review_included: false
      as_user(@student) { get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: project_cohort.id }, headers: auth_headers(school_slug: slug) }
      assert_response :ok
      unmarked_blocks = response.parsed_body.dig("lesson", "content_blocks")
      assert unmarked_blocks.all? { |item| item.fetch("course_review_included") == false }

      # Same marked block for the same student in the `none` cohort: review_offer: none, nil reply time, course_review_included: false
      as_user(@student) { get "/api/v1/lessons/#{@project_lesson.id}", params: { cohort_id: none_cohort.id }, headers: auth_headers(school_slug: slug) }
      assert_response :ok
      none_lesson = response.parsed_body.fetch("lesson")
      assert_equal "none", none_lesson.fetch("review_offer")
      assert_nil none_lesson.fetch("instructor_response_target")
      assert_equal false, none_lesson.fetch("content_blocks").sole.fetch("course_review_included")

      # Check card cohort with blank reply time: NEVER falls back to school default
      as_user(@student) { get "/api/v1/lessons/#{@project_lesson.id}", params: { cohort_id: check_card_blank_time.id }, headers: auth_headers(school_slug: slug) }
      assert_response :ok
      cc_lesson = response.parsed_body.fetch("lesson")
      assert_equal "check_card", cc_lesson.fetch("review_offer")
      assert_nil cc_lesson.fetch("instructor_response_target")
      assert_equal true, cc_lesson.fetch("content_blocks").sole.fetch("course_review_included")

      # Unset cohort: inherits school default
      as_user(@student) { get "/api/v1/lessons/#{@project_lesson.id}", params: { cohort_id: unset_cohort.id }, headers: auth_headers(school_slug: slug) }
      assert_response :ok
      unset_lesson = response.parsed_body.fetch("lesson")
      assert_nil unset_lesson.fetch("review_offer")
      assert_equal "usually reviewed within 2 days", unset_lesson.fetch("instructor_response_target")

      [ project_cohort, none_cohort, check_card_blank_time, unset_cohort ].each(&:destroy!)
    end
  end

  test "course promising review with no marked work warns staff without blocking checkout" do
    [ nil, "csg" ].each do |slugs|
      ENV["ACTIVE_SCHOOL_SLUGS"] = slugs
      slug = slugs ? "csg" : nil

      @project_block.update!(course_review_work: false)
      cohort = Cohort.create!(
        curriculum: @curriculum, school_id: @csg.id, name: "Offering #{slugs || 'legacy'}",
        course_delivery: :self_paced, start_date: Date.current, status: :active,
        review_offer: "project", review_response_time: "within 5 Guam business days",
        public_title: "Web Lab", public_description: "Learn web.", public_image_url: "https://example.invalid/web.png",
        public_price_cents: 19_900, stripe_price_id: "price_review_test_1",
        purchase_terms_text: "Synthetic terms.",
        settings: { "offering_price_verified" => { "stripe_price_id" => "price_review_test_1", "price_cents" => 19_900, "verified_at" => Time.current.iso8601 } }
      )
      cohort.cohort_instructor_assignments.create!(user: @editor_instructor, school_id: @csg.id)
      cohort.update!(support_instructor: @editor_instructor)

      # Staff see course_review_work_marked: false, yet readiness does not block checkout
      as_user(@admin) { get "/api/v1/cohorts/#{cohort.id}", headers: auth_headers(school_slug: slug) }
      assert_response :ok
      assert_equal false, response.parsed_body.dig("cohort", "course_review_work_marked")
      assert_nil response.parsed_body.dig("cohort", "course_review_work_block")
      assert cohort.offering_readiness(context: slug ? SchoolContext.new(user_id: @admin.id, school_id: @csg.id, school_slug: @csg.slug, membership_id: nil, state: "active", role: "admin") : nil).values.all?

      as_user(@admin) { get "/api/v1/cohorts/#{cohort.id}/feature_settings", headers: auth_headers(school_slug: slug) }
      assert_response :ok
      assert_equal false, response.parsed_body.fetch("course_review_work_marked")

      as_user(@admin) { post "/api/v1/cohorts/#{cohort.id}/setup_readiness", params: {}, headers: auth_headers(school_slug: slug), as: :json }
      assert_response :ok
      assert_equal false, response.parsed_body.fetch("course_review_work_marked")
      refute response.parsed_body.fetch("readiness").key?("course_review_work_marked")

      # Marking the block flips the advisory status to true and names the block
      @project_block.update!(course_review_work: true)
      as_user(@admin) { get "/api/v1/cohorts/#{cohort.id}/feature_settings", headers: auth_headers(school_slug: slug) }
      assert_response :ok
      assert_equal true, response.parsed_body.fetch("course_review_work_marked")
      assert_equal @project_block.id, response.parsed_body.dig("course_review_work_block", "id")

      # Unpublishing the marked lesson drops course_review_work_marked back to false
      @project_lesson.update!(published: false)
      as_user(@admin) { get "/api/v1/cohorts/#{cohort.id}/feature_settings", headers: auth_headers(school_slug: slug) }
      assert_response :ok
      assert_equal false, response.parsed_body.fetch("course_review_work_marked")
      @project_lesson.update!(published: true)

      # A marked block that stops being an exercise shows no promise to students, so it doesn't count
      exercise_type = @project_block.block_type
      @project_block.update_columns(block_type: "text")
      as_user(@admin) { get "/api/v1/cohorts/#{cohort.id}/feature_settings", headers: auth_headers(school_slug: slug) }
      assert_response :ok
      assert_equal false, response.parsed_body.fetch("course_review_work_marked")
      @project_block.update_columns(block_type: exercise_type)

      cohort.destroy!
    end
  end

  test "staff never see or move a mark on content their school doesn't own" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    @exercise.update!(course_review_work: true, title: "Unowned exercise")
    ContentBlock.where(id: @exercise.id).update_all(school_id: nil, curriculum_id: nil)

    as_user(@admin) { get "/api/v1/lessons/#{@project_lesson.id}/block_editor", headers: auth_headers(school_slug: "csg") }
    assert_response :ok
    assert_nil response.parsed_body.dig("context", "course_review_work_block")

    patch_mark(@admin, @project_block, { marked: true, move: true }, school_slug: "csg")
    assert_response :ok
    assert_empty response.parsed_body.fetch("cleared_block_ids")
    assert @exercise.reload.course_review_work, "content outside the school is left alone"
    assert @project_block.reload.course_review_work
  end

  test "only work students submit can be marked or counted, and a type change clears the mark" do
    [ nil, "csg" ].each do |slugs|
      ENV["ACTIVE_SCHOOL_SLUGS"] = slugs
      @exercise.update_columns(submission_type: "manual_complete", block_type: "exercise", course_review_work: false)
      patch_mark(@admin, @exercise.reload, { marked: true }, school_slug: slugs)
      assert_response :unprocessable_entity
      assert_includes response.body, "work students submit"

      @exercise.update!(submission_type: :text_submission)
      patch_mark(@admin, @exercise, { marked: true }, school_slug: slugs)
      assert_response :ok
      cohort = Cohort.create!(curriculum: @curriculum, school_id: @csg.id, name: "Counted #{slugs || 'legacy'}", start_date: Date.current,
        status: :active, course_delivery: :self_paced, review_offer: "project", review_response_time: "within 5 Guam business days")
      assert_equal @exercise.id, cohort.course_review_work_block(context: nil)&.id

      # The list leaves the lookup to the cohort's own page.
      as_user(@admin) { get "/api/v1/cohorts", headers: auth_headers(school_slug: slugs) }
      assert_response :ok
      refute response.parsed_body.fetch("cohorts").any? { |item| item.key?("course_review_work_marked") }

      @exercise.reload.update!(submission_type: :manual_complete)
      assert_nil cohort.course_review_work_block(context: nil)

      @exercise.update!(block_type: :text)
      refute @exercise.reload.course_review_work
      patch_mark(@admin, @project_block, { marked: true }, school_slug: slugs)
      assert_response :ok
      patch_mark(@admin, @project_block, { marked: false }, school_slug: slugs)
      cohort.destroy!
    end
  end

  test "marking a block deleted a moment earlier reports it missing" do
    stale = ContentBlock.includes(lesson: { curriculum_module: :curriculum }).find(@exercise.id)
    assert_raises(ActiveRecord::RecordNotFound) do
      CourseReviewWorkMark.new(stale, before_lock: -> { ContentBlock.where(id: stale.id).delete_all }).call(marked: true)
    end
  end

  test "curriculum copy carries the mark to the copy while lesson duplicate clears it" do
    @project_block.update!(course_review_work: true)
    context = SchoolContext.new(user_id: @admin.id, school_id: @csg.id, school_slug: @csg.slug, membership_id: nil, state: "active", role: "admin")

    # LessonDuplicate inside the same curriculum never carries the mark
    duplicated_lesson = LessonDuplicate.new(lesson: @project_lesson, user: @admin, context: SchoolContext.enabled? ? context : nil).duplicate!
    assert @project_block.reload.course_review_work
    refute duplicated_lesson.content_blocks.sole.course_review_work
    duplicated_lesson.destroy!

    # CurriculumCopyForCohort carries the mark onto the cohort's copied curriculum
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    cohort_a = Cohort.create!(curriculum: @curriculum, school_id: @csg.id, name: "Copy A", start_date: Date.current, status: :active)
    cohort_b = Cohort.create!(curriculum: @curriculum, school_id: @csg.id, name: "Copy B", start_date: Date.current, status: :active)

    result = CurriculumCopyForCohort.new(cohort: cohort_a, user: @admin, source_curriculum_id: @curriculum.id, context: context).copy!
    copied_curriculum = result.copy.copy_curriculum
    assert @curriculum.course_review_work_any_block.present?, "source curriculum keeps its mark"
    assert copied_curriculum.course_review_work_any_block.present?, "copied curriculum carries the mark"
    assert_equal "Capstone project", copied_curriculum.course_review_work_any_block.title
    assert_not_equal @project_block.id, copied_curriculum.course_review_work_any_block.id
    assert_equal cohort_b.curriculum_id, @curriculum.id

    # AuthoringCloneService whole-curriculum copy carries the mark; single-module copy clears it
    cloned_curriculum = AuthoringCloneService.new(
      user: @admin, kind: "curriculum", source_id: @curriculum.id,
      attributes: { name: "Cloned Web Lab", client_request_id: "clone-curriculum-review-1" },
      context: context
    ).call.record
    assert cloned_curriculum.course_review_work_any_block.present?, "cloned curriculum carries the mark"
    assert_equal "Capstone project", cloned_curriculum.course_review_work_any_block.title
    assert_not_equal @project_block.id, cloned_curriculum.course_review_work_any_block.id

    cloned_module = AuthoringCloneService.new(
      user: @admin, kind: "module", source_id: @module.id,
      attributes: { curriculum_id: cloned_curriculum.id, position: 1, name: "Extra Unit", client_request_id: "clone-module-review-1" },
      context: context
    ).call.record
    refute ContentBlock.where(lesson_id: cloned_module.all_lessons.select(:id), course_review_work: true).exists?,
      "a cloned module never carries a second course review mark into its target curriculum"
  end

  private

  def create_user(role, slug, school:)
    person = User.create!(
      clerk_id: "clerk_course_review_#{slug}",
      email: "#{slug}-course-review@example.invalid",
      first_name: slug.titleize,
      last_name: "Tester",
      role: role
    )
    membership = school.school_memberships.find_or_initialize_by(user: person)
    membership.update!(role: role, state: :active)
    person
  end

  def auth_headers(school_slug: nil)
    headers = { "Authorization" => "Bearer test_token" }
    headers["X-School-Slug"] = school_slug if school_slug
    headers
  end

  def patch_mark(person, block, body, school_slug: nil)
    as_user(person) do
      patch "/api/v1/content_blocks/#{block.id}/course_review_work", params: body,
        headers: auth_headers(school_slug: school_slug), as: :json
    end
  end

  def as_user(person)
    payload = { "sub" => person.clerk_id, "email" => person.email, "first_name" => person.first_name, "last_name" => person.last_name, "iss" => "https://test.clerk.invalid" }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
