module CohortEmails
  class TimelineDates
    FIXED = %w[date_offset previous_weekday next_weekday phase_weekday].freeze

    def self.fixed_planning_at(target)
      Time.utc(target.year, target.month, target.day) - 14.hours
    end

    def self.phase_dependency(rule)
      return unless rule && rule["phase_key"]

      boundary = case rule["kind"]
      when "phase_weekday", "phase_week_end" then "start_anchor"
      when "date_offset", "previous_weekday", "next_weekday" then PhaseBindingValidator::PHASE_ANCHORS[rule["anchor"]]
      end
      [ rule["phase_key"], boundary ] if boundary
    end

    def initialize(cohort, phases)
      @cohort = cohort
      @phases = phases
    end

    def resolve(rule)
      case rule["kind"]
      when "date_offset"
        anchor(rule)&.+(rule.fetch("offset_days"))
      when "previous_weekday", "next_weekday"
        relative_weekday(rule)
      when "phase_weekday", "phase_week_end"
        week_start = @phases.dig(rule["phase_key"], :start_date)&.+(7 * (rule.fetch("week") - 1))
        return unless week_start

        week_start + (rule["kind"] == "phase_week_end" ? 6 : (weekday(rule) - week_start.cwday) % 7)
      end
    end

    private

    def relative_weekday(rule)
      date = anchor(rule)
      return unless date

      direction = rule["kind"] == "previous_weekday" ? -1 : 1
      days = ((weekday(rule) - date.cwday) * direction) % 7
      date + direction * (days.zero? ? 7 : days)
    end

    def weekday(rule) = TemplateRules::WEEKDAYS.index(rule.fetch("weekday")) + 1

    def anchor(rule)
      case rule["anchor"]
      when "cohort_start" then @cohort.start_date
      when "cohort_end" then @cohort.end_date
      when "phase_start" then @phases.dig(rule["phase_key"], :start_date)
      when "phase_end" then @phases.dig(rule["phase_key"], :end_date)
      end
    end
  end
end
