module CohortEmails
  class EffectiveDateObserver
    # B1 passes the IDs whose effective first or last teaching slots actually
    # changed, in its School → Cohort transaction. An exception rolls back
    # both the teaching changes and the mail review transitions.
    def self.call(cohort:, changed_module_ids:)
      return if changed_module_ids.empty?

      configuration = CohortEmailConfiguration.find_by(school_id: cohort.school_id, cohort_id: cohort.id)
      return unless configuration
      changed_module_ids = changed_module_ids.to_set
      affected = configuration.phase_bindings.filter_map do |key, phase|
        key if %w[start_anchor end_anchor].any? { |anchor| changed_module_ids.include?(phase.dig(anchor, "module_id")) }
      end
      return if affected.empty?

      CohortLifecycleHandler.new(cohort).review! do |occurrence|
        entry = occurrence.message_snapshot
        rules = entry.fetch("rules", {})
        keys = %w[trigger validity].filter_map { |kind| rules.dig(kind, "phase_key") }
        template = occurrence.template_version
        if template
          fields = [ template.subject, template.body, *Array(rules["variants"]).flat_map { |variant| variant.values_at("subject", "body") } ]
            .compact.flat_map { |text| text.scan(TemplateValidator::MERGE_FIELD).flatten }
          keys.concat(fields.filter_map { |field| field.split(".")[1] if field.match?(MergeFieldCatalog::PHASE_FIELDS) })
          keys.concat(configuration.field_alias_bindings.values_at(*fields).compact)
        end
        keys.intersect?(affected)
      end
    end
  end
end
