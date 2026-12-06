module CohortEmails
  class EffectiveDateObserver
    # B1 passes the module boundaries (`[module_id, "module_start" | "module_end"]`)
    # whose effective first or last teaching slots actually changed, in its
    # School → Cohort transaction. Direct callers may still pass `changed_module_ids:`
    # to invalidate both boundaries. An exception rolls back both the teaching
    # changes and the mail review transitions.
    def self.call(cohort:, changed_module_ids: [], changed_module_boundaries: nil, school: nil, setting: nil, context: SchoolContext.current, now: Time.current)
      return if changed_module_boundaries.nil? ? changed_module_ids.empty? : changed_module_boundaries.empty?
      return unless CohortEmailConfiguration.table_exists? && CohortEmailOccurrence.table_exists?

      setting ||= SchoolSetting.for_school_id(cohort.school_id)
      return unless setting

      school ||= School.find(cohort.school_id)
      configuration = CohortEmailConfiguration.find_by(school_id: cohort.school_id, cohort_id: cohort.id)
      inputs = ApprovedInputs.new(cohort, school:, setting:, configuration:, context:, now:)
      affected = inputs.phase_validator.affected_date_boundaries(changed_module_ids, changed_module_boundaries:)
      return if affected.empty?

      CohortLifecycleHandler.new(cohort, now:).review! do |occurrence|
        rules = occurrence.message_snapshot.fetch("rules", {})
        timing_changed = rules.values_at("trigger", "validity").any? do |rule|
          affected.include?(TimelineDates.phase_dependency(rule))
        end
        template = occurrence.template_version
        timing_changed || (template && inputs.field_names(template, rules).any? do |field|
          field_affected?(inputs.field_phase(field), field, affected)
        end)
      end
    end

    def self.field_affected?(phase, field, affected)
      return false unless phase

      case field
      when "live_start_date", /\.start_date\z/
        affected.include?([ phase, "start_anchor" ])
      when /\.end_date\z/
        affected.include?([ phase, "end_anchor" ])
      else
        # Session links still attest to both dates on their bound phase.
        affected.any? { |key, _boundary| key == phase }
      end
    end
  end
end
