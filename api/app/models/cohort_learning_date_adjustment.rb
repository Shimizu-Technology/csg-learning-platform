class CohortLearningDateAdjustment < ApplicationRecord
  SLOT_KEY_PATTERN = /\Amodule:(\d+):slot:(\d+)\z/
  LESSON_KEY_PATTERN = /\Alesson:(\d+)\z/
  WEEK_CLOSE_KEY_PATTERN = /\Amodule:(\d+):week:(\d+):close\z/
  CAUSE_KEYS = %w[skip_date_id date effect_at].freeze
  ISO_DATE_PATTERN = /\A\d{4}-\d{2}-\d{2}\z/

  attr_readonly :school_id, :cohort_id

  belongs_to :school
  belongs_to :cohort

  before_validation :normalize_causes

  validates :school_id, :cohort_id, :schedule_item_key, :nominal_value, :effective_value, presence: true
  validates :schedule_item_key, length: { maximum: 128 }, uniqueness: { scope: :cohort_id }
  validates :nominal_value, :effective_value, length: { maximum: 64 }
  validate :cohort_belongs_to_same_school
  validate :schedule_item_key_format
  validate :value_formats_match_key
  validate :causes_are_valid_entries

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

  def self.cause_in_effect?(entry, at:)
    return false unless entry.is_a?(Hash)

    raw = entry["effect_at"] || entry[:effect_at]
    return false if raw.blank?

    Time.iso8601(raw.to_s).utc <= at.utc
  rescue ArgumentError
    false
  end

  def self.canonicalize_causes(raw_causes)
    by_id = {}
    pending = []

    Array(raw_causes).each do |raw|
      next unless raw.is_a?(Hash)

      entry = raw.stringify_keys
      effect_at = Time.iso8601(entry.fetch("effect_at").to_s).utc.change(usec: 0).iso8601
      normalized = {
        "skip_date_id" => entry["skip_date_id"],
        "date" => entry.fetch("date").to_s,
        "effect_at" => effect_at
      }

      if normalized["skip_date_id"].nil?
        pending << normalized
      else
        id = normalized["skip_date_id"].to_i
        normalized["skip_date_id"] = id
        existing = by_id[id]
        if existing.nil? || Time.iso8601(effect_at).utc < Time.iso8601(existing["effect_at"]).utc
          by_id[id] = normalized
        end
      end
    end

    (by_id.values + pending).sort_by do |entry|
      [
        entry["skip_date_id"].nil? ? 1 : 0,
        entry["skip_date_id"] || 0,
        entry["date"],
        entry["effect_at"]
      ]
    end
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

  def normalize_causes
    return unless causes.is_a?(Array)
    return unless causes.all? { |entry| valid_cause_entry?(entry) }

    self.causes = self.class.canonicalize_causes(causes)
  end

  def causes_are_valid_entries
    if !causes.is_a?(Array) || !causes.all? { |entry| valid_cause_entry?(entry) }
      errors.add(:causes, "must be an array of {skip_date_id, date, effect_at} entries")
    end
  end

  def valid_cause_entry?(raw)
    return false unless raw.is_a?(Hash)

    entry = raw.stringify_keys
    return false unless entry.keys.sort == CAUSE_KEYS.sort

    skip_date_id = entry["skip_date_id"]
    return false unless skip_date_id.is_a?(Integer) && skip_date_id.positive?

    date = entry["date"]
    return false unless date.is_a?(String) && ISO_DATE_PATTERN.match?(date)

    Date.iso8601(date)

    effect_at = entry["effect_at"]
    return false unless effect_at.is_a?(String) && Iso8601TimeInput.explicit_offset?(effect_at)

    Time.iso8601(effect_at)
    true
  rescue ArgumentError
    false
  end
end
