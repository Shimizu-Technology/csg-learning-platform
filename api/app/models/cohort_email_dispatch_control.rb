class CohortEmailDispatchControl < ApplicationRecord
  belongs_to :school
  belongs_to :cohort
  belongs_to :paused_by, class_name: "User", optional: true

  validate :validate_scope

  def self.find_or_create_for_cohort!(cohort)
    cohort.with_lock("FOR NO KEY UPDATE") do
      find_or_create_by!(school_id: cohort.school_id, cohort_id: cohort.id)
    end
  end

  private

  def validate_scope
    errors.add(:cohort, "must belong to the school") if cohort && cohort.school_id != school_id
  end
end
