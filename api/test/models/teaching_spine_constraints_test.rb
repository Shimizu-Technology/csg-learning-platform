require "test_helper"

class TeachingSpineConstraintsTest < ActiveSupport::TestCase
  setup do
    @school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other_school = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    @curriculum = Curriculum.create!(name: "Course A", school_id: @school.id)
    @same_school_curriculum = Curriculum.create!(name: "Course B", school_id: @school.id)
    @other_curriculum = Curriculum.create!(name: "Foreign course", school_id: @other_school.id)
    @cohort = Cohort.create!(name: "Class A", curriculum: @curriculum, school_id: @school.id, start_date: Date.current)
    @learner = User.create!(email: "member@example.test", clerk_id: "member")
    @nonmember = User.create!(email: "nonmember@example.test", clerk_id: "nonmember")
    @school.school_memberships.create!(user: @learner, role: :student, state: :active)
  end

  test "raw writes require matching roots and membership and accept a historical member" do
    assert_fk "fk_cohorts_curriculum_school" do
      @cohort.update_columns(curriculum_id: @other_curriculum.id)
    end
    enrollment_columns = { cohort_id: @cohort.id, school_id: @school.id, curriculum_id: @curriculum.id }
    assert_fk "fk_enrollments_user_membership" do
      Enrollment.insert_all!([ enrollment_columns.merge(user_id: @nonmember.id) ])
    end
    assert_fk "fk_enrollments_cohort_school" do
      Enrollment.insert_all!([ enrollment_columns.merge(user_id: @learner.id, curriculum_id: @same_school_curriculum.id) ])
    end
    @school.school_memberships.find_by!(user: @learner).update!(state: :revoked)
    assert_difference "Enrollment.count" do
      Enrollment.insert_all!([ enrollment_columns.merge(user_id: @learner.id) ])
    end
    assert_fk "fk_cohort_instructor_assignments_user_membership" do
      CohortInstructorAssignment.insert_all!([ { cohort_id: @cohort.id, school_id: @school.id, user_id: @nonmember.id } ])
    end
    assert_fk "fk_cohorts_support_instructor_membership" do
      @cohort.update_columns(support_instructor_id: @nonmember.id)
    end
  end

  test "raw windows and assignments cannot bridge two curricula within one school" do
    first = @curriculum.modules.create!(name: "First", school_id: @school.id)
    second = @same_school_curriculum.modules.create!(name: "Second", school_id: @school.id)
    lesson = second.lessons.create!(title: "Second lesson", school_id: @school.id, curriculum_id: @same_school_curriculum.id)
    enrollment = @cohort.enrollments.create!(user: @learner, school_id: @school.id, curriculum_id: @curriculum.id)
    keys = enrollment.teaching_assignment_keys

    assert_difference "ModuleAssignment.count" do
      ModuleAssignment.insert_all!([ keys.merge(enrollment_id: enrollment.id, module_id: first.id) ])
    end
    assert_fk "fk_module_assignments_module_school" do
      ModuleAssignment.insert_all!([ keys.merge(enrollment_id: enrollment.id, module_id: second.id) ])
    end
    assert_fk "fk_lesson_assignments_lesson_school" do
      LessonAssignment.insert_all!([ keys.merge(enrollment_id: enrollment.id, lesson_id: lesson.id) ])
    end
    assert_fk "fk_cohort_module_schedules_module_school" do
      CohortModuleSchedule.insert_all!([ keys.merge(cohort_id: @cohort.id, module_id: second.id, start_date: Date.current) ])
    end
    assert_fk "fk_cohort_module_submission_windows_module_school" do
      CohortModuleSubmissionWindow.insert_all!([ keys.merge(cohort_id: @cohort.id, module_id: second.id, week_number: 1) ])
    end
    assert_fk "fk_cohort_module_submission_windows_updated_by_membership" do
      CohortModuleSubmissionWindow.insert_all!([ keys.merge(cohort_id: @cohort.id, module_id: first.id, week_number: 1, updated_by_id: @nonmember.id) ])
    end

    error = assert_raises(ActiveRecord::StatementInvalid) do
      Enrollment.transaction(requires_new: true) { enrollment.update_columns(curriculum_id: nil) }
    end
    assert_instance_of PG::CheckViolation, error.cause
  end

  private

  def assert_fk(name)
    error = assert_raises(ActiveRecord::InvalidForeignKey) do
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    end
    assert_equal name, error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end
end
