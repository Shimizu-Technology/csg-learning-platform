class CohortEmailScheduleRevision < ApplicationRecord
  belongs_to :school
  belongs_to :cohort
  belongs_to :approved_by, class_name: "User", optional: true

  attr_readonly :school_id, :cohort_id, :revision, :activation_version, :approval_seq, :epoch_first_approval_seq

  scope :active, -> { where(superseded_at: nil) }

  def current_activation?(version)
    superseded_at.nil? && activation_version == version
  end
end
