require "test_helper"

class SchoolCurriculumAuthoringTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"

    @admin = User.create!(email: "csg-admin@example.test", clerk_id: "w2p3-csg-admin", role: :admin, first_name: "CSG", last_name: "Admin")
    @instructor = User.create!(email: "csg-inst@example.test", clerk_id: "w2p3-csg-inst", role: :instructor, first_name: "CSG", last_name: "Instructor")
    @student = User.create!(email: "csg-stu@example.test", clerk_id: "w2p3-csg-stu", role: :student, first_name: "CSG", last_name: "Student")
    @foreign_admin = User.create!(email: "other-admin@example.test", clerk_id: "w2p3-other-admin", role: :admin, first_name: "Other", last_name: "Admin")
    @foreign_instructor = User.create!(email: "other-inst@example.test", clerk_id: "w2p3-other-inst", role: :instructor, first_name: "Other", last_name: "Inst")
    # Dual-role user: global users.role = :admin, admin in Actualize, STUDENT in CSG!
    @dual_role = User.create!(email: "dual@example.test", clerk_id: "w2p3-dual", role: :admin, first_name: "Dual", last_name: "Role")

    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @dual_role, role: :student, state: :active)
    @other.school_memberships.create!(user: @foreign_admin, role: :admin, state: :active)
    @other.school_memberships.create!(user: @foreign_instructor, role: :instructor, state: :active)
    @other.school_memberships.create!(user: @dual_role, role: :admin, state: :active)

    @curriculum = Curriculum.create!(name: "CSG Core", status: :active, school_id: @csg.id)
    @module = @curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @module_two = @curriculum.modules.create!(name: "Week 2", position: 1, day_offset: 7, schedule_days: "daily")
    @lesson = @module.all_lessons.create!(title: "Intro Exercise", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    @objective = @curriculum.learning_objectives.create!(code: "CSG.1", title: "Loops", success_criteria: "Write a loop")
    @inactive_objective = @curriculum.learning_objectives.create!(code: "CSG.OFF", title: "Hidden Obj", success_criteria: "Hidden", active: false)
    @rubric = @curriculum.rubrics.create!(
      title: "CSG Rubric",
      rubric_criteria_attributes: [ { title: "Clarity", description: "Clear code", learning_objective: @objective } ]
    )
    @inactive_rubric = @curriculum.rubrics.create!(
      title: "Draft Rubric", active: false,
      rubric_criteria_attributes: [ { title: "Draft", description: "Not published" } ]
    )
    @exercise_block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Build FizzBuzz",
      body: "Write FizzBuzz", solution: "SECRET_STAFF_SOLUTION_CSG",
      filename: "fizzbuzz.rb", submission_type: :text_submission, rubric: @rubric
    )
    @checkpoint_block = @lesson.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Quick Check")
    @check = @checkpoint_block.create_knowledge_check!(
      prompt: "Which keyword starts a method?", options: %w[def fn func],
      correct_option: 0, explanation: "SECRET_EXPLANATION_CSG", learning_objective: @objective
    )
    @video_block = @lesson.content_blocks.create!(
      block_type: :video, position: 2, title: "Intro Video",
      video_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    )
    @lesson.objective_alignments.create!(learning_objective: @objective, content_block: @exercise_block, position: 0)
    @lesson.objective_alignments.create!(learning_objective: @inactive_objective, content_block: nil, position: 1)

    @cohort = Cohort.create!(name: "CSG Cohort 1", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current - 5, status: :active)
    @cohort.cohort_instructor_assignments.create!(user: @instructor, can_edit_lessons: true, edit_granted_by: @admin, edit_granted_at: Time.current)
    @enrollment = @cohort.enrollments.create!(user: @student, status: :active)
    @enrollment.module_assignments.create!(curriculum_module: @module, unlocked: true)
    @dual_enrollment = @cohort.enrollments.create!(user: @dual_role, status: :active)
    @dual_enrollment.module_assignments.create!(curriculum_module: @module, unlocked: true)

    # Foreign school tree
    @foreign_curriculum = Curriculum.create!(name: "Actualize Core", status: :active, school_id: @other.id)
    @foreign_module = @foreign_curriculum.modules.create!(name: "Actualize Week 1", position: 0, schedule_days: "daily")
    @foreign_lesson = @foreign_module.all_lessons.create!(title: "Foreign Lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    @foreign_objective = @foreign_curriculum.learning_objectives.create!(code: "ACT.1", title: "Foreign Obj", success_criteria: "Pass")
    @foreign_rubric = @foreign_curriculum.rubrics.create!(
      title: "Foreign Rubric",
      rubric_criteria_attributes: [ { title: "Foreign", description: "Foreign criteria", learning_objective: @foreign_objective } ]
    )
    @foreign_block = @foreign_lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Foreign Ex",
      body: "Foreign prompt", solution: "SECRET_FOREIGN_SOLUTION"
    )
    @foreign_cohort = Cohort.create!(name: "Actualize Cohort 1", curriculum: @foreign_curriculum, school_id: @other.id, start_date: Date.current - 5, status: :active)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "Chicago checkout offerings become live on the cohort's local start date" do
    headers = auth(@foreign_admin, @other.slug)
    path = "/api/v1/curricula/#{@foreign_curriculum.id}"
    travel_to Time.utc(2026, 7, 6, 14) do
      @foreign_cohort.update!(start_date: Date.new(2026, 7, 7), status: :upcoming, course_delivery: "guided", public_checkout_enabled: true)
      get path, headers: headers
      assert_response :ok
      assert_empty response.parsed_body.dig("curriculum", "live_checkout_offerings")
    end

    travel_to Time.utc(2026, 7, 7, 5, 5) do
      get path, headers: headers
      assert_response :ok
      assert_equal [ @foreign_cohort.id ], response.parsed_body.dig("curriculum", "live_checkout_offerings").pluck("id")
    end
  end

  test "curricula CRUD scopes by school and denies foreign reads/writes and cross-school staff" do
    get "/api/v1/curricula", headers: auth(@admin, "csg")
    assert_response :ok
    ids = response.parsed_body.fetch("curricula").map { |c| c["id"] }
    assert_equal [ @curriculum.id ], ids

    get "/api/v1/curricula/#{@curriculum.id}", headers: auth(@instructor, "csg")
    assert_response :ok
    assert_equal true, response.parsed_body.dig("curriculum", "editing", "can_edit")

    # Foreign curriculum returns 404
    get "/api/v1/curricula/#{@foreign_curriculum.id}", headers: auth(@admin, "csg")
    assert_response :not_found
    patch "/api/v1/curricula/#{@foreign_curriculum.id}",
      params: { name: "Hijack", base_updated_at: @foreign_curriculum.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    delete "/api/v1/curricula/#{@foreign_curriculum.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    # Foreign admin cannot use CSG selector (403)
    get "/api/v1/curricula", headers: auth(@foreign_admin, "csg")
    assert_response :forbidden

    # Dual-role user acting in CSG (student role) is forbidden on staff curriculum endpoints
    get "/api/v1/curricula", headers: auth(@dual_role, "csg")
    assert_response :forbidden
    post "/api/v1/curricula", params: { name: "Blocked" }, headers: auth(@dual_role, "csg"), as: :json
    assert_response :forbidden

    # Same-school create, update, destroy stamp school_id
    post "/api/v1/curricula", params: { name: "New CSG Course", total_weeks: 4 }, headers: auth(@admin, "csg"), as: :json
    assert_response :created
    created = Curriculum.find(response.parsed_body.dig("curriculum", "id"))
    assert_equal @csg.id, created.school_id

    patch "/api/v1/curricula/#{created.id}",
      params: { name: "Renamed CSG Course", base_updated_at: created.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok

    delete "/api/v1/curricula/#{created.id}", headers: auth(@admin, "csg")
    assert_response :no_content
  end

  test "modules CRUD, reorder, and read access enforce school isolation and hide solutions from learners" do
    get "/api/v1/curricula/#{@curriculum.id}/modules", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/curricula/#{@foreign_curriculum.id}/modules", headers: auth(@admin, "csg")
    assert_response :not_found

    # Staff show includes solution; learner (and dual-role student!) never sees solution
    get "/api/v1/modules/#{@module.id}", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.body, "SECRET_STAFF_SOLUTION_CSG"

    [ @student, @dual_role ].each do |learner|
      get "/api/v1/modules/#{@module.id}", headers: auth(learner, "csg")
      assert_response :ok
      refute_includes response.body, "SECRET_STAFF_SOLUTION_CSG"
      refute_includes response.body, "SECRET_EXPLANATION_CSG"
    end

    # Dual-role student cannot bypass enrollment gate on unassigned module_two
    get "/api/v1/modules/#{@module_two.id}", headers: auth(@dual_role, "csg")
    assert_response :forbidden

    # Foreign module denied (404)
    get "/api/v1/modules/#{@foreign_module.id}", headers: auth(@admin, "csg")
    assert_response :not_found
    patch "/api/v1/modules/#{@foreign_module.id}",
      params: { name: "Hijack", base_updated_at: @foreign_module.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    delete "/api/v1/modules/#{@foreign_module.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    # Create, update, reorder, destroy same-school
    post "/api/v1/curricula/#{@curriculum.id}/modules", params: { name: "Week 3", position: 2 }, headers: auth(@admin, "csg"), as: :json
    assert_response :created
    mod3 = CurriculumModule.find(response.parsed_body.dig("module", "id"))
    assert_equal @csg.id, mod3.school_id

    patch "/api/v1/modules/#{mod3.id}",
      params: { name: "Week 3 Edited", base_updated_at: mod3.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok

    post "/api/v1/curricula/#{@curriculum.id}/modules/reorder",
      params: { module_ids: [ @module.id, mod3.id, @module_two.id ] },
      headers: auth(@admin, "csg"), as: :json
    assert_response :no_content

    post "/api/v1/curricula/#{@foreign_curriculum.id}/modules/reorder",
      params: { module_ids: [ @foreign_module.id ] },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    delete "/api/v1/modules/#{mod3.id}", headers: auth(@admin, "csg")
    assert_response :no_content
  end

  test "lessons never leak staff solutions or answer keys to learners including dual-role accounts" do
    # Staff sees solution, answer key, inactive objective
    get "/api/v1/lessons/#{@lesson.id}", headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.body, "SECRET_STAFF_SOLUTION_CSG"
    assert_includes response.body, "SECRET_EXPLANATION_CSG"
    staff_blocks = response.parsed_body.dig("lesson", "content_blocks")
    check_block = staff_blocks.find { |b| b["block_type"] == "checkpoint" }
    assert_equal 0, check_block.dig("knowledge_check", "correct_option")
    assert_equal "SECRET_EXPLANATION_CSG", check_block.dig("knowledge_check", "explanation")

    # Both ordinary student and dual-role user (admin in Actualize, student in CSG) MUST NOT receive keys
    [ @student, @dual_role ].each do |learner|
      get "/api/v1/lessons/#{@lesson.id}", headers: auth(learner, "csg")
      assert_response :ok
      refute_includes response.body, "SECRET_STAFF_SOLUTION_CSG", "Solution leaked to #{learner.email}"
      refute_includes response.body, "SECRET_EXPLANATION_CSG", "Answer explanation leaked to #{learner.email}"
      refute_includes response.body, "CSG.OFF", "Inactive objective leaked to #{learner.email}"
      lesson_json = response.parsed_body.fetch("lesson")
      lesson_json.fetch("content_blocks").each do |block|
        refute block.key?("solution"), "solution key present for learner"
        if (kc = block["knowledge_check"])
          refute kc.key?("correct_option"), "correct_option leaked at top level"
          refute kc.key?("explanation"), "explanation leaked at top level"
          refute kc.key?("learning_objective_id"), "learning_objective_id leaked"
        end
      end
    end

    # Inactive rubric is hidden from learners
    @exercise_block.update!(rubric: @inactive_rubric)
    get "/api/v1/lessons/#{@lesson.id}", headers: auth(@dual_role, "csg")
    assert_response :ok
    ex_json = response.parsed_body.dig("lesson", "content_blocks").find { |b| b["id"] == @exercise_block.id }
    assert_nil ex_json["rubric"]

    # Foreign lesson denied (404)
    get "/api/v1/lessons/#{@foreign_lesson.id}", headers: auth(@admin, "csg")
    assert_response :not_found
    get "/api/v1/lessons/#{@foreign_lesson.id}", headers: auth(@student, "csg")
    assert_response :not_found

    # LessonReadAccess check, check_many, and lookup agree and deny foreign school
    SchoolContext::Request.set(context: SchoolContext.resolve(user: @dual_role, selector: "csg")) do
      ctx = SchoolContext.current
      assert LessonReadAccess.check(@dual_role, @lesson, context: ctx).allowed?
      assert LessonReadAccess.lookup(@dual_role, @lesson.id, context: ctx).allowed?
      refute LessonReadAccess.check(@dual_role, @foreign_lesson, context: ctx).allowed?
      assert_nil LessonReadAccess.lookup(@dual_role, @foreign_lesson.id, context: ctx)
      many = LessonReadAccess.check_many(@dual_role, [ @lesson, @foreign_lesson ], context: ctx)
      assert many.fetch(@lesson.id).allowed?
      refute many.fetch(@foreign_lesson.id).allowed?
    end
  end

  test "lessons CRUD, create_exercise, update_editor, archive, restore, move, duplicate, and destroy scope by school" do
    get "/api/v1/modules/#{@module.id}/lessons", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/modules/#{@foreign_module.id}/lessons", headers: auth(@admin, "csg")
    assert_response :not_found

    post "/api/v1/modules/#{@module.id}/lessons",
      params: { title: "New Reading", lesson_type: "reading", position: 1, release_day: 0 },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    reading = Lesson.find(response.parsed_body.dig("lesson", "id"))
    assert_equal [ @csg.id, @curriculum.id ], [ reading.school_id, reading.curriculum_id ]

    post "/api/v1/modules/#{@foreign_module.id}/lessons",
      params: { title: "Bad", lesson_type: "reading", position: 1, release_day: 0 },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    post "/api/v1/modules/#{@module.id}/exercises",
      params: { title: "Exercise Two", release_day: 0, instructions: "Do work", solution: "Answer", filename: "ex2.rb" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    ex2 = Lesson.find(response.parsed_body.dig("lesson", "id"))
    assert_equal [ @csg.id, @curriculum.id ], [ ex2.school_id, ex2.curriculum_id ]
    assert_equal [ @csg.id, @curriculum.id ], [ ex2.content_blocks.sole.school_id, ex2.content_blocks.sole.curriculum_id ]

    post "/api/v1/modules/#{@foreign_module.id}/exercises",
      params: { title: "Foreign Ex", release_day: 0, instructions: "No" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    patch "/api/v1/lessons/#{reading.id}",
      params: { title: "Updated Reading", base_updated_at: reading.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    patch "/api/v1/lessons/#{@foreign_lesson.id}",
      params: { title: "Hijack", base_updated_at: @foreign_lesson.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Granted instructor can save update_editor on unshared same-school lesson, but foreign objective returns 404
    patch "/api/v1/lessons/#{ex2.id}/editor",
      params: { editor: { title: "Edited By Inst", base_updated_at: ex2.reload.updated_at.iso8601(6), alignments: [ { learning_objective_id: @foreign_objective.id } ] } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :not_found

    patch "/api/v1/lessons/#{ex2.id}/editor",
      params: { editor: { title: "Edited By Inst", base_updated_at: ex2.reload.updated_at.iso8601(6), alignments: [ { learning_objective_id: @objective.id } ] } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    assert_equal [ @csg.id, @curriculum.id ], [ ex2.objective_alignments.sole.school_id, ex2.objective_alignments.sole.curriculum_id ]

    patch "/api/v1/lessons/#{@foreign_lesson.id}/editor",
      params: { editor: { title: "Hijack", base_updated_at: @foreign_lesson.updated_at.iso8601(6) } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Duplicate, archive, restore, move, destroy
    post "/api/v1/lessons/#{ex2.id}/duplicate", headers: auth(@admin, "csg")
    assert_response :created
    dup_lesson = Lesson.find(response.parsed_body.dig("lesson", "id"))
    assert_equal [ @csg.id, @curriculum.id ], [ dup_lesson.school_id, dup_lesson.curriculum_id ]
    assert_equal [ @csg.id, @curriculum.id ], [ dup_lesson.content_blocks.sole.school_id, dup_lesson.content_blocks.sole.curriculum_id ]
    post "/api/v1/lessons/#{@foreign_lesson.id}/duplicate", headers: auth(@admin, "csg")
    assert_response :not_found

    patch "/api/v1/lessons/#{reading.id}/archive",
      params: { base_updated_at: reading.reload.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    patch "/api/v1/lessons/#{reading.id}/restore",
      params: { base_updated_at: reading.reload.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    patch "/api/v1/lessons/#{@foreign_lesson.id}/archive",
      params: { base_updated_at: @foreign_lesson.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    patch "/api/v1/lessons/#{@foreign_lesson.id}/restore",
      params: { base_updated_at: @foreign_lesson.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Move into foreign module rejected (422 module_mismatch), same-school move succeeds
    post "/api/v1/lessons/#{reading.id}/move",
      params: { module_id: @foreign_module.id, release_day: 0, position: 0, base_updated_at: reading.reload.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :unprocessable_entity
    post "/api/v1/lessons/#{reading.id}/move",
      params: { module_id: @module_two.id, release_day: 0, position: 0, base_updated_at: reading.reload.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    assert_equal @module_two.id, reading.reload.module_id
    post "/api/v1/lessons/#{@foreign_lesson.id}/move",
      params: { module_id: @module.id, release_day: 0, position: 0, base_updated_at: @foreign_lesson.updated_at.iso8601(6) },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    delete "/api/v1/lessons/#{dup_lesson.id}", headers: auth(@admin, "csg")
    assert_response :no_content
    delete "/api/v1/lessons/#{@foreign_lesson.id}", headers: auth(@admin, "csg")
    assert_response :not_found
  end

  test "lesson block editor snapshot and save enforce school ownership and reject foreign associations" do
    get "/api/v1/lessons/#{@lesson.id}/block_editor", headers: auth(@instructor, "csg")
    assert_response :ok
    assert_equal true, response.parsed_body.dig("access", "can_edit")

    # Student / dual-role student forbidden
    get "/api/v1/lessons/#{@lesson.id}/block_editor", headers: auth(@dual_role, "csg")
    assert_response :forbidden

    # Foreign lesson returns 404
    get "/api/v1/lessons/#{@foreign_lesson.id}/block_editor", headers: auth(@admin, "csg")
    assert_response :not_found

    # Save rejecting foreign rubric and missing rubric with the exact same 404 (no ID oracle / no FK error)
    blocks_payload = [
      { id: @exercise_block.id, block_type: "exercise", title: "Build FizzBuzz", body: "Updated", solution: "Sol", rubric_id: @foreign_rubric.id },
      { id: @checkpoint_block.id, block_type: "checkpoint", title: "Quick Check", knowledge_check: { prompt: "Q?", options: %w[A B], correct_option: 0, explanation: "A" } },
      { id: @video_block.id, block_type: "video", title: "Intro Video" }
    ]
    put "/api/v1/lessons/#{@lesson.id}/block_editor",
      params: { lesson: { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: "Intro", blocks: blocks_payload } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :not_found
    foreign_rubric_error = response.parsed_body.slice("status", "error")
    assert_equal({ "status" => 404, "error" => "Not Found" }, foreign_rubric_error)

    blocks_payload[0][:rubric_id] = 999_999_999
    put "/api/v1/lessons/#{@lesson.id}/block_editor",
      params: { lesson: { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: "Intro", blocks: blocks_payload } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :not_found
    assert_equal foreign_rubric_error, response.parsed_body.slice("status", "error")

    # Checkpoint objective ID oracle in block_editor and legacy /editor: foreign and missing return identical 404
    blocks_payload[0][:rubric_id] = @rubric.id
    blocks_payload[1][:knowledge_check][:learning_objective_id] = @foreign_objective.id
    put "/api/v1/lessons/#{@lesson.id}/block_editor",
      params: { lesson: { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: "Intro", blocks: blocks_payload } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :not_found
    foreign_obj_error = response.parsed_body.slice("status", "error")
    assert_equal({ "status" => 404, "error" => "Not Found" }, foreign_obj_error)

    blocks_payload[1][:knowledge_check][:learning_objective_id] = 999_999_999
    put "/api/v1/lessons/#{@lesson.id}/block_editor",
      params: { lesson: { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: "Intro", blocks: blocks_payload } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :not_found
    assert_equal foreign_obj_error, response.parsed_body.slice("status", "error")
    blocks_payload[1][:knowledge_check].delete(:learning_objective_id)

    patch "/api/v1/lessons/#{@lesson.id}/editor",
      params: {
        editor: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6),
          retrieval_check: {
            enabled: true, content_block_id: @checkpoint_block.id, title: "Quick Check",
            prompt: "Q?", options: %w[A B], correct_option: 0, explanation: "A",
            learning_objective_id: @foreign_objective.id
          }
        }
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :not_found
    legacy_foreign_obj_error = response.parsed_body.slice("status", "error")
    assert_equal({ "status" => 404, "error" => "Not Found" }, legacy_foreign_obj_error)

    patch "/api/v1/lessons/#{@lesson.id}/editor",
      params: {
        editor: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6),
          retrieval_check: {
            enabled: true, content_block_id: @checkpoint_block.id, title: "Quick Check",
            prompt: "Q?", options: %w[A B], correct_option: 0, explanation: "A",
            learning_objective_id: 999_999_999
          }
        }
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :not_found
    assert_equal legacy_foreign_obj_error, response.parsed_body.slice("status", "error")

    # Valid same-school save with new block + alignment stamps school_id & curriculum_id
    blocks_payload[0][:rubric_id] = @rubric.id
    blocks_payload << { client_id: "new-text", block_type: "text", title: "Notes", body: "Read me" }
    put "/api/v1/lessons/#{@lesson.id}/block_editor",
      params: {
        lesson: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6),
          title: "Intro Updated",
          blocks: blocks_payload,
          alignments: [ { learning_objective_id: @objective.id, block_client_id: "new-text" } ]
        }
      },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    new_block = @lesson.content_blocks.find_by!(title: "Notes")
    assert_equal [ @csg.id, @curriculum.id ], [ new_block.school_id, new_block.curriculum_id ]

    put "/api/v1/lessons/#{@foreign_lesson.id}/block_editor",
      params: { lesson: { base_updated_at: @foreign_lesson.updated_at.iso8601(6), title: "Hijack", blocks: [] } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
  end

  test "content blocks CRUD and video endpoints enforce school isolation and deny learners staff routes" do
    attach_legacy_video
    # Staff CRUD same-school
    get "/api/v1/lessons/#{@lesson.id}/content_blocks", headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/content_blocks/#{@exercise_block.id}", headers: auth(@instructor, "csg")
    assert_response :ok
    assert_equal "SECRET_STAFF_SOLUTION_CSG", response.parsed_body.dig("content_block", "solution")

    # Dual-role student denied staff routes (never receives solution)
    get "/api/v1/lessons/#{@lesson.id}/content_blocks", headers: auth(@dual_role, "csg")
    assert_response :forbidden
    get "/api/v1/content_blocks/#{@exercise_block.id}", headers: auth(@dual_role, "csg")
    assert_response :forbidden

    # Foreign lesson/block returns 404
    get "/api/v1/lessons/#{@foreign_lesson.id}/content_blocks", headers: auth(@admin, "csg")
    assert_response :not_found
    get "/api/v1/content_blocks/#{@foreign_block.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    post "/api/v1/lessons/#{@lesson.id}/content_blocks",
      params: { block_type: "text", title: "Extra", body: "Hello", position: 5 },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    extra = ContentBlock.find(response.parsed_body.dig("content_block", "id"))
    assert_equal [ @csg.id, @curriculum.id ], [ extra.school_id, extra.curriculum_id ]

    patch "/api/v1/content_blocks/#{extra.id}", params: { title: "Extra Edited" }, headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    delete "/api/v1/content_blocks/#{extra.id}", headers: auth(@instructor, "csg")
    assert_response :no_content

    patch "/api/v1/content_blocks/#{@foreign_block.id}", params: { title: "Hijack" }, headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    delete "/api/v1/content_blocks/#{@foreign_block.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    # Video presign & stream with stubbed S3Service
    with_stubbed_s3 do
      post "/api/v1/video_presign", params: { lesson_id: @lesson.id, filename: "clip.mp4", content_type: "video/mp4" }, headers: auth(@instructor, "csg"), as: :json
      assert_response :ok
      assert_equal "no-store", response.headers["Cache-Control"]
      post "/api/v1/video_presign", params: { filename: "clip.mp4", content_type: "video/mp4" }, headers: auth(@dual_role, "csg"), as: :json
      assert_response :forbidden

      post "/api/v1/content_blocks/#{@video_block.id}/video_presign", params: { filename: "v.mp4", content_type: "video/mp4" }, headers: auth(@instructor, "csg"), as: :json
      assert_response :ok
      assert_equal "no-store", response.headers["Cache-Control"]
      post "/api/v1/content_blocks/#{@foreign_block.id}/video_presign", params: { filename: "v.mp4", content_type: "video/mp4" }, headers: auth(@admin, "csg"), as: :json
      assert_response :not_found

      get "/api/v1/content_blocks/#{@video_block.id}/video_stream", headers: auth(@student, "csg")
      assert_response :ok
      get "/api/v1/content_blocks/#{@video_block.id}/video_stream", headers: auth(@dual_role, "csg")
      assert_response :ok
      get "/api/v1/content_blocks/#{@foreign_block.id}/video_stream", headers: auth(@admin, "csg")
      assert_response :not_found
      get "/api/v1/content_blocks/#{@foreign_block.id}/video_stream", headers: auth(@student, "csg")
      assert_response :not_found

      foreign_key = "content_videos/00000000-0000-0000-0000-000000000099/other_school.mp4"
      post "/api/v1/lessons/#{@lesson.id}/content_blocks",
        params: { block_type: "video", title: "Foreign Key", position: 6, s3_video_key: foreign_key, s3_video_content_type: "video/mp4", s3_video_size: 1024 },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", response.parsed_body["code"]

      patch "/api/v1/content_blocks/#{@video_block.id}",
        params: { s3_video_key: foreign_key, s3_video_content_type: "video/mp4", s3_video_size: 1024 },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", response.parsed_body["code"]

      post "/api/v1/modules/#{@module.id}/exercises",
        params: { title: "Foreign Video Exercise", release_day: 0, s3_video_key: foreign_key, s3_video_content_type: "video/mp4", s3_video_size: 1024 },
        headers: auth(@admin, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_parent_missing", response.parsed_body["code"]

      patch "/api/v1/lessons/#{@lesson.id}/editor",
        params: {
          editor: {
            base_updated_at: @lesson.reload.updated_at.iso8601(6),
            video: { id: @video_block.id, s3_video_key: foreign_key, s3_video_content_type: "video/mp4", s3_video_size: 1024 }
          }
        },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", response.parsed_body["code"]

      put "/api/v1/lessons/#{@lesson.id}/block_editor",
        params: {
          lesson: {
            base_updated_at: @lesson.reload.updated_at.iso8601(6),
            title: @lesson.title,
            blocks: [
              { id: @exercise_block.id, block_type: "exercise", title: @exercise_block.title, body: @exercise_block.body },
              { id: @checkpoint_block.id, block_type: "checkpoint", title: @checkpoint_block.title },
              { id: @video_block.id, block_type: "video", title: @video_block.title, s3_video_key: foreign_key, s3_video_content_type: "video/mp4", s3_video_size: 1024 }
            ]
          }
        },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", response.parsed_body["code"]

      # Flag-off behavior remains identical: streaming and attaching managed keys still work
      ENV["ACTIVE_SCHOOL_SLUGS"] = ""
      get "/api/v1/content_blocks/#{@video_block.id}/video_stream", headers: auth(@student, "csg")
      assert_response :ok
      assert_includes response.parsed_body["stream_url"], @video_block.s3_video_key
      post "/api/v1/lessons/#{@lesson.id}/content_blocks",
        params: { block_type: "video", title: "Flag Off Video", position: 7, s3_video_key: foreign_key, s3_video_content_type: "video/mp4", s3_video_size: 1024 },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :created
      ContentBlock.find(response.parsed_body.dig("content_block", "id")).destroy!
      ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    end

    # Video progress: same-school student succeeds, foreign block returns 404, staff gets 403
    patch "/api/v1/content_blocks/#{@video_block.id}/video_progress",
      params: { last_position_seconds: 30, total_watched_seconds: 30, duration_seconds: 120 },
      headers: auth(@student, "csg"), as: :json
    assert_response :ok
    assert_equal 120, @video_block.reload.s3_video_duration_seconds

    patch "/api/v1/content_blocks/#{@foreign_block.id}/video_progress",
      params: { last_position_seconds: 10, total_watched_seconds: 10, duration_seconds: 100 },
      headers: auth(@student, "csg"), as: :json
    assert_response :not_found

    patch "/api/v1/content_blocks/#{@video_block.id}/video_progress",
      params: { last_position_seconds: 10, total_watched_seconds: 10, duration_seconds: 100 },
      headers: auth(@admin, "csg"), as: :json
    assert_response :forbidden
  end

  test "exercise check policies, learning objectives, objective alignments, and rubrics enforce school boundaries" do
    # Exercise check policies
    get "/api/v1/content_blocks/#{@exercise_block.id}/check_policy", headers: auth(@instructor, "csg")
    assert_response :ok
    put "/api/v1/content_blocks/#{@exercise_block.id}/check_policy",
      params: { check_policy: { required_checks: [ "rspec" ] } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    policy = @exercise_block.exercise_check_policies.sole
    assert_equal [ @csg.id, @curriculum.id ], [ policy.school_id, policy.curriculum_id ]

    delete "/api/v1/content_blocks/#{@exercise_block.id}/check_policy", headers: auth(@instructor, "csg")
    assert_response :ok
    assert_nil response.parsed_body["active_policy"]

    get "/api/v1/content_blocks/#{@foreign_block.id}/check_policy", headers: auth(@admin, "csg")
    assert_response :not_found
    put "/api/v1/content_blocks/#{@foreign_block.id}/check_policy",
      params: { check_policy: { required_checks: [ "rspec" ] } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    delete "/api/v1/content_blocks/#{@foreign_block.id}/check_policy", headers: auth(@admin, "csg")
    assert_response :not_found

    # Learning objectives
    get "/api/v1/learning_objectives", params: { curriculum_id: @curriculum.id }, headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/learning_objectives", params: { curriculum_id: @foreign_curriculum.id }, headers: auth(@admin, "csg")
    assert_response :not_found

    post "/api/v1/learning_objectives",
      params: { learning_objective: { curriculum_id: @curriculum.id, code: "CSG.2", title: "Hashes", success_criteria: "Use hashes" }, lesson_id: @lesson.id },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    lo2 = LearningObjective.find(response.parsed_body.dig("learning_objective", "id"))
    assert_equal @csg.id, lo2.school_id

    post "/api/v1/learning_objectives",
      params: { learning_objective: { curriculum_id: @foreign_curriculum.id, code: "BAD.1", title: "Bad", success_criteria: "No" } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    post "/api/v1/learning_objectives",
      params: { learning_objective: { curriculum_id: @curriculum.id, code: "CSG.3", title: "Cross", success_criteria: "No" }, lesson_id: @foreign_lesson.id },
      headers: auth(@admin, "csg"), as: :json
    assert_response :unprocessable_entity

    patch "/api/v1/learning_objectives/#{lo2.id}",
      params: { learning_objective: { title: "Hashes Edited" } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    patch "/api/v1/learning_objectives/#{@foreign_objective.id}",
      params: { learning_objective: { title: "Hijack" } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Standalone alignments give the same miss for an absent, foreign-school,
    # or different-curriculum objective.
    other_course = Curriculum.create!(name: "Other CSG course", school_id: @csg.id)
    other_objective = other_course.learning_objectives.create!(code: "OTHER", title: "Other", success_criteria: "Pass")
    [ @foreign_objective.id, other_objective.id, 999_999_999 ].each do |id|
      put "/api/v1/lessons/#{@lesson.id}/objective_alignments",
        params: { alignments: [ { learning_objective_id: id } ] },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :not_found
      assert_equal({ "status" => 404, "error" => "Not Found" }, response.parsed_body.slice("status", "error"))
    end

    put "/api/v1/lessons/#{@lesson.id}/objective_alignments",
      params: { alignments: [ { learning_objective_id: @objective.id, content_block_id: @exercise_block.id } ] },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :ok
    assert_equal [ @csg.id, @curriculum.id ], [ @lesson.objective_alignments.sole.school_id, @lesson.objective_alignments.sole.curriculum_id ]

    put "/api/v1/lessons/#{@foreign_lesson.id}/objective_alignments",
      params: { alignments: [] },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Now lo2 is unaligned and can be destroyed
    delete "/api/v1/learning_objectives/#{lo2.id}", headers: auth(@admin, "csg")
    assert_response :no_content
    delete "/api/v1/learning_objectives/#{@foreign_objective.id}", headers: auth(@admin, "csg")
    assert_response :not_found

    # Rubrics
    get "/api/v1/rubrics", params: { curriculum_id: @curriculum.id }, headers: auth(@instructor, "csg")
    assert_response :ok
    get "/api/v1/rubrics", params: { curriculum_id: @foreign_curriculum.id }, headers: auth(@admin, "csg")
    assert_response :not_found

    post "/api/v1/rubrics",
      params: { rubric: { curriculum_id: @curriculum.id, title: "Bad Rubric", criteria: [ { title: "C1", description: "D1", learning_objective_id: @foreign_objective.id } ] } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    post "/api/v1/rubrics",
      params: { rubric: { curriculum_id: @curriculum.id, title: "Rubric Two", criteria: [ { title: "C1", description: "D1", learning_objective_id: @objective.id } ] } },
      headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    r2 = Rubric.find(response.parsed_body.dig("rubric", "id"))
    assert_equal @csg.id, r2.school_id
    assert_equal [ @csg.id, @curriculum.id ], [ r2.rubric_criteria.sole.school_id, r2.rubric_criteria.sole.curriculum_id ]

    post "/api/v1/rubrics",
      params: { rubric: { curriculum_id: @foreign_curriculum.id, title: "Hijack", criteria: [ { title: "C1", description: "D1" } ] } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    patch "/api/v1/rubrics/#{r2.id}",
      params: { rubric: { title: "Rubric Two Edited", criteria: [ { id: r2.rubric_criteria.sole.id, title: "C1 Edited", description: "D1" } ] } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    patch "/api/v1/rubrics/#{@foreign_rubric.id}",
      params: { rubric: { title: "Hijack" } },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    delete "/api/v1/rubrics/#{r2.id}", headers: auth(@admin, "csg")
    assert_response :no_content
    delete "/api/v1/rubrics/#{@foreign_rubric.id}", headers: auth(@admin, "csg")
    assert_response :not_found
  end

  test "block editor returns the same 404 for missing and unowned references, and changes no rows" do
    unowned = @lesson.content_blocks.create!(block_type: :text, title: "Legacy block", position: 6)
    ContentBlock.where(id: unowned.id).update_all(school_id: nil, curriculum_id: nil)
    original = @lesson.reload.attributes
    original_alignments = @lesson.objective_alignments.order(:id).pluck(:id)
    blocks = @lesson.content_blocks.where.not(id: unowned.id).order(:position).map do |block|
      { id: block.id, block_type: block.block_type, title: block.title }
    end
    [ unowned.id, @foreign_block.id, 999_999_999 ].each do |id|
      put "/api/v1/lessons/#{@lesson.id}/block_editor", params: {
        lesson: { base_updated_at: @lesson.updated_at.iso8601(6), title: "Changed", blocks: blocks, removed_block_ids: [ id ] }
      }, headers: auth(@instructor, "csg"), as: :json
      assert_response :not_found
      assert_equal({ "status" => 404, "error" => "Not Found" }, response.parsed_body.slice("status", "error"))

      put "/api/v1/lessons/#{@lesson.id}/block_editor", params: {
        lesson: {
          base_updated_at: @lesson.updated_at.iso8601(6), title: "Changed", blocks: blocks,
          alignments: [ { learning_objective_id: @objective.id, content_block_id: id } ]
        }
      }, headers: auth(@instructor, "csg"), as: :json
      assert_response :not_found
      assert_equal({ "status" => 404, "error" => "Not Found" }, response.parsed_body.slice("status", "error"))
    end
    assert_equal original, @lesson.reload.attributes
    assert_equal original_alignments, @lesson.objective_alignments.order(:id).pluck(:id)
    assert unowned.reload.persisted?
  end

  test "school-bound video uploads finalize and stream while the other school is denied" do
    with_stubbed_s3 do
      post "/api/v1/video_presign", params: { lesson_id: @lesson.id, filename: "intro.mp4" },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :ok
      key = response.parsed_body.fetch("s3_key")

      post "/api/v1/lessons/#{@lesson.id}/content_blocks",
        params: { block_type: "video", title: "New intro", position: 30, s3_video_key: key,
                  s3_video_content_type: "video/mp4", s3_video_size: 1024 },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :created
      block_id = response.parsed_body.dig("content_block", "id")
      grant = S3ObjectGrant.find_by!(s3_key: key)
      assert_equal "completed", grant.state
      assert_equal block_id, grant.parent_id

      get "/api/v1/content_blocks/#{block_id}/video_stream", headers: auth(@student, "csg")
      assert_response :ok
      assert_equal "https://s3.example.test/#{key}", response.parsed_body["stream_url"]

      post "/api/v1/content_blocks/#{block_id}/video_presign", params: { filename: "alternate.mp4" },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :ok
      alternate = response.parsed_body.fetch("s3_key")
      put "/api/v1/lessons/#{@lesson.id}/block_editor",
        params: { lesson: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6), title: @lesson.title,
          blocks: @lesson.content_blocks.order(:position).map do |block|
            row = { id: block.id, block_type: block.block_type }
            if block.id == block_id
              row[:metadata] = { video_versions_duration_seconds: 300, video_versions: [
                { id: "original", label: "Original", s3_video_key: key },
                { id: "alternate", label: "Alternate", s3_video_key: alternate }
              ] }
            end
            row
          end
        } }, headers: auth(@instructor, "csg"), as: :json
      assert_response :ok
      assert_equal "completed", S3ObjectGrant.find_by!(s3_key: alternate).state
      get "/api/v1/content_blocks/#{block_id}/video_stream", params: { version_id: "alternate" }, headers: auth(@student, "csg")
      assert_response :ok
      assert_equal "https://s3.example.test/#{alternate}", response.parsed_body["stream_url"]

      post "/api/v1/content_blocks/#{@foreign_block.id}/video_presign", params: { filename: "actualize.mp4" },
        headers: auth(@foreign_admin, @other.slug), as: :json
      assert_response :ok
      foreign_key = response.parsed_body.fetch("s3_key")
      patch "/api/v1/content_blocks/#{block_id}",
        params: { s3_video_key: foreign_key, s3_video_content_type: "video/mp4", s3_video_size: 1024 },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", response.parsed_body["code"]

      get "/api/v1/content_blocks/#{block_id}/video_stream", headers: auth(@foreign_admin, @other.slug)
      assert_response :not_found
      patch "/api/v1/content_blocks/#{@foreign_block.id}",
        params: { s3_video_key: key, s3_video_content_type: "video/mp4", s3_video_size: 1024 },
        headers: auth(@foreign_admin, @other.slug), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_not_found", response.parsed_body["code"]
    end
  end

  test "content block update checks for a new managed reference against the locked block" do
    key = attach_legacy_video
    path = "/api/v1/content_blocks/#{@video_block.id}"
    patch path, params: { s3_video_key: key, title: "Retitled" }, headers: auth(@admin, "csg"), as: :json
    assert_response :ok

    block_id = @video_block.id
    original_lock = Lesson.instance_method(:with_authoring_lock)
    Lesson.define_method(:with_authoring_lock) do |**options, &action|
      original_lock.bind_call(self, **options) do
        # Simulate a replacement committing after the request's initial lookup.
        ContentBlock.where(id: block_id).update_all(s3_video_key: nil)
        action.call
      end
    end
    patch path, params: { s3_video_key: key, title: "Must not save" }, headers: auth(@admin, "csg"), as: :json
    assert_response :forbidden
    assert_equal "storage_grant_not_found", response.parsed_body["code"]
    assert_equal "Retitled", @video_block.reload.title
  ensure
    Lesson.define_method(:with_authoring_lock, original_lock) if original_lock
  end

  test "school-scoped copies share hosted video keys only inside the authorized school" do
    key = attach_legacy_video
    alternate = "content_videos/#{SecureRandom.uuid}/alternate.mp4"
    @video_block.update!(metadata: { video_versions: [
      { id: "alternate", label: "Alternate", s3_video_key: alternate }
    ], video_versions_duration_seconds: 300 })
    Cohort.create!(name: "Shares the course", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    requests = [
      [ "/api/v1/lessons/#{@lesson.id}/duplicate", {} ],
      [ "/api/v1/curricula/#{@curriculum.id}/clone", { name: "Hosted", client_request_id: "hosted-clone" } ],
      [ "/api/v1/modules/#{@module.id}/clone", { name: "Hosted", curriculum_id: @curriculum.id, position: 0, client_request_id: "hosted-module" } ],
      [ "/api/v1/cohorts/#{@cohort.id}/curriculum_copy", { source_curriculum_id: @curriculum.id } ]
    ]
    with_stubbed_s3 do
      requests.zip([ 1, 2, 2, 4 ]).each do |(path, params), copies|
        assert_difference -> { ContentBlock.where(school_id: @csg.id, s3_video_key: key).count }, copies do
          post path, params: params, headers: auth(@admin, "csg"), as: :json
          assert_response :created, "#{path}: #{response.body}"
        end
      end
      ContentBlock.where(s3_video_key: key).each { |block| assert_includes block.video_version_keys, alternate }

      assert_no_difference [ "Curriculum.count", "Lesson.count", "ContentBlock.count", "CurriculumCopy.count", "AuthoringClone.count" ] do
        requests.zip(%w[duplicate_unavailable clone_unavailable clone_unavailable curriculum_copy_unavailable]).each do |(path, params), code|
          post path, params: params, headers: auth(@foreign_admin, "actualize"), as: :json
          assert_response :not_found
          assert_equal code, response.parsed_body.fetch("code")
        end
        post "/api/v1/modules/#{@module.id}/clone",
          params: { name: "Foreign destination", curriculum_id: @foreign_curriculum.id, position: 0, client_request_id: "cross-school-clone" },
          headers: auth(@admin, "csg"), as: :json
        assert_response :not_found
      end
    end
  end

  test "copy for cohort explains when it uses a different source curriculum" do
    other_source = Curriculum.create!(name: "Different curriculum", school_id: @csg.id)
    get "/api/v1/cohorts/#{@cohort.id}/curriculum_copy",
      params: { source_curriculum_id: other_source.id }, headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal "cohort_source_mismatch", response.parsed_body.dig("curriculum_copy_preview", "blockers", 0, "code")

    with_stubbed_s3 do
      assert_no_difference "CurriculumCopy.count" do
        post "/api/v1/cohorts/#{@cohort.id}/curriculum_copy",
          params: { source_curriculum_id: other_source.id }, headers: auth(@admin, "csg"), as: :json
        assert_response :conflict
        assert_equal "cohort_source_mismatch", response.parsed_body.fetch("code")
        assert_match(/reload this cohort and copy its current curriculum/i, response.parsed_body.fetch("error"))
      end
    end
  end

  test "Actualize staff can duplicate a completed hosted upload without another grant" do
    headers = auth(@foreign_admin, "actualize")
    with_stubbed_s3 do
      post "/api/v1/video_presign", params: { lesson_id: @foreign_lesson.id, filename: "actualize.mp4" }, headers: headers, as: :json
      assert_response :ok
      key = response.parsed_body.fetch("s3_key")
      post "/api/v1/video_upload_complete", params: { s3_key: key }, headers: headers, as: :json
      assert_response :no_content

      post "/api/v1/lessons/#{@foreign_lesson.id}/content_blocks", headers: headers, as: :json,
        params: { block_type: "video", title: "Actualize video", position: 1, s3_video_key: key,
                  s3_video_content_type: "video/mp4", s3_video_size: 1024 }
      assert_response :created
      grant = S3ObjectGrant.find_by!(s3_key: key)
      original_block_id = response.parsed_body.dig("content_block", "id")
      assert_equal original_block_id, grant.parent_id

      assert_no_difference "S3ObjectGrant.count" do
        post "/api/v1/lessons/#{@foreign_lesson.id}/duplicate", headers: headers, as: :json
        assert_response :created
      end

      copy = ContentBlock.find_by!(lesson_id: response.parsed_body.dig("lesson", "id"), s3_video_key: key)
      assert_equal @other.id, copy.school_id
      assert_equal original_block_id, grant.reload.parent_id
      get "/api/v1/content_blocks/#{copy.id}/video_stream", headers: headers
      assert_response :ok
      assert_equal "https://s3.example.test/#{key}", response.parsed_body.fetch("stream_url")
    end
  end

  test "copy rejects a hosted video whose key belongs to another school with an actionable error" do
    key = "content_videos/block_#{@foreign_block.id}/20261201120000_foreign.mp4"
    @video_block.update_column(:s3_video_key, key)
    with_stubbed_s3 do
      assert_no_difference "Lesson.count" do
        post "/api/v1/lessons/#{@lesson.id}/duplicate", headers: auth(@admin, "csg"), as: :json
        assert_response :forbidden
        assert_equal "video_copy_unavailable", response.parsed_body["code"]
        assert_match(/hosted video.*replace/i, response.parsed_body.fetch("error"))
      end
    end
  end

  test "single-part editor completion preserves the grant beyond the upload policy and rejects misuse" do
    with_stubbed_s3 do
      post "/api/v1/video_presign", params: { lesson_id: @lesson.id, filename: "editor.mp4" },
        headers: auth(@instructor, "csg"), as: :json
      assert_response :ok
      key = response.parsed_body.fetch("s3_key")
      assert response.parsed_body.fetch("complete_upload")
      grant = S3ObjectGrant.find_by!(s3_key: key)
      path = "/api/v1/video_upload_complete"

      post path, params: { s3_key: key }, headers: auth(@admin, "csg"), as: :json
      assert_response :forbidden
      assert_equal "storage_grant_wrong_actor", response.parsed_body["code"]

      travel_to(grant.expires_at + 1.second) do
        post path, params: { s3_key: key }, headers: auth(@instructor, "csg"), as: :json
        assert_response :forbidden
        assert_equal "storage_grant_expired", response.parsed_body["code"]
      end

      post path, params: { s3_key: key }, headers: auth(@instructor, "csg"), as: :json
      assert_response :no_content
      deadline = grant.reload.attach_until
      travel_to(grant.expires_at + 1.second) do
        post path, params: { s3_key: key }, headers: auth(@instructor, "csg"), as: :json
        assert_response :no_content
        assert_equal deadline, grant.reload.attach_until

        params = { block_type: "video", title: "Editor video", position: 30, s3_video_key: key,
          s3_video_content_type: "video/mp4", s3_video_size: 1024 }
        2.times do |attempt|
          post "/api/v1/lessons/#{@lesson.id}/content_blocks", params: params, headers: auth(@instructor, "csg"), as: :json
          assert_response(attempt.zero? ? :created : :forbidden)
        end
        assert_equal 1, ContentBlock.where(s3_video_key: key).count
        post path, params: { s3_key: key }, headers: auth(@instructor, "csg"), as: :json
        assert_response :forbidden
        assert_equal "storage_grant_stale", response.parsed_body["code"]
      end
    end
  end

  test "curriculum copy repoints tagged cohort, enrollments, schedules, windows, and redirects atomically" do
    second_cohort = Cohort.create!(name: "CSG Cohort 2", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current - 2, status: :active)
    recording = @cohort.recordings.create!(title: "Course recording", source_kind: "youtube", source_url: "https://www.youtube.com/watch?v=course")
    recording_link = recording.lesson_recordings.create!(lesson: @lesson)
    template = @curriculum.curriculum_files.create!(kind: "link", title: "Template", external_url: "https://example.com/template", ready: true)
    imported = @cohort.cohort_files.create!(kind: "link", title: "Imported", external_url: template.external_url, ready: true, source_curriculum_file: template)
    ordinary = @cohort.cohort_files.create!(kind: "link", title: "Ordinary", external_url: "https://example.com/ordinary", ready: true)
    @cohort.cohort_module_schedules.create!(curriculum_module: @module, start_date: Date.current.beginning_of_week(:monday))
    @cohort.cohort_module_submission_windows.create!(
      curriculum_module: @module, week_number: 1,
      submissions_close_at: 3.days.from_now, created_by: @admin, updated_by: @admin
    )
    @enrollment.lesson_assignments.create!(lesson: @lesson, unlocked: true)
    Progress.create!(user: @student, enrollment: @enrollment, content_block: @video_block, status: :completed, video_total_watched: 60)
    Submission.create!(user: @student, enrollment: @enrollment, content_block: @exercise_block, text: "puts 'fizz'")
    KnowledgeCheckAttempt.create!(user: @student, enrollment: @enrollment, knowledge_check: @check, selected_option: 0, correct: true)
    ExerciseCheckPolicy.create_version!(content_block: @exercise_block, required_checks: [ "rspec" ], created_by: @admin)

    # Foreign cohort & foreign source denied (404)
    get "/api/v1/cohorts/#{@foreign_cohort.id}/curriculum_copy", params: { source_curriculum_id: @foreign_curriculum.id }, headers: auth(@admin, "csg")
    assert_response :not_found
    get "/api/v1/cohorts/#{@cohort.id}/curriculum_copy", params: { source_curriculum_id: @foreign_curriculum.id }, headers: auth(@admin, "csg")
    assert_response :not_found
    post "/api/v1/cohorts/#{@cohort.id}/curriculum_copy", params: { source_curriculum_id: @foreign_curriculum.id }, headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Preview & create same-school copy
    get "/api/v1/cohorts/#{@cohort.id}/curriculum_copy", params: { source_curriculum_id: @curriculum.id }, headers: auth(@instructor, "csg")
    assert_response :ok
    assert_equal true, response.parsed_body.dig("curriculum_copy_preview", "can_copy")

    post "/api/v1/cohorts/#{@cohort.id}/curriculum_copy", params: { source_curriculum_id: @curriculum.id }, headers: auth(@instructor, "csg"), as: :json
    assert_response :created
    refute_includes response.body, "SECRET_STAFF_SOLUTION_CSG"
    refute_includes response.body, "SECRET_EXPLANATION_CSG"

    copy_curriculum_id = response.parsed_body.dig("curriculum_copy", "copy_curriculum", "id")
    copy_curriculum = Curriculum.find(copy_curriculum_id)
    assert_equal @csg.id, copy_curriculum.school_id
    assert_equal copy_curriculum_id, @cohort.reload.curriculum_id
    assert_equal copy_curriculum_id, @enrollment.reload.curriculum_id
    assert_equal copy_curriculum_id, @cohort.cohort_module_schedules.sole.curriculum_id
    assert_equal copy_curriculum_id, @cohort.cohort_module_submission_windows.sole.curriculum_id
    assert_equal copy_curriculum_id, @enrollment.module_assignments.sole.curriculum_id
    assert_equal copy_curriculum_id, @enrollment.lesson_assignments.sole.curriculum_id

    # Copied rows all stamped with school_id and new curriculum_id
    copied_lesson = Lesson.where(curriculum_id: copy_curriculum_id).sole
    assert_equal @csg.id, copied_lesson.school_id
    assert_equal [ copy_curriculum_id, copied_lesson.id ], [ recording_link.reload.curriculum_id, recording_link.lesson_id ]
    assert_equal copy_curriculum_id, imported.reload.curriculum_id
    assert_equal copy_curriculum_id, imported.source_curriculum_file.curriculum_id
    assert_nil ordinary.reload.curriculum_id
    copied_check = KnowledgeCheck.where(curriculum_id: copy_curriculum_id).sole
    assert_equal @csg.id, copied_check.school_id
    copied_policy = ExerciseCheckPolicy.where(curriculum_id: copy_curriculum_id).sole
    assert_equal @csg.id, copied_policy.school_id

    # CurriculumCopy and typed ContentRedirects stamped
    copy_record = CurriculumCopy.find_by!(copy_curriculum_id: copy_curriculum_id)
    assert_equal @csg.id, copy_record.school_id
    lesson_redirect = copy_record.content_redirects.find_by!(record_type: "Lesson", old_id: @lesson.id)
    assert_equal [ @csg.id, copy_curriculum_id, copied_lesson.id ], [ lesson_redirect.school_id, lesson_redirect.destination_curriculum_id, lesson_redirect.new_lesson_id ]

    # Old lesson ID redirects learner to copied lesson without leaking solutions
    get "/api/v1/lessons/#{@lesson.id}", headers: auth(@student, "csg")
    assert_response :ok
    assert_equal copied_lesson.id, response.parsed_body.dig("lesson", "id")
    assert_equal @lesson.id, response.parsed_body.dig("lesson", "moved_from", "lesson_id")
    refute_includes response.body, "SECRET_STAFF_SOLUTION_CSG"

    # Second cohort stays untouched on original curriculum
    assert_equal @curriculum.id, second_cohort.reload.curriculum_id
  end

  test "authoring clones scope sources/targets, never copy learner data/grants/purchases/bindings, and handle same-key replay" do
    @cohort.cohort_module_schedules.create!(curriculum_module: @module, start_date: Date.current.beginning_of_week(:monday))
    @cohort.cohort_module_submission_windows.create!(
      curriculum_module: @module, week_number: 1,
      submissions_close_at: 3.days.from_now, created_by: @admin, updated_by: @admin
    )
    @cohort.update!(support_instructor: @instructor)
    CoursePurchase.create!(
      user: @student, cohort: @cohort, stripe_price_id: "price_123",
      price_cents: 1000, status: "paid", access_months: 6, support_weeks: 4
    )
    install = GithubAppInstallation.create!(
      cohort: @cohort, app_id: 1, installation_id: 4242, account_id: 100,
      account_login: "csg", account_type: "Organization", repository_selection: "selected",
      connected_at: Time.current, checked_at: Time.current
    )
    @enrollment.github_repository_bindings.create!(
      github_app_installation: install, curriculum_module: @module,
      full_name: "student/repo", repository_id: 9001, github_username: "student"
    )

    # Foreign source denied (404)
    post "/api/v1/curricula/#{@foreign_curriculum.id}/clone",
      params: { name: "Foreign Copy", client_request_id: "foreign-src-0001" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    post "/api/v1/modules/#{@foreign_module.id}/clone",
      params: { name: "Foreign Mod", curriculum_id: @curriculum.id, position: 0, client_request_id: "foreign-mod-0001" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    post "/api/v1/cohorts/#{@foreign_cohort.id}/clone",
      params: { name: "Foreign Coh", start_date: (Date.current + 30).iso8601, clone_curriculum: false, client_request_id: "foreign-coh-0001" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Foreign destination curriculum denied (404)
    post "/api/v1/modules/#{@module.id}/clone",
      params: { name: "Cross Target", curriculum_id: @foreign_curriculum.id, position: 0, client_request_id: "cross-dest-0001" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found

    # Non-admin / dual-role student denied (403)
    post "/api/v1/curricula/#{@curriculum.id}/clone",
      params: { name: "Blocked", client_request_id: "dual-blocked-001" },
      headers: auth(@dual_role, "csg"), as: :json
    assert_response :forbidden

    # 1. Curriculum clone + replay after lost response + conflicting payload + replay after deletion
    post "/api/v1/curricula/#{@curriculum.id}/clone",
      params: { name: "Cloned Draft", client_request_id: "replay-key-0001" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    cloned_id = response.parsed_body.dig("clone", "id")
    refute_includes response.body, "SECRET_STAFF_SOLUTION_CSG"
    cloned = Curriculum.find(cloned_id)
    assert_equal @csg.id, cloned.school_id
    assert_equal @csg.id, AuthoringClone.find_by!(client_request_id: "replay-key-0001").school_id
    assert_equal [ @csg.id, cloned.id ], [ Lesson.where(curriculum_id: cloned.id).sole.school_id, Lesson.where(curriculum_id: cloned.id).sole.curriculum_id ]
    assert_equal [ @csg.id, cloned.id ], [ KnowledgeCheck.where(curriculum_id: cloned.id).sole.school_id, KnowledgeCheck.where(curriculum_id: cloned.id).sole.curriculum_id ]

    # Same-key replay (lost response): 200 replayed: true, no second copy
    assert_no_difference "Curriculum.count" do
      post "/api/v1/curricula/#{@curriculum.id}/clone",
        params: { name: "Cloned Draft", client_request_id: "replay-key-0001" },
        headers: auth(@admin, "csg"), as: :json
      assert_response :ok
      assert_equal true, response.parsed_body["replayed"]
      assert_equal cloned_id, response.parsed_body.dig("clone", "id")
    end

    # Same-key with conflicting payload: 409 conflict, no second copy
    assert_no_difference "Curriculum.count" do
      post "/api/v1/curricula/#{@curriculum.id}/clone",
        params: { name: "Different Name", client_request_id: "replay-key-0001" },
        headers: auth(@admin, "csg"), as: :json
      assert_response :conflict
    end

    # Same-key replay after deletion: 404, no second copy!
    cloned.destroy!
    assert_no_difference "Curriculum.count" do
      post "/api/v1/curricula/#{@curriculum.id}/clone",
        params: { name: "Cloned Draft", client_request_id: "replay-key-0001" },
        headers: auth(@admin, "csg"), as: :json
      assert_response :not_found
    end

    # 2. Cohort clone with cloned curriculum stamps all keys and copies NO learner work, grants, purchases, or bindings
    post "/api/v1/cohorts/#{@cohort.id}/clone",
      params: { name: "CSG Cohort Next", start_date: (Date.current + 30).iso8601, clone_curriculum: true, client_request_id: "cohort-clone-001" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    cloned_cohort = Cohort.find(response.parsed_body.dig("clone", "id"))
    assert_equal @csg.id, cloned_cohort.school_id
    assert_equal @csg.id, cloned_cohort.curriculum.school_id
    assert_empty cloned_cohort.enrollments
    assert_empty cloned_cohort.course_purchases
    assert_empty cloned_cohort.github_app_installations
    assert_equal false, cloned_cohort.public_checkout_enabled
    # Support instructor kept without lesson editing grant!
    assignment = cloned_cohort.cohort_instructor_assignments.sole
    assert_equal @instructor.id, assignment.user_id
    assert_equal false, assignment.can_edit_lessons
    assert_equal @csg.id, assignment.school_id
    # Schedules & submission windows stamped with school_id and new curriculum_id
    cloned_cohort.cohort_module_schedules.each do |sched|
      assert_equal [ @csg.id, cloned_cohort.curriculum_id ], [ sched.school_id, sched.curriculum_id ]
    end
    cloned_cohort.cohort_module_submission_windows.each do |win|
      assert_equal [ @csg.id, cloned_cohort.curriculum_id ], [ win.school_id, win.curriculum_id ]
    end
  end

  test "course packages import scopes by school and CLI import/repair require explicit school context" do
    package = {
      "schema_version" => 1,
      "key" => "csg-pkg-sample",
      "revision" => "1.0.0",
      "title" => "Imported CSG Course",
      "total_weeks" => 2,
      "modules" => [
        {
          "key" => "mod-1",
          "title" => "Module 1",
          "total_days" => 5,
          "schedule_days" => "weekdays",
          "lessons" => [
            {
              "key" => "les-1",
              "title" => "Lesson 1",
              "lesson_type" => "exercise",
              "release_day" => 0,
              "required" => true,
              "blocks" => [
                {
                  "key" => "blk-1",
                  "block_type" => "exercise",
                  "title" => "Task",
                  "body" => "Solve it",
                  "solution" => "Hidden solution",
                  "submission_type" => "text_submission",
                  "rubric" => {
                    "title" => "Pkg Rubric",
                    "criteria" => [ { "title" => "Correct", "description" => "Works" } ]
                  }
                }
              ]
            }
          ]
        }
      ]
    }

    post "/api/v1/course_packages/preview", params: { package: package }, headers: auth(@dual_role, "csg"), as: :json
    assert_response :forbidden

    post "/api/v1/course_packages/preview", params: { package: package }, headers: auth(@admin, "csg"), as: :json
    assert_response :ok
    assert_nil response.parsed_body.dig("preview", "existing_curriculum_id")

    post "/api/v1/course_packages", params: { package: package }, headers: auth(@admin, "csg"), as: :json
    assert_response :created
    imported = Curriculum.find(response.parsed_body.dig("import", "curriculum_id"))
    assert_equal @csg.id, imported.school_id
    assert_equal @csg.id, imported.modules.sole.school_id
    assert_equal [ @csg.id, imported.id ], [ imported.modules.sole.all_lessons.sole.school_id, imported.modules.sole.all_lessons.sole.curriculum_id ]
    assert_equal [ @csg.id, imported.id ], [ imported.rubrics.sole.rubric_criteria.sole.school_id, imported.rubrics.sole.rubric_criteria.sole.curriculum_id ]

    # Foreign school preview does NOT see CSG's imported curriculum!
    post "/api/v1/course_packages/preview", params: { package: package }, headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :ok
    assert_nil response.parsed_body.dig("preview", "existing_curriculum_id")

    # Foreign school CAN import the exact same package key under its own school_id
    post "/api/v1/course_packages", params: { package: package }, headers: auth(@foreign_admin, "actualize"), as: :json
    assert_response :created
    foreign_imported = Curriculum.find(response.parsed_body.dig("import", "curriculum_id"))
    assert_equal @other.id, foreign_imported.school_id
    refute_equal imported.id, foreign_imported.id

    # CLI / service import without school context under activation raises InvalidPackage
    assert_raises(CoursePackageImporter::InvalidPackage) do
      CoursePackageImporter.new(package).preview
    end
    assert_raises(CoursePackageImporter::InvalidPackage) do
      CoursePackageImporter.new(package).call
    end
    # Explicit school succeeds
    assert_equal imported.id, CoursePackageImporter.new(package, school: @csg).preview[:existing_curriculum_id]

    # Dated CSG repair tool refuses non-CSG or missing school slug under activation
    assert_raises(ArgumentError) { CurriculumRepair20261119.new.run }
    assert_raises(ArgumentError) { CurriculumRepair20261119.new(school_slug: "actualize").run }
  end

  test "copy rejects a partially tagged cohort with 422 and leaves learner work intact" do
    Cohort.create!(name: "CSG Cohort 2", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current - 2, status: :active)
    untagged_learner = User.create!(email: "untagged@example.test", clerk_id: "w2p3-untagged", role: :student, first_name: "Untagged")
    @csg.school_memberships.create!(user: untagged_learner, role: :student, state: :active)
    untagged_enrollment = @cohort.enrollments.create!(user: untagged_learner, status: :active)
    untagged_assignment = untagged_enrollment.module_assignments.create!(curriculum_module: @module, unlocked: true)
    untagged_progress = Progress.create!(user: untagged_learner, enrollment: untagged_enrollment, content_block: @video_block, status: :completed, video_total_watched: 45)

    # Simulate a legacy untagged enrollment inside an otherwise tagged cohort
    Progress.where(id: untagged_progress.id).update_all(school_id: nil, curriculum_id: nil)
    ModuleAssignment.where(id: untagged_assignment.id).update_all(school_id: nil, curriculum_id: nil)
    Enrollment.where(id: untagged_enrollment.id).update_all(school_id: nil, curriculum_id: nil)

    assert_no_difference [ "Curriculum.count", "CurriculumCopy.count" ] do
      post "/api/v1/cohorts/#{@cohort.id}/curriculum_copy",
        params: { source_curriculum_id: @curriculum.id },
        headers: auth(@admin, "csg"), as: :json
    end
    assert_response :unprocessable_entity
    assert_equal "ownership_incomplete", response.parsed_body["code"]
    assert_equal @curriculum.id, @cohort.reload.curriculum_id
    assert_equal @module.id, untagged_assignment.reload.module_id
    assert_equal @video_block.id, untagged_progress.reload.content_block_id
  end

  test "staff authoring responses send Cache-Control no-store and view=student omits solutions and keys" do
    # Staff authoring responses under activation send Cache-Control: no-store
    ExerciseCheckPolicy.create_version!(content_block: @exercise_block, required_checks: [ "rspec" ], created_by: @admin)
    [
      "/api/v1/lessons/#{@lesson.id}",
      "/api/v1/modules/#{@module.id}",
      "/api/v1/lessons/#{@lesson.id}/block_editor",
      "/api/v1/content_blocks/#{@exercise_block.id}",
      "/api/v1/curricula/#{@curriculum.id}",
      "/api/v1/rubrics?curriculum_id=#{@curriculum.id}",
      "/api/v1/learning_objectives?curriculum_id=#{@curriculum.id}",
      "/api/v1/content_blocks/#{@exercise_block.id}/check_policy"
    ].each do |path|
      get path, headers: auth(@admin, "csg")
      assert_response :ok, "expected 200 for #{path}"
      assert_equal "no-store", response.headers["Cache-Control"], "expected no-store for #{path}"
    end

    # Denied staff routes never set Cache-Control: no-store
    get "/api/v1/curricula", headers: auth(@student, "csg")
    assert_response :forbidden
    refute_includes response.headers["Cache-Control"].to_s, "no-store"

    # Learner lesson response never sets Cache-Control: no-store
    get "/api/v1/lessons/#{@lesson.id}", headers: auth(@student, "csg")
    assert_response :ok
    refute_includes response.headers["Cache-Control"].to_s, "no-store"

    # View-as-student requests learner-shaped payload with preview cohort settings:
    # no solution, answer key, inactive rubric/objective, and no no-store header.
    @cohort.update!(
      settings: {
        "features" => { "knowledge_checks" => true },
        "module_github_config" => { @module.id.to_s => { "requires_github" => true, "repository_name" => "preview-cohort-repo" } }
      }
    )
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id, view: "student" }, headers: auth(@admin, "csg")
    assert_response :ok
    refute_includes response.headers["Cache-Control"].to_s, "no-store"
    refute_includes response.body, "SECRET_STAFF_SOLUTION_CSG"
    refute_includes response.body, "SECRET_EXPLANATION_CSG"
    refute_includes response.body, "CSG.OFF"
    refute_includes response.body, "Draft Rubric"
    preview_lesson = response.parsed_body.fetch("lesson")
    assert_equal @cohort.id, preview_lesson["cohort_id"]
    assert_equal true, preview_lesson["requires_github"]
    assert_equal "preview-cohort-repo", preview_lesson["repository_name"]
    blocks = preview_lesson.fetch("content_blocks")
    blocks.each { |block| refute block.key?("solution"), "student preview must omit solution key" }
    check_json = blocks.find { |b| b["block_type"] == "checkpoint" }.fetch("knowledge_check")
    refute check_json.key?("correct_option")
    refute check_json.key?("explanation")
    refute check_json.key?("learning_objective_id")
    assert_equal 0, check_json["attempt_count"]

    # Cohort feature toggle (knowledge_checks: false) hides knowledge_check in student preview
    @cohort.update!(settings: @cohort.settings.merge("features" => { "knowledge_checks" => false }))
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id, view: "student" }, headers: auth(@admin, "csg")
    assert_response :ok
    assert_nil response.parsed_body.dig("lesson", "content_blocks").find { |b| b["block_type"] == "checkpoint" }.fetch("knowledge_check")
    @cohort.update!(settings: {})

    # Instructor who does NOT teach the preview cohort gets 403; foreign/wrong-curriculum cohort gets 404
    unassigned_inst = User.create!(email: "unassigned-preview@example.test", clerk_id: "w2p3-unassigned-preview", role: :instructor, first_name: "Other")
    @csg.school_memberships.create!(user: unassigned_inst, role: :instructor, state: :active)
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id, view: "student" }, headers: auth(unassigned_inst, "csg")
    assert_response :forbidden
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @foreign_cohort.id, view: "student" }, headers: auth(@admin, "csg")
    assert_response :not_found
    get "/api/v1/lessons/#{@lesson.id}", params: { view: "student" }, headers: auth(@admin, "csg")
    assert_response :not_found

    # Flag-off never sets Cache-Control: no-store even on staff authoring endpoints
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    get "/api/v1/lessons/#{@lesson.id}", headers: auth(@admin, "csg")
    assert_response :ok
    refute_includes response.headers["Cache-Control"].to_s, "no-store"
    get "/api/v1/curricula", headers: auth(@admin, "csg")
    assert_response :ok
    refute_includes response.headers["Cache-Control"].to_s, "no-store"
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"

    # Learner feedback after an incorrect attempt still includes latest_attempt.correct_option and explanation
    KnowledgeCheckAttempt.create!(user: @student, enrollment: @enrollment, knowledge_check: @check, selected_option: 1, correct: false)
    get "/api/v1/lessons/#{@lesson.id}", headers: auth(@student, "csg")
    assert_response :ok
    student_check = response.parsed_body.dig("lesson", "content_blocks").find { |b| b["block_type"] == "checkpoint" }.fetch("knowledge_check")
    refute student_check.key?("correct_option")
    refute student_check.key?("explanation")
    assert_equal 0, student_check.dig("latest_attempt", "correct_option")
    assert_equal "SECRET_EXPLANATION_CSG", student_check.dig("latest_attempt", "explanation")

    # Enrollment-scoped view=student&student_id returns that student's block state with Cache-Control: no-store
    # and enforces both instructor cohort scoping and admin school scoping.
    Progress.create!(enrollment: @enrollment, user: @student, content_block: @exercise_block, status: :completed, completed_at: 1.hour.ago, school_id: @csg.id)
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id, view: "student", student_id: @student.id }, headers: auth(@admin, "csg")
    assert_response :ok
    assert_includes response.headers["Cache-Control"].to_s, "no-store"
    refute_includes response.body, "SECRET_STAFF_SOLUTION_CSG"
    preview_blocks = response.parsed_body.dig("lesson", "content_blocks")
    exercise_preview = preview_blocks.find { |b| b["id"] == @exercise_block.id }
    assert_equal "completed", exercise_preview.dig("progress", "status")
    check_preview = preview_blocks.find { |b| b["block_type"] == "checkpoint" }.fetch("knowledge_check")
    assert_equal 1, check_preview["attempt_count"]
    refute check_preview.key?("correct_option")

    # Unassigned instructor in the same school gets 403; foreign cohort, foreign student, or cross-school admin gets 404.
    foreign_student = User.create!(email: "other-student@example.test", clerk_id: "w2p3-other-student", role: :student, first_name: "Other", last_name: "Learner")
    @other.school_memberships.create!(user: foreign_student, role: :student, state: :active)
    Enrollment.create!(user: foreign_student, cohort: @foreign_cohort, status: :active, school_id: @other.id)
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id, view: "student", student_id: @student.id }, headers: auth(unassigned_inst, "csg")
    assert_response :forbidden
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @foreign_cohort.id, view: "student", student_id: @student.id }, headers: auth(@admin, "csg")
    assert_response :not_found
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id, view: "student", student_id: foreign_student.id }, headers: auth(@admin, "csg")
    assert_response :not_found
    get "/api/v1/lessons/#{@lesson.id}", params: { cohort_id: @cohort.id, view: "student", student_id: @student.id }, headers: auth(@foreign_admin, @other.slug)
    assert_response :not_found
  end

  test "authoring clone rejects incomplete source ownership and commits neither tree nor receipt" do
    KnowledgeCheck.where(id: @check.id).update_all(school_id: nil, curriculum_id: nil)

    assert_no_difference [ "Curriculum.count", "CurriculumModule.count", "Lesson.count", "ContentBlock.count", "KnowledgeCheck.count", "AuthoringClone.count" ] do
      post "/api/v1/curricula/#{@curriculum.id}/clone",
        params: { name: "Incomplete Clone", client_request_id: "incomplete-clone-01" },
        headers: auth(@admin, "csg"), as: :json
    end
    assert_response :unprocessable_entity
    assert_includes response.parsed_body["errors"].join(" "), "incomplete"

    target_curriculum = Curriculum.create!(name: "Target For Incomplete", school_id: @csg.id, status: :draft)
    assert_no_difference [ "CurriculumModule.count", "Lesson.count", "ContentBlock.count", "KnowledgeCheck.count", "AuthoringClone.count" ] do
      post "/api/v1/modules/#{@module.id}/clone",
        params: { name: "Incomplete Mod", curriculum_id: target_curriculum.id, position: 0, client_request_id: "incomplete-mod-01" },
        headers: auth(@admin, "csg"), as: :json
    end
    assert_response :unprocessable_entity
  end

  test "lesson duplication rejects incomplete ownership before changing the source or creating rows" do
    KnowledgeCheck.where(id: @check.id).update_all(school_id: nil, curriculum_id: nil)
    source = @lesson.reload.attributes
    checks = @check.reload.attributes
    block_ids = @lesson.content_blocks.order(:id).ids
    assert_no_difference [ "Lesson.count", "ContentBlock.count", "KnowledgeCheck.count", "ExerciseCheckPolicy.count", "ObjectiveAlignment.count" ] do
      post "/api/v1/lessons/#{@lesson.id}/duplicate", headers: auth(@admin, "csg"), as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body.fetch("error"), "ownership is incomplete"
    end
    assert_equal source, @lesson.reload.attributes
    assert_equal checks, @check.reload.attributes
    assert_equal block_ids, @lesson.content_blocks.order(:id).ids
  end

  test "flag-off course package import rejects non-CSG schools and keeps lookup in legacy namespace only" do
    package = {
      "schema_version" => 1, "key" => "flag-off-isolation-pkg", "revision" => "1.0.0",
      "title" => "Shared Key Course", "total_weeks" => 1,
      "modules" => [ {
        "key" => "m1", "title" => "M1", "total_days" => 5, "schedule_days" => "weekdays",
        "lessons" => [ {
          "key" => "l1", "title" => "L1", "lesson_type" => "reading", "release_day" => 0, "required" => true,
          "blocks" => [ { "key" => "b1", "block_type" => "text", "title" => "B1", "body" => "Hello" } ]
        } ]
      } ]
    }

    # Tagged non-CSG curriculum holding the same package key already exists
    foreign_pkg_curriculum = Curriculum.create!(
      name: "Other School Pkg", status: :draft, school_id: @other.id, course_package_key: "flag-off-isolation-pkg"
    )

    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    error = assert_raises(CoursePackageImporter::InvalidPackage) do
      CoursePackageImporter.new(package, school: @other).call
    end
    assert_includes error.message, "multi-school activation"

    # Flag-off preview and import only look in the legacy (school_id IS NULL) namespace
    preview = CoursePackageImporter.new(package).preview
    assert_nil preview[:existing_curriculum_id]

    imported = CoursePackageImporter.new(package).call
    legacy_curriculum = Curriculum.find(imported.fetch(:curriculum_id))
    assert_nil legacy_curriculum.school_id
    refute_equal foreign_pkg_curriculum.id, legacy_curriculum.id
    assert_equal @other.id, foreign_pkg_curriculum.reload.school_id
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
  end

  test "same admin can reuse a clone client_request_id across two schools and tagged clones stamp target curriculum keys" do
    # Make @admin an active admin in @other too
    @other.school_memberships.create!(user: @admin, role: :admin, state: :active)

    post "/api/v1/curricula/#{@curriculum.id}/clone",
      params: { name: "CSG Shared Key Clone", client_request_id: "cross-school-key-01" },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    csg_clone_id = response.parsed_body.dig("clone", "id")

    post "/api/v1/curricula/#{@foreign_curriculum.id}/clone",
      params: { name: "Other Shared Key Clone", client_request_id: "cross-school-key-01" },
      headers: auth(@admin, "actualize"), as: :json
    assert_response :created
    other_clone_id = response.parsed_body.dig("clone", "id")

    assert_equal @csg.id, Curriculum.find(csg_clone_id).school_id
    assert_equal @other.id, Curriculum.find(other_clone_id).school_id
    refute_equal csg_clone_id, other_clone_id

    # Cloning a tagged module into a different tagged same-school curriculum stamps target curriculum_id on every copied row
    target_curriculum = Curriculum.create!(name: "Target CSG Course", school_id: @csg.id, status: :draft)
    ExerciseCheckPolicy.create_version!(content_block: @exercise_block, required_checks: [ "rspec" ], created_by: @admin)
    post "/api/v1/modules/#{@module.id}/clone",
      params: {
        name: "Moved Copy",
        curriculum_id: target_curriculum.id, position: 0, client_request_id: "tagged-mod-clone-01"
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :created
    copied_mod = CurriculumModule.find(response.parsed_body.dig("clone", "id"))
    assert_equal [ @csg.id, target_curriculum.id ], [ copied_mod.school_id, copied_mod.curriculum_id ]
    copied_lesson = copied_mod.all_lessons.sole
    assert_equal [ @csg.id, target_curriculum.id ], [ copied_lesson.school_id, copied_lesson.curriculum_id ]
    copied_lesson.content_blocks.each do |block|
      assert_equal [ @csg.id, target_curriculum.id ], [ block.school_id, block.curriculum_id ]
    end
    assert_equal [ @csg.id, target_curriculum.id ], KnowledgeCheck.where(curriculum_id: target_curriculum.id).sole.values_at(:school_id, :curriculum_id)
    assert_equal [ @csg.id, target_curriculum.id ], ExerciseCheckPolicy.where(curriculum_id: target_curriculum.id).sole.values_at(:school_id, :curriculum_id)
  end

  test "nested boundary gaps return 404 or filter untagged ownership cleanly" do
    # 1. Reorder rejects an untagged module ID with 404 and leaves positions unchanged
    untagged_mod = @curriculum.modules.create!(name: "Untagged Mod", position: 2)
    CurriculumModule.where(id: untagged_mod.id).update_all(school_id: nil)
    positions_before = @curriculum.modules.order(:id).pluck(:id, :position)

    post "/api/v1/curricula/#{@curriculum.id}/modules/reorder",
      params: { module_ids: [ @module.id, @module_two.id, untagged_mod.id ] },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    assert_equal positions_before, @curriculum.modules.order(:id).pluck(:id, :position)

    # 2. Foreign nested rubric objective returns 404 on create and update and writes nothing
    foreign_obj = @foreign_curriculum.learning_objectives.create!(code: "OTH.1", title: "Foreign Obj", success_criteria: "Foreign")
    assert_no_difference [ "Rubric.count", "RubricCriterion.count" ] do
      post "/api/v1/rubrics",
        params: {
          rubric: {
            curriculum_id: @curriculum.id, title: "Bad Rubric",
            criteria: [ { title: "Bad", description: "Cross-school", learning_objective_id: foreign_obj.id } ]
          }
        },
        headers: auth(@admin, "csg"), as: :json
    end
    assert_response :not_found

    patch "/api/v1/rubrics/#{@rubric.id}",
      params: {
        rubric: {
          title: "Still Bad",
          criteria: [ { title: "Bad", description: "Cross-school", learning_objective_id: foreign_obj.id } ]
        }
      },
      headers: auth(@admin, "csg"), as: :json
    assert_response :not_found
    assert_equal "CSG Rubric", @rubric.reload.title

    # 3. Check-policy history filters out untagged policy versions
    tagged_policy = ExerciseCheckPolicy.create_version!(content_block: @exercise_block, required_checks: [ "rspec" ], created_by: @admin)
    untagged_policy = ExerciseCheckPolicy.create!(
      content_block: @exercise_block, version: 2, active: false, required_checks: [ "legacy" ], created_by: @admin
    )
    ExerciseCheckPolicy.where(id: untagged_policy.id).update_all(school_id: nil, curriculum_id: nil)

    get "/api/v1/content_blocks/#{@exercise_block.id}/check_policy", headers: auth(@admin, "csg")
    assert_response :ok
    assert_equal [ tagged_policy.id ], response.parsed_body.fetch("versions").map { |v| v["id"] }
  end

  test "dated CSG repair rejects a foreign draft under COPY_KEY and flag-off prework reuses untagged curriculum" do
    # Foreign school draft holding COPY_KEY must NOT be matched by dated CSG repair
    foreign_draft = Curriculum.create!(
      name: "Foreign Draft", status: :draft, school_id: @other.id,
      course_package_key: CurriculumRepair20261119::COPY_KEY
    )
    # Create a CSG source curriculum at SOURCE_ID so verify_csg_scope! passes
    Curriculum.insert!({
      id: CurriculumRepair20261119::SOURCE_ID, name: "CSG Source", status: 1,
      school_id: @csg.id, grading_scale: "letter_abc_redo", created_at: Time.current, updated_at: Time.current
    }) unless Curriculum.exists?(id: CurriculumRepair20261119::SOURCE_ID)
    Curriculum.where(id: CurriculumRepair20261119::SOURCE_ID).update_all(school_id: @csg.id)

    assert_raises(ActiveRecord::RecordNotFound) do
      CurriculumRepair20261119.copy_reference_snapshot(school_slug: "csg")
    end
    assert_raises(ActiveRecord::RecordNotFound) do
      CurriculumRepair20261119.new(school_slug: "csg").run_copy_references(apply: false)
    end
    assert foreign_draft.reload.persisted?

    # With flag off, finding the CSG bootcamp curriculum reuses an existing untagged row instead of duplicating
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    untagged_bootcamp = Curriculum.create!(name: "CSG Full-Stack Bootcamp 2026", status: :active)
    assert_nil untagged_bootcamp.school_id
    found = (SchoolContext.enabled? ? Curriculum.where(school_id: @csg.id) : Curriculum)
      .find_or_create_by!(name: "CSG Full-Stack Bootcamp 2026")
    assert_equal untagged_bootcamp.id, found.id
    assert_equal 1, Curriculum.where(name: "CSG Full-Stack Bootcamp 2026").count
  end

  private

  def attach_legacy_video
    key = "content_videos/00000000-0000-4000-8000-000000000001/intro.mp4"
    @video_block.update!(
      video_url: nil, s3_video_key: key, s3_video_content_type: "video/mp4", s3_video_size: 1024,
      s3_video_uploaded_by: @admin, s3_video_uploaded_at: Time.current
    )
    key
  end

  def auth(user, slug)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => slug }
  end

  def with_stubbed_s3
    configured = S3Service.method(:configured?)
    post_method = S3Service.method(:generate_presigned_post)
    url_method = S3Service.method(:generate_presigned_url)
    exists_method = S3Service.method(:object_exists?)
    metadata_method = S3Service.method(:object_metadata)
    fake_post = Struct.new(:url, :fields).new("https://s3.example.test/upload", { "key" => "ok" })
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:generate_presigned_post) { |_key, _ct| fake_post }
    S3Service.define_singleton_method(:generate_presigned_url) { |key, **| "https://s3.example.test/#{key}" }
    S3Service.define_singleton_method(:object_exists?) { |_key| true }
    S3Service.define_singleton_method(:object_metadata) { |_key| { content_type: "video/mp4", content_length: 1024 } }
    yield
  ensure
    S3Service.define_singleton_method(:configured?, configured)
    S3Service.define_singleton_method(:generate_presigned_post, post_method)
    S3Service.define_singleton_method(:generate_presigned_url, url_method)
    S3Service.define_singleton_method(:object_exists?, exists_method)
    S3Service.define_singleton_method(:object_metadata, metadata_method)
  end
end
