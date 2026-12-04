class CohortLearningDateAdjustment < ApplicationRecord
  SLOT_KEY_PATTERN = /\Amodule:(\d+):slot:(\d+)\z/
  LESSON_KEY_PATTERN = /\Alesson:(\d+)\z/
  WEEK_CLOSE_KEY_PATTERN = /\Amodule:(\d+):week:(\d+):close\z/

  attr_readonly :school_id, :cohort_id

  belongs_to :school
  belongs_to :cohort

  before_validation :normalize_caused_by_skip_dates

  validates :school_id, :cohort_id, :schedule_item_key, :nominal_value, :effective_value, presence: true
  validates :schedule_item_key, length: { maximum: 128 }, uniqueness: { scope: :cohort_id }
  validates :nominal_value, :effective_value, length: { maximum: 64 }
  validate :cohort_belongs_to_same_school
  validate :schedule_item_key_format
  validate :value_formats_match_key
  validate :caused_by_skip_dates_are_valid_dates

  scope :for_school, ->(school_id) { where(school_id: school_id) }
  scope :for_cohort, ->(cohort_id) { where(cohort_id: cohort_id) }
  scope :frozen_rows, -> { where.not(frozen_at: nil) }

  def self.module_slot_key(module_id, release_day)
    "module:#{module_id}:slot:#{release_day}"
  end

  def self.lesson_key(lesson_id)
    "lesson:#{lesson_id}"
  end

  def self.week_close_key(module_id, week_number)
    "module:#{module_id}:week:#{week_number}:close"
  end

  def self.parse_key(key)
    case key.to_s
    when SLOT_KEY_PATTERN
      { kind: :module_slot, module_id: Regexp.last_match(1).to_i, release_day: Regexp.last_match(2).to_i }
    when LESSON_KEY_PATTERN
      { kind: :lesson, lesson_id: Regexp.last_match(1).to_i }
    when WEEK_CLOSE_KEY_PATTERN
      { kind: :week_close, module_id: Regexp.last_match(1).to_i, week_number: Regexp.last_match(2).to_i }
    end
  end

  def parsed_key
    self.class.parse_key(schedule_item_key)
  end

  def frozen?
    frozen_at.present?
  end

  def effective_date
    return nil if parsed_key&.dig(:kind) == :week_close

    Date.iso8601(effective_value)
  end

  def nominal_date
    return nil if parsed_key&.dig(:kind) == :week_close

    Date.iso8601(nominal_value)
  end

  def effective_time
    return nil unless parsed_key&.dig(:kind) == :week_close

    Time.iso8601(effective_value).utc
  end

  def nominal_time
    return nil unless parsed_key&.dig(:kind) == :week_close

    Time.iso8601(nominal_value).utc
  end

  private

  def cohort_belongs_to_same_school
    return if cohort_id.blank? || cohort.blank?
    return if cohort.school_id == school_id

    errors.add(:cohort_id, "must belong to the same school")
  end

  def schedule_item_key_format
    return if schedule_item_key.blank?
    return if parsed_key.present?

    errors.add(:schedule_item_key, "must be a module slot, lesson, or weekly close key")
  end

  def value_formats_match_key
    parsed = parsed_key
    return unless parsed

    %i[nominal_value effective_value].each do |attr|
      raw = public_send(attr)
      next if raw.blank?

      if parsed[:kind] == :week_close
        unless Iso8601TimeInput.explicit_offset?(raw)
          errors.add(attr, "must be an ISO-8601 timestamp with UTC offset")
          next
        end
        Time.iso8601(raw)
      else
        Date.iso8601(raw)
      end
    rescue ArgumentError
      errors.add(attr, parsed[:kind] == :week_close ? "must be a valid ISO-8601 timestamp" : "must be a valid ISO-8601 date")
    end
  end

  def normalize_caused_by_skip_dates
    return unless caused_by_skip_dates.is_a?(Array)
    return if caused_by_skip_dates.any? { |value| !value.is_a?(Date) }

    self.caused_by_skip_dates = caused_by_skip_dates.uniq.sort
  end

  def caused_by_skip_dates_are_valid_dates
    if caused_by_skip_dates.nil? || !caused_by_skip_dates.is_a?(Array) || caused_by_skip_dates.any? { |value| !value.is_a?(Date) }
      errors.add(:caused_by_skip_dates, "must be an array of valid dates")
    end
  end
end
