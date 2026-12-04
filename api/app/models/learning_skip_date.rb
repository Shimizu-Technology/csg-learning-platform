class LearningSkipDate < ApplicationRecord
  attr_readonly :school_id

  belongs_to :school
  belongs_to :cohort, optional: true
  belongs_to :created_by, class_name: "User", optional: true

  normalizes :label, with: ->(value) { value.to_s.strip.presence }

  validates :school_id, presence: true
  validates :skip_on, presence: true
  validates :label, length: { maximum: 120 }, allow_nil: true
  validate :cohort_belongs_to_same_school
  validate :unique_for_scope

  scope :for_school, ->(school_id) { where(school_id: school_id) }
  scope :school_wide, -> { where(cohort_id: nil) }
  scope :for_cohort, ->(cohort_id) { where(cohort_id: cohort_id) }
  scope :ordered, -> { order(:skip_on, Arel.sql("cohort_id NULLS FIRST"), :id) }

  def school_wide?
    cohort_id.nil?
  end

  def scope_kind
    school_wide? ? "school" : "cohort"
  end

  private

  def cohort_belongs_to_same_school
    return if cohort_id.blank? || cohort.blank?
    return if cohort.school_id == school_id

    errors.add(:cohort_id, "must belong to the same school")
  end

  def unique_for_scope
    return if school_id.blank? || skip_on.blank?

    scope = self.class.where(school_id: school_id, cohort_id: cohort_id, skip_on: skip_on)
    scope = scope.where.not(id: id) if persisted?
    return unless scope.exists?

    errors.add(:skip_on, "is already scheduled for this #{scope_kind}")
  end
end
