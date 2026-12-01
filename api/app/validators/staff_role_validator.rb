class StaffRoleValidator < ActiveModel::EachValidator
  def validate_each(record, attribute, value)
    return unless value

    allowed = SchoolContext.enabled? ? SupportStaffAccess.staff_for_record?(value, record) : value.staff?
    record.errors.add(attribute, "must be staff") unless allowed
  end
end
