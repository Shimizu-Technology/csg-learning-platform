module CohortEmails
  class TemplateRules
    CATEGORIES = %w[required_logistics optional].freeze
    TRIGGERS = %w[manual first_enrollment date_offset previous_weekday next_weekday phase_weekday personal_start certificate_issued].freeze
    ANCHORS = %w[cohort_start cohort_end phase_start phase_end].freeze
    WEEKDAYS = %w[monday tuesday wednesday thursday friday saturday sunday].freeze
    PROGRESS_FILTERS = %w[not_started started below_threshold].freeze
    VARIANT_FILTERS = %w[not_started started].freeze
    DEFAULTS = {
      "trigger" => { "kind" => "manual" }.freeze,
      "signer_role_key" => "school", "category" => "required_logistics", "variants" => [].freeze,
      "audience" => { "students" => true, "staff" => false, "include_pending_students" => false }.freeze,
      "progress_scope" => { "kind" => "cohort" }.freeze,
      "late_joiner_policy" => "skip", "validity" => { "kind" => "first_eligible_day" }.freeze,
      "fields" => {}.freeze, "recipient_local_send_window" => true
    }.freeze

    def self.normalize(rules)
      rules.is_a?(Hash) ? DEFAULTS.merge(rules) : rules
    end

    def initialize(rules)
      @rules = rules
    end

    def errors
      return [ "must be an object with supported template settings" ] unless object?(@rules, DEFAULTS.keys)

      errors = []
      errors << "trigger is invalid" unless trigger?(@rules["trigger"])
      errors << "sender role needs a stable key" unless key?(@rules["signer_role_key"])
      errors << "category is invalid" unless CATEGORIES.include?(@rules["category"])
      errors << "variants must use distinct keys and progress conditions, with valid subject and body" unless variants?(@rules["variants"])
      errors << "audience is invalid" unless audience?(@rules["audience"])
      errors << "progress scope is invalid" unless progress_scope?(@rules["progress_scope"])
      errors << "late-joiner policy is invalid" unless %w[skip catch_up].include?(@rules["late_joiner_policy"])
      errors << "validity is invalid" unless validity?(@rules["validity"])
      errors << "fallbacks must map field names to plain text" unless fields?(@rules["fields"])
      errors << "recipient-local send window must be on or off" unless boolean?(@rules["recipient_local_send_window"])
      errors
    end

    private

    def object?(value, keys)
      value.is_a?(Hash) && (value.keys - keys).empty?
    end

    def key?(value)
      value.is_a?(String) && CohortEmailTemplateVersion::KEY_FORMAT.match?(value)
    end

    def boolean?(value) = value == true || value == false
    def integer?(value, range) = value.is_a?(Integer) && range.cover?(value)

    def trigger?(value)
      return false unless value.is_a?(Hash) && TRIGGERS.include?(value["kind"])

      case value["kind"]
      when "date_offset", "previous_weekday", "next_weekday"
        relative_date?(value)
      when "phase_weekday"
        object?(value, %w[kind phase_key week weekday]) && key?(value["phase_key"]) &&
          integer?(value["week"], 1..520) && WEEKDAYS.include?(value["weekday"])
      when "personal_start"
        object?(value, %w[kind event offset_days]) && %w[purchase_fulfillment first_course_open].include?(value["event"]) &&
          integer?(value["offset_days"], 0..3650)
      else
        value.keys == [ "kind" ]
      end
    end

    def relative_date?(value)
      date_key = value["kind"] == "date_offset" ? "offset_days" : "weekday"
      return false unless object?(value, [ "kind", "anchor", "phase_key", date_key ]) && ANCHORS.include?(value["anchor"])
      return false if value["anchor"].start_with?("phase_") ? !key?(value["phase_key"]) : value.key?("phase_key")

      date_key == "weekday" ? WEEKDAYS.include?(value[date_key]) : integer?(value[date_key], -3650..3650)
    end

    def validity?(value)
      return false unless value.is_a?(Hash)

      case value["kind"]
      when "first_eligible_day"
        value.keys == [ "kind" ]
      when "date_offset"
        relative_date?(value)
      when "phase_week_end"
        object?(value, %w[kind phase_key week]) && key?(value["phase_key"]) && integer?(value["week"], 1..520)
      else
        false
      end
    end

    def progress_scope?(value)
      return false unless object?(value, %w[kind phase_key])

      value["kind"] == "phase" ? key?(value["phase_key"]) : value == { "kind" => "cohort" }
    end

    def audience?(value)
      return false unless object?(value, %w[students staff include_pending_students progress_filter threshold_percent])
      return false unless %w[students staff include_pending_students].all? { |key| boolean?(value[key]) }

      filter = value["progress_filter"]
      return false unless filter.nil? || PROGRESS_FILTERS.include?(filter)
      return integer?(value["threshold_percent"], 1..100) if filter == "below_threshold"

      !value.key?("threshold_percent")
    end

    def variants?(values)
      return false unless values.is_a?(Array) && values.length <= VARIANT_FILTERS.length
      return false unless values.all? { |value| variant?(value) }

      values.pluck("key").uniq.size == values.size && values.pluck("progress_filter").uniq.size == values.size
    end

    def variant?(value)
      return false unless object?(value, %w[key progress_filter enabled category subject body]) && key?(value["key"]) &&
        VARIANT_FILTERS.include?(value["progress_filter"]) && boolean?(value["enabled"]) && CATEGORIES.include?(value["category"])

      return value.values_at("subject", "body").all?(String) unless value["enabled"]

      text?(value["subject"], 300, CohortEmailTemplateVersion::SUBJECT_CONTROL) &&
        text?(value["body"], 40_000, CohortEmailTemplateVersion::BODY_CONTROL)
    end

    def fields?(values)
      values.is_a?(Hash) && values.size <= 100 && values.all? do |key, fallback|
        key.match?(/\A[a-z0-9_.-]{1,100}\z/) && text?(fallback, 2_000, CohortEmailTemplateVersion::SUBJECT_CONTROL)
      end
    end

    def text?(value, length, controls)
      value.is_a?(String) && value.present? && value.length <= length && !value.match?(controls)
    end
  end
end
