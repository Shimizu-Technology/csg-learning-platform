# Explicit school-bound staff, owner, and learner membership checks for
# grading, learner work, support, and booking models/services.
#
# Unlike User#can_teach_cohort? (which binds to the current request's
# SchoolContext), these checks evaluate ANY target user against an explicit
# school_id (derived from the cohort or record), so admin-assigned owners,
# hosts, validators, jobs, and replay callers work accurately across schools.
module SupportStaffAccess
  module_function

  def staff_in_school?(user, school_id:)
    return user&.staff? == true unless SchoolContext.enabled?
    return false unless user&.persisted? && !user.archived? && school_id.present?

    SchoolMembership.active.where(school_id: school_id, user_id: user.id, role: %w[admin instructor]).exists?
  end

  def admin_in_school?(user, school_id:)
    return user&.admin? == true && !user.archived? unless SchoolContext.enabled?
    return false unless user&.persisted? && !user.archived? && school_id.present?

    SchoolMembership.active.where(school_id: school_id, user_id: user.id, role: "admin").exists?
  end

  def student_in_school?(user, school_id:)
    return user&.student? == true unless SchoolContext.enabled?
    return false unless user&.persisted? && !user.archived? && school_id.present?

    SchoolMembership.where(school_id: school_id, user_id: user.id, role: "student", state: %w[active pending]).exists?
  end

  def staff_for_record?(user, record)
    return user&.staff? == true unless SchoolContext.enabled?

    school_id = school_id_for_record(record)
    staff_in_school?(user, school_id: school_id)
  end

  def can_teach_cohort?(user, cohort)
    return user&.can_teach_cohort?(cohort) == true unless SchoolContext.enabled?
    return false unless user&.persisted? && !user.archived? && cohort&.school_id.present?

    membership = SchoolMembership.active.where(school_id: cohort.school_id, user_id: user.id).pick(:role)
    return true if membership == "admin"
    return false unless membership == "instructor"

    CohortInstructorAssignment.where(school_id: cohort.school_id, cohort_id: cohort.id, user_id: user.id).exists?
  end

  def valid_cohort_owner?(user, cohort)
    return user.present? && !user.invite_pending? && user.can_teach_cohort?(cohort) unless SchoolContext.enabled?
    return false unless user&.persisted? && !user.archived? && cohort&.school_id.present?

    # Active school membership already excludes pending/paused/revoked accounts.
    can_teach_cohort?(user, cohort)
  end

  def preload_cohort_owner_eligibility(records)
    candidates = records.to_h { |record| [ record, [ record.owner, record.enrollment.cohort ] ] }
    eligibility = school_teaching_eligibility(candidates.values)
    candidates.filter_map do |record, (user, cohort)|
      key = [ user&.id, cohort.id ]
      [ record, eligibility[key] ] if eligibility.key?(key)
    end.to_h
  end

  # Batch equivalent of the school-scoped branch in can_teach_cohort?.
  def school_teaching_eligibility(pairs)
    candidates = pairs.select { |user, cohort| user&.persisted? && !user.archived? && cohort.school_id.present? }
    school_ids = candidates.map { |_, cohort| cohort.school_id }.uniq
    cohort_ids = candidates.map { |_, cohort| cohort.id }.uniq
    user_ids = candidates.map { |user, _| user.id }.uniq
    roles = SchoolMembership.active.where(school_id: school_ids, user_id: user_ids)
      .pluck(:school_id, :user_id, :role).to_h { |school_id, user_id, role| [ [ school_id, user_id ], role ] }
    assignments = CohortInstructorAssignment.where(school_id: school_ids, cohort_id: cohort_ids, user_id: user_ids)
      .pluck(:school_id, :cohort_id, :user_id).to_set

    candidates.to_h do |user, cohort|
      role = roles[[ cohort.school_id, user.id ]]
      [ [ user.id, cohort.id ], role == "admin" || (role == "instructor" && assignments.include?([ cohort.school_id, cohort.id, user.id ])) ]
    end
  end

  def school_id_for_record(record)
    return nil unless record

    record[:school_id] if record.has_attribute?(:school_id) && record[:school_id].present?
  end
end
