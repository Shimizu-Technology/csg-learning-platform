class SubmissionAuditReview < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :content_block, curriculum: true

  belongs_to :content_block
  belongs_to :reviewed_by, class_name: "User", optional: true
  validates :content_digest, presence: true
end
