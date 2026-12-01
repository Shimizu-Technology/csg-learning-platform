class CohortStaffOwnerValidator < ActiveModel::EachValidator
  MESSAGE = "must be an active admin or an active instructor assigned to this cohort, with an accepted invitation".freeze

  def validate_each(record, attribute, value)
    cohort = record.enrollment&.cohort
    allowed = SchoolContext.enabled? ? SupportStaffAccess.valid_cohort_owner?(value, cohort) : (value && !value.invite_pending? && value.can_teach_cohort?(cohort))
    record.errors.add(attribute, MESSAGE) unless allowed
  end
end
