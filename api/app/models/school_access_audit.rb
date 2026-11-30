class SchoolAccessAudit < ApplicationRecord
  belongs_to :actor, class_name: "User"
  belongs_to :school
  belongs_to :cohort

  before_create :store_source_references
  validate :cohort_belongs_to_school, on: :create

  def readonly? = persisted?

  private

  def store_source_references
    self.actor_reference_id = actor_id
    self.cohort_reference_id = cohort_id
  end

  def cohort_belongs_to_school
    return if cohort&.school_id == school_id

    errors.add(:cohort, "must belong to the audited school")
  end
end
