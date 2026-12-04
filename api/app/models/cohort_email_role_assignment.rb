class CohortEmailRoleAssignment < ApplicationRecord
  belongs_to :school
  belongs_to :cohort
  belongs_to :staff_user, class_name: "User"

  validates :role_key, format: { with: CohortEmailTemplateVersion::KEY_FORMAT }, exclusion: { in: %w[school] }
  validates :title_override, length: { maximum: 120 },
    format: { without: CohortEmailTemplateVersion::SUBJECT_CONTROL }, allow_nil: true
end
