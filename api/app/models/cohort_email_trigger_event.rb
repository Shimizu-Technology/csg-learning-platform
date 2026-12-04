class CohortEmailTriggerEvent < ApplicationRecord
  KINDS = %w[first_enrollment purchase_fulfilled first_course_open certificate_issued].freeze

  belongs_to :school
  belongs_to :cohort
  belongs_to :recipient_user, class_name: "User", optional: true

  attr_readonly :school_id, :cohort_id, :recipient_key, :kind, :source_key

  validates :kind, inclusion: { in: KINDS }
  validates :recipient_key, :source_key, presence: true

  scope :pending, -> { where(planned: false, scrubbed: false) }
end
