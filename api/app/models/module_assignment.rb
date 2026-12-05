class ModuleAssignment < ApplicationRecord
  include TeachingSpineOwnership
  teaching_spine_parent :enrollment

  before_update :preserve_missing_paused_libraries

  def preserve_missing_paused_libraries
    return unless will_save_change_to_unlocked? || will_save_change_to_unlock_date_override?

    Enrollment.capture_missing_paused_libraries!(Enrollment.where(id: enrollment_id))
  end

  belongs_to :enrollment
  belongs_to :curriculum_module, foreign_key: :module_id

  validates :module_id, uniqueness: { scope: :enrollment_id }

  before_save :record_availability_change

  def record_availability_change
    if new_record?
      self.availability_changed_at = Time.current
    elsif will_save_change_to_unlocked? || will_save_change_to_unlock_date_override?
      previous = dup
      previous.assign_attributes(unlocked: unlocked_in_database, unlock_date_override: unlock_date_override_in_database)
      # A date edit can release a later lesson even when the module is already open.
      dates = [ LearningCalendar.today(school_id: enrollment[:school_id]), enrollment.read_cutoff_date ].compact.uniq
      release_dates = CohortLearningDateLookup.releases_for_cohort(enrollment.cohort)
      newly_available = dates.any? do |date|
        (accessible?(on: date) && !previous.accessible?(on: date)) || curriculum_module.lessons.any? do |lesson|
          lesson.available?(enrollment.cohort, self, on: date, release_dates: release_dates) && !lesson.available?(enrollment.cohort, previous, on: date, release_dates: release_dates)
        end
      end
      self.availability_changed_at = newly_available ? Time.current : (availability_changed_at || updated_at_in_database)
    end
  end

  def effective_start_date(cohort = nil)
    return unlock_date_override if unlock_date_override.present?

    cohort ||= enrollment.cohort
    # A guided personal-pace cohort opens the module on the learner's own start.
    return enrollment.personal_start_on(cohort) if cohort.personal_release?

    curriculum_module.start_date_for(cohort)
  end

  # True if the module is accessible right now — either force-unlocked
  # or the date-based override has been reached.
  def accessible?(cohort = nil, on: nil)
    cohort ||= enrollment.cohort
    return true if cohort.self_paced?
    return true if unlocked?

    start_date = effective_start_date(cohort)
    on ||= LearningCalendar.today(school_id: cohort[:school_id])
    start_date.present? && on >= start_date
  end

  def available_for?(cohort, on: LearningCalendar.today(school_id: cohort[:school_id]), release_dates: nil)
    return accessible?(cohort, on: on) if curriculum_module.lessons.empty?

    release_dates ||= CohortLearningDateLookup.releases_for_cohort(cohort)
    curriculum_module.lessons.any? { |lesson| lesson.available?(cohort, self, on: on, release_dates: release_dates) }
  end

  def next_unlock_date(cohort, release_dates: nil)
    return nil if curriculum_module.lessons.empty?

    release_dates ||= CohortLearningDateLookup.releases_for_cohort(cohort)
    curriculum_module.lessons.map { |lesson| lesson.unlock_date(cohort, self, release_dates: release_dates) }.min
  end
end
