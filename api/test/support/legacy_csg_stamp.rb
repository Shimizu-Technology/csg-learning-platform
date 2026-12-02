# Simulates the OK B stamp (schools:stamp_legacy_ownership) on the rows a test
# built: CSG's school_id plus the derived curriculum keys, parents before
# children, only on rows still NULL. Learner work stays NULL, as rows the stamp
# skips do. Rows created afterwards stay NULL, as flag-off writes do.
require_relative "legacy_workspace_ownership_fixture"

module LegacyCsgStamp
  include LegacyWorkspaceOwnershipFixture
  CSG = School::CSG_ID

  STATEMENTS = [
    "UPDATE curricula SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE cohorts SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE modules SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE rubrics SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE learning_objectives SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE curriculum_resources SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE lessons SET school_id = %<school>d, curriculum_id = m.curriculum_id FROM modules m WHERE m.id = lessons.module_id AND lessons.school_id IS NULL",
    "UPDATE content_blocks SET school_id = %<school>d, curriculum_id = l.curriculum_id FROM lessons l WHERE l.id = content_blocks.lesson_id AND content_blocks.school_id IS NULL",
    "UPDATE rubric_criteria SET school_id = %<school>d, curriculum_id = r.curriculum_id FROM rubrics r WHERE r.id = rubric_criteria.rubric_id AND rubric_criteria.school_id IS NULL",
    "UPDATE knowledge_checks SET school_id = %<school>d, curriculum_id = b.curriculum_id FROM content_blocks b WHERE b.id = knowledge_checks.content_block_id AND knowledge_checks.school_id IS NULL",
    "UPDATE objective_alignments SET school_id = %<school>d, curriculum_id = l.curriculum_id FROM lessons l WHERE l.id = objective_alignments.lesson_id AND objective_alignments.school_id IS NULL",
    "UPDATE exercise_check_policies SET school_id = %<school>d, curriculum_id = b.curriculum_id FROM content_blocks b WHERE b.id = exercise_check_policies.content_block_id AND exercise_check_policies.school_id IS NULL",
    "UPDATE enrollments SET school_id = %<school>d, curriculum_id = c.curriculum_id FROM cohorts c WHERE c.id = enrollments.cohort_id AND enrollments.school_id IS NULL",
    "UPDATE cohort_instructor_assignments SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE cohort_module_schedules SET school_id = %<school>d, curriculum_id = c.curriculum_id FROM cohorts c WHERE c.id = cohort_module_schedules.cohort_id AND cohort_module_schedules.school_id IS NULL",
    "UPDATE cohort_module_submission_windows SET school_id = %<school>d, curriculum_id = c.curriculum_id FROM cohorts c WHERE c.id = cohort_module_submission_windows.cohort_id AND cohort_module_submission_windows.school_id IS NULL",
    "UPDATE module_assignments SET school_id = %<school>d, curriculum_id = e.curriculum_id FROM enrollments e WHERE e.id = module_assignments.enrollment_id AND module_assignments.school_id IS NULL",
    "UPDATE lesson_assignments SET school_id = %<school>d, curriculum_id = e.curriculum_id FROM enrollments e WHERE e.id = lesson_assignments.enrollment_id AND lesson_assignments.school_id IS NULL",
    "UPDATE workspaces SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE channels SET school_id = %<school>d WHERE school_id IS NULL",
    "UPDATE announcements SET school_id = %<school>d WHERE school_id IS NULL"
  ].freeze

  def ensure_csg_school!
    School.csg || School.create!(id: CSG, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
  end

  # Every user needs a membership before rows naming them are stamped (the
  # membership FKs), as the production backfill guarantees for CSG. Another
  # school's id builds the same graph owned by that school.
  def stamp_csg!(school_id: CSG)
    ensure_csg_school!
    User.where.not(id: SchoolMembership.where(school_id: school_id).select(:user_id)).find_each do |user|
      SchoolMembership.create!(school_id: school_id, user: user, role: user.role, state: "active")
    end
    with_deferred_legacy_workspace_key do |connection|
      STATEMENTS.each { |sql| connection.execute(format(sql, school: Integer(school_id))) }
    end
  end
end
