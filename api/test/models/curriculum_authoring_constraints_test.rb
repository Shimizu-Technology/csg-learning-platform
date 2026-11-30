require "test_helper"

class CurriculumAuthoringConstraintsTest < ActiveSupport::TestCase
  setup do
    @school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other_school = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")

    @admin = User.create!(email: "author-admin@example.test", clerk_id: "author-admin", role: :admin)
    @nonmember = User.create!(email: "author-nonmember@example.test", clerk_id: "author-nonmember", role: :admin)
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)

    @curriculum = Curriculum.create!(name: "Course A", school_id: @school.id)
    @same_school_other_curriculum = Curriculum.create!(name: "Course B", school_id: @school.id)
    @foreign_curriculum = Curriculum.create!(name: "Foreign course", school_id: @other_school.id)

    @module = @curriculum.modules.create!(name: "Week 1")
    @lesson = @module.all_lessons.create!(title: "Lesson 1", position: 0, release_day: 0)
    @exercise = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Exercise 1")
    @checkpoint = @lesson.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Checkpoint 1")

    @objective = @curriculum.learning_objectives.create!(code: "LO1", title: "Obj 1", success_criteria: "Pass")
    @other_objective = @same_school_other_curriculum.learning_objectives.create!(code: "LO2", title: "Obj 2", success_criteria: "Pass")
    @foreign_objective = @foreign_curriculum.learning_objectives.create!(code: "LO3", title: "Foreign", success_criteria: "Pass")

    @rubric = @curriculum.rubrics.create!(
      title: "Rubric 1",
      rubric_criteria_attributes: [ { title: "Quality", description: "Clean code", learning_objective: @objective } ]
    )
    @cohort = Cohort.create!(name: "Cohort A", curriculum: @curriculum, school_id: @school.id, start_date: Date.current)
    @foreign_cohort = Cohort.create!(name: "Foreign Cohort", curriculum: @foreign_curriculum, school_id: @other_school.id, start_date: Date.current)
  end

  test "CurriculumOwnership stamps school_id and curriculum_id across authoring hierarchy" do
    check = @checkpoint.create_knowledge_check!(
      prompt: "What is 2+2?", options: %w[3 4], correct_option: 1, explanation: "Four", learning_objective: @objective
    )
    policy = ExerciseCheckPolicy.create_version!(
      content_block: @exercise, required_checks: %w[rspec], created_by: @admin
    )
    alignment = @lesson.objective_alignments.create!(learning_objective: @objective, content_block: @exercise, position: 0)

    assert_equal @school.id, @module.school_id
    assert_equal [ @school.id, @curriculum.id ], [ @lesson.school_id, @lesson.curriculum_id ]
    assert_equal [ @school.id, @curriculum.id ], [ @exercise.school_id, @exercise.curriculum_id ]
    assert_equal [ @school.id, @curriculum.id ], [ check.school_id, check.curriculum_id ]
    assert_equal [ @school.id, @curriculum.id ], [ policy.school_id, policy.curriculum_id ]
    assert_equal @school.id, @objective.school_id
    assert_equal @school.id, @rubric.school_id
    assert_equal [ @school.id, @curriculum.id ], [ @rubric.rubric_criteria.sole.school_id, @rubric.rubric_criteria.sole.curriculum_id ]
    assert_equal [ @school.id, @curriculum.id ], [ alignment.school_id, alignment.curriculum_id ]
  end

  test "raw writes enforce knowledge_checks, exercise_check_policies, content_blocks, and authoring_clones FKs and checks" do
    assert_fk "fk_content_blocks_s3_video_uploaded_by_membership" do
      @exercise.update_columns(s3_video_uploaded_by_id: @nonmember.id)
    end

    assert_fk "fk_knowledge_checks_content_block_school" do
      KnowledgeCheck.insert_all!([ {
        content_block_id: @checkpoint.id, prompt: "Q?", options: %w[A B], correct_option: 0, explanation: "A",
        school_id: @school.id, curriculum_id: @same_school_other_curriculum.id
      } ])
    end
    assert_fk "fk_knowledge_checks_learning_objective_school" do
      KnowledgeCheck.insert_all!([ {
        content_block_id: @checkpoint.id, prompt: "Q?", options: %w[A B], correct_option: 0, explanation: "A",
        learning_objective_id: @other_objective.id, school_id: @school.id, curriculum_id: @curriculum.id
      } ])
    end
    assert_check "chk_knowledge_checks_ownership_keys" do
      KnowledgeCheck.insert_all!([ {
        content_block_id: @checkpoint.id, prompt: "Q?", options: %w[A B], correct_option: 0, explanation: "A",
        school_id: @school.id, curriculum_id: nil
      } ])
    end

    assert_fk "fk_exercise_check_policies_content_block_school" do
      ExerciseCheckPolicy.insert_all!([ {
        content_block_id: @exercise.id, version: 1, active: true, required_checks: %w[test],
        school_id: @school.id, curriculum_id: @same_school_other_curriculum.id
      } ])
    end
    assert_fk "fk_exercise_check_policies_created_by_membership" do
      ExerciseCheckPolicy.insert_all!([ {
        content_block_id: @exercise.id, version: 1, active: true, required_checks: %w[test],
        created_by_id: @nonmember.id, school_id: @school.id, curriculum_id: @curriculum.id
      } ])
    end
    assert_check "chk_exercise_check_policies_ownership_keys" do
      ExerciseCheckPolicy.insert_all!([ {
        content_block_id: @exercise.id, version: 1, active: true, required_checks: %w[test],
        school_id: @school.id, curriculum_id: nil
      } ])
    end

    assert ActiveRecord::Base.connection.foreign_keys(:authoring_clones).any? { |fk| fk.name == "fk_authoring_clones_school" }
    error = assert_raises(ActiveRecord::InvalidForeignKey) do
      ActiveRecord::Base.transaction(requires_new: true) do
        AuthoringClone.insert_all!([ {
          user_id: @admin.id, school_id: 999_999, client_request_id: "bad-school-0001",
          fingerprint: "fp", record_type: "Curriculum", record_id: @curriculum.id
        } ])
      end
    end
    assert_includes %w[fk_authoring_clones_school fk_authoring_clones_user_membership],
      error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
    assert_fk "fk_authoring_clones_user_membership" do
      AuthoringClone.insert_all!([ {
        user_id: @nonmember.id, school_id: @school.id, client_request_id: "nonmember-0001",
        fingerprint: "fp", record_type: "Curriculum", record_id: @curriculum.id
      } ])
    end
    @school.school_memberships.find_by!(user: @admin).update!(state: :revoked)
    assert_difference "AuthoringClone.count" do
      AuthoringClone.insert_all!([ {
        user_id: @admin.id, school_id: @school.id, client_request_id: "historical-0001",
        fingerprint: "fp", record_type: "Curriculum", record_id: @curriculum.id
      } ])
    end
  end

  test "curriculum_copies and typed content_redirects enforce school boundaries and preserve deletion semantics" do
    copy_curriculum = Curriculum.create!(name: "Course A (copy)", school_id: @school.id)
    copy_module = copy_curriculum.modules.create!(name: "Week 1")
    copy_lesson = copy_module.all_lessons.create!(title: "Lesson 1", position: 0, release_day: 0)
    copy_block = copy_lesson.content_blocks.create!(block_type: :checkpoint, position: 0, title: "Checkpoint 1")
    copy_check = copy_block.create_knowledge_check!(prompt: "Q?", options: %w[A B], correct_option: 0, explanation: "A")

    assert_fk "fk_curriculum_copies_source_curriculum_school" do
      CurriculumCopy.insert_all!([ {
        cohort_id: @cohort.id, school_id: @school.id, source_curriculum_id: @foreign_curriculum.id,
        copy_curriculum_id: copy_curriculum.id, created_by_id: @admin.id, created_at: Time.current
      } ])
    end
    assert_fk "fk_curriculum_copies_copy_curriculum_school" do
      CurriculumCopy.insert_all!([ {
        cohort_id: @cohort.id, school_id: @school.id, source_curriculum_id: @curriculum.id,
        copy_curriculum_id: @foreign_curriculum.id, created_by_id: @admin.id, created_at: Time.current
      } ])
    end
    assert_fk "fk_curriculum_copies_cohort_school" do
      CurriculumCopy.insert_all!([ {
        cohort_id: @foreign_cohort.id, school_id: @school.id, source_curriculum_id: @curriculum.id,
        copy_curriculum_id: copy_curriculum.id, created_by_id: @admin.id, created_at: Time.current
      } ])
    end
    assert_fk "fk_curriculum_copies_created_by_membership" do
      CurriculumCopy.insert_all!([ {
        cohort_id: @cohort.id, school_id: @school.id, source_curriculum_id: @curriculum.id,
        copy_curriculum_id: copy_curriculum.id, created_by_id: @nonmember.id, created_at: Time.current
      } ])
    end

    copy = CurriculumCopy.create!(
      cohort: @cohort, source_curriculum: @curriculum, copy_curriculum: copy_curriculum,
      created_by: @admin, created_at: Time.current
    )
    assert_equal @school.id, copy.school_id

    # Cross-curriculum typed redirect target fails FK
    assert_fk "fk_content_redirects_new_lesson_school" do
      ContentRedirect.insert_all!([ {
        curriculum_copy_id: copy.id, cohort_id: @cohort.id, school_id: @school.id,
        destination_curriculum_id: copy_curriculum.id, record_type: "Lesson",
        old_id: @lesson.id, new_id: @lesson.id, new_lesson_id: @lesson.id, created_at: Time.current
      } ])
    end
    # Mismatched record_type / typed column fails check
    assert_check "chk_content_redirects_typed_target" do
      ContentRedirect.insert_all!([ {
        curriculum_copy_id: copy.id, cohort_id: @cohort.id, school_id: @school.id,
        destination_curriculum_id: copy_curriculum.id, record_type: "Lesson",
        old_id: @lesson.id, new_id: copy_lesson.id, new_module_id: copy_module.id, created_at: Time.current
      } ])
    end
    # Two typed columns set fails check
    assert_check "chk_content_redirects_typed_target" do
      ContentRedirect.insert_all!([ {
        curriculum_copy_id: copy.id, cohort_id: @cohort.id, school_id: @school.id,
        destination_curriculum_id: copy_curriculum.id, record_type: "Lesson",
        old_id: @lesson.id, new_id: copy_lesson.id, new_lesson_id: copy_lesson.id, new_module_id: copy_module.id, created_at: Time.current
      } ])
    end
    # Typed column without school_id fails check
    assert_check "chk_content_redirects_typed_target" do
      ContentRedirect.insert_all!([ {
        curriculum_copy_id: copy.id, cohort_id: @cohort.id, school_id: nil,
        destination_curriculum_id: nil, record_type: "Lesson",
        old_id: @lesson.id, new_id: copy_lesson.id, new_lesson_id: copy_lesson.id, created_at: Time.current
      } ])
    end

    # Valid typed redirects for all four types
    redirects = [
      ContentRedirect.create!(curriculum_copy: copy, cohort: @cohort, record_type: "CurriculumModule", old_id: @module.id, new_id: copy_module.id, created_at: Time.current),
      ContentRedirect.create!(curriculum_copy: copy, cohort: @cohort, record_type: "Lesson", old_id: @lesson.id, new_id: copy_lesson.id, created_at: Time.current),
      ContentRedirect.create!(curriculum_copy: copy, cohort: @cohort, record_type: "ContentBlock", old_id: @checkpoint.id, new_id: copy_block.id, created_at: Time.current),
      ContentRedirect.create!(curriculum_copy: copy, cohort: @cohort, record_type: "KnowledgeCheck", old_id: 999, new_id: copy_check.id, created_at: Time.current)
    ]
    assert_equal copy_module.id, redirects[0].new_module_id
    assert_equal copy_lesson.id, redirects[1].new_lesson_id
    assert_equal copy_block.id, redirects[2].new_content_block_id
    assert_equal copy_check.id, redirects[3].new_knowledge_check_id

    # Deleting copied targets nullifies only the typed column and retains school_id + historical snapshot
    copy_check.destroy!
    assert_nil redirects[3].reload.new_knowledge_check_id
    assert_equal @school.id, redirects[3].school_id
    assert_equal copy_check.id, redirects[3].new_id

    copy_block.destroy!
    assert_nil redirects[2].reload.new_content_block_id
    assert_equal @school.id, redirects[2].school_id

    copy_lesson.destroy!
    assert_nil redirects[1].reload.new_lesson_id
    assert_equal @school.id, redirects[1].school_id

    copy_module.destroy!
    assert_nil redirects[0].reload.new_module_id
    assert_equal @school.id, redirects[0].school_id

    # Destroying the source curriculum nullifies source_curriculum_id without nullifying school_id
    @cohort.update!(curriculum: copy_curriculum)
    @curriculum.destroy!
    assert_nil copy.reload.source_curriculum_id
    assert_equal @school.id, copy.school_id
  end

  private

  def assert_fk(name)
    error = assert_raises(ActiveRecord::InvalidForeignKey) do
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    end
    assert_equal name, error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end

  def assert_check(name)
    error = assert_raises(ActiveRecord::StatementInvalid) do
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    end
    assert_instance_of PG::CheckViolation, error.cause
    assert_equal name, error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end
end
