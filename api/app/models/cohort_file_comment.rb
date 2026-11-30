# A review comment on a file in a student's folder. Only that student and
# cohort staff can read or write them.
class CohortFileComment < ApplicationRecord
  MAX_BODY_LENGTH = 4_000

  attr_readonly :school_id

  belongs_to :school, optional: true
  belongs_to :cohort_file
  belongs_to :user

  before_validation :derive_school_ownership, if: -> { SchoolContext.enabled? }
  before_validation :normalize_body

  validates :body, presence: true, length: { maximum: MAX_BODY_LENGTH }
  validate :no_null_bytes

  def comment_json(viewer:, can_write:, viewer_staff: nil)
    staff_viewer = viewer_staff.nil? ? (SchoolContext.enabled? ? SchoolContext.role_for(viewer).in?(%w[admin instructor]) : viewer.staff?) : viewer_staff
    {
      id: id, cohort_file_id: cohort_file_id, body: body, created_at: created_at.iso8601,
      author_id: user_id, author_name: user.full_name, author_role: author_role_label,
      can_delete: can_write && (staff_viewer || user_id == viewer.id)
    }
  end

  private

  def derive_school_ownership
    self.school_id ||= cohort_file.school_id if cohort_file&.school_id && (new_record? || school_id)
  end

  def author_role_label
    if SchoolContext.enabled? && school_id
      role = SchoolMembership.where(school_id: school_id, user_id: user_id).pick(:role)
      return role == "student" ? "student" : "staff" if role
    end

    user.student? ? "student" : "staff"
  end

  # Null characters are noted before stripping, which would drop trailing ones.
  def normalize_body
    @null_in_body = body.to_s.include?("\u0000")
    self.body = body.to_s.strip.presence
  end

  def no_null_bytes
    errors.add(:body, "can't contain null characters") if @null_in_body || body&.include?("\u0000")
  end
end
