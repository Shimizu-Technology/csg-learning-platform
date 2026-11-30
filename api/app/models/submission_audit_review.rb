class SubmissionAuditReview < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :content_block, curriculum: true

  belongs_to :content_block
  belongs_to :reviewed_by, class_name: "User", optional: true
  validates :content_digest, presence: true
  validate :reviewer_must_belong_to_school, if: -> { SchoolContext.enabled? && reviewed_by_id.present? && will_save_change_to_reviewed_by_id? }

  private

  def reviewer_must_belong_to_school
    resolved_school_id = school_id || content_block&.school_id
    return if SupportStaffAccess.staff_in_school?(reviewed_by, school_id: resolved_school_id)

    errors.add(:reviewed_by, "must be active staff in this school")
  end
end
