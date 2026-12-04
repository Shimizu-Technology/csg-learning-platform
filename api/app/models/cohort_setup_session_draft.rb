class CohortSetupSessionDraft < ApplicationRecord
  belongs_to :school
  belongs_to :cohort
  belongs_to :created_by, class_name: "User"
  belongs_to :activated_event, class_name: "OfficeHour", optional: true

  attr_readonly :school_id, :cohort_id

  validate :activated_event_matches_draft

  private

  def activated_event_matches_draft
    return unless activated_event
    return if activated_event.school_id == school_id && activated_event.cohort_id == cohort_id && activated_event.event_kind == event_kind

    errors.add(:activated_event, "must belong to this cohort and match the draft's session type")
  end
end
