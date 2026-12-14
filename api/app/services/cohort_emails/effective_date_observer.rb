module CohortEmails
  class EffectiveDateObserver
    # B1 passes the module boundaries (`[module_id, "module_start" | "module_end"]`)
    # whose effective first or last teaching slots actually changed, in its
    # School → Cohort transaction. Direct callers may still pass `changed_module_ids:`
    # to invalidate both boundaries. An exception rolls back both the teaching
    # changes and the mail review transitions.
    def self.call(cohort:, changed_module_ids: [], changed_module_boundaries: nil, school: nil, setting: nil, context: SchoolContext.current, now: Time.current,
      locked_users: nil, locked_memberships: nil, locked_user_ids: nil)
      return if changed_module_boundaries.nil? ? changed_module_ids.empty? : changed_module_boundaries.empty?
      return unless CohortEmailConfiguration.table_exists? && CohortEmailOccurrence.table_exists?

      setting ||= SchoolSetting.for_school_id(cohort.school_id)
      return unless setting

      school ||= School.find(cohort.school_id)
      configuration = CohortEmailConfiguration.find_by(school_id: cohort.school_id, cohort_id: cohort.id)
      inputs = ApprovedInputs.new(cohort, school:, setting:, configuration:, context:, now:)
      affected = inputs.phase_validator.affected_date_boundaries(changed_module_ids, changed_module_boundaries:)
      return if affected.empty?

      phase_result = inputs.resolve_phases
      affected = expand_contradictory_boundaries(affected, phase_result:, phase_validator: inputs.phase_validator)
      after_dates = TimelineDates.new(cohort, phase_result.fetch(:resolved_phases))

      unmaterialized_attention = hold_affected_revision_entries!(
        cohort: cohort,
        inputs: inputs,
        affected: affected,
        after_dates: after_dates,
        now: now
      )

      CohortLifecycleHandler.new(cohort, now:, locked_users:, locked_memberships:, locked_user_ids:).review! do |occurrence|
        snapshot_affected?(occurrence.message_snapshot, occurrence.template_version, inputs, affected)
      end

      record_unmaterialized_attention!(cohort:, items: unmaterialized_attention)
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

    def self.snapshot_affected?(snapshot, template, inputs, affected)
      rules = snapshot.is_a?(Hash) ? snapshot.fetch("rules", {}) : {}
      return false unless rules.is_a?(Hash)

      timing_changed = rules.values_at("trigger", "validity").any? do |rule|
        affected.include?(TimelineDates.phase_dependency(rule))
      end
      timing_changed || (template && inputs.field_names(template, rules).any? do |field|
        field_affected?(inputs.field_phase(field), field, affected)
      end)
    end

    # Locks/updates L9 (revision, expected already locked by caller) and inserts L10
    # (review_required occurrences) for affected/non-equivalent entries that have not
    # yet materialized. Call before CohortLifecycleHandler#review! (L10 -> L11 -> L12).
    def self.hold_unmaterialized_entries!(cohort:, revision:, entries:, after_dates:, now:)
      return [] if revision.nil? || entries.empty?

      fixed_entries = entries.select { |entry| fixed_entry?(entry) }
      event_entries = entries.select { |entry| event_entry?(entry) }

      existing_fixed_keys = if fixed_entries.any?
        identities = fixed_entries.map { |entry| [ entry.fetch("template_key"), "entry:#{entry.fetch('sequence_entry_key')}" ] }
        CohortEmailOccurrence.where(school_id: cohort.school_id, cohort_id: cohort.id)
          .where([ :template_key, :occurrence_key ] => identities)
          .pluck(:template_key, :occurrence_key).to_set
      else
        Set.new
      end

      open_event_keys = if event_entries.any?
        CohortEmailOccurrence.where(
          school_id: cohort.school_id,
          cohort_id: cohort.id,
          source_kind: "event_trigger",
          state: CohortLifecycleHandler::OPEN_STATES,
          sequence_entry_key: event_entries.map { |entry| entry.fetch("sequence_entry_key") }
        ).distinct.pluck(:sequence_entry_key).to_set
      else
        Set.new
      end

      held_entry_keys = Set.new
      unmaterialized_fixed = []
      attention_items = []

      fixed_entries.each do |entry|
        occurrence_key = "entry:#{entry.fetch('sequence_entry_key')}"
        next if existing_fixed_keys.include?([ entry.fetch("template_key"), occurrence_key ])

        policy = EnrollmentPolicy.new(entry, cohort:, now:)
        old_cutoff_at = policy.cutoff_at
        new_cutoff_at = resolved_cutoff_at(entry, cohort:, dates: after_dates)
        expires_at = [ old_cutoff_at, new_cutoff_at ].compact.max
        next if expires_at && expires_at <= now

        held_entry_keys.add(entry.fetch("sequence_entry_key"))
        unmaterialized_fixed << [ entry, policy, expires_at ]
      end

      event_entries.each do |entry|
        policy = EnrollmentPolicy.new(entry, cohort:, now:)
        old_cutoff_at = policy.cutoff_at
        new_cutoff_at = resolved_cutoff_at(entry, cohort:, dates: after_dates)
        expires_at = [ old_cutoff_at, new_cutoff_at ].compact.max
        next if expires_at && expires_at <= now

        key = entry.fetch("sequence_entry_key")
        held_entry_keys.add(key)
        if !open_event_keys.include?(key) && required_entry?(entry)
          attention_items << {
            dedupe_key: "reapproval_required:entry:#{key}",
            schedule_revision_id: revision.id,
            occurrence_id: nil
          }
        end
      end

      if held_entry_keys.any?
        revision_changed = false
        updated_entries = revision.schedule_snapshot.fetch("entries", []).map do |entry|
          if held_entry_keys.include?(entry["sequence_entry_key"]) && !entry["review_required"]
            revision_changed = true
            entry.merge("review_required" => true)
          else
            entry
          end
        end
        if revision_changed
          revision.update_columns(
            schedule_snapshot: revision.schedule_snapshot.merge("entries" => updated_entries),
            updated_at: now
          )
        end
      end

      unmaterialized_fixed.each do |entry, policy, expires_at|
        occurrence = CohortEmailOccurrence.create_or_find_intent!(
          school_id: cohort.school_id,
          cohort_id: cohort.id,
          template_key: entry.fetch("template_key"),
          occurrence_key: "entry:#{entry.fetch('sequence_entry_key')}",
          schedule_revision_id: revision.id,
          template_version_id: entry.fetch("template_version_id"),
          sequence_entry_key: entry.fetch("sequence_entry_key"),
          source_kind: "fixed_schedule",
          source_key: entry.fetch("sequence_entry_key"),
          activation_version: revision.activation_version,
          anchor_date: policy.target,
          scheduled_at: TimelineDates.fixed_planning_at(policy.target),
          expires_at: expires_at,
          message_snapshot: entry,
          state: "review_required"
        )
        if required_entry?(entry)
          attention_items << {
            dedupe_key: "reapproval_required:occurrence:#{occurrence.id}",
            schedule_revision_id: revision.id,
            occurrence_id: occurrence.id
          }
        end
      end

      attention_items
    end

    def self.record_unmaterialized_attention!(cohort:, items:)
      occurrence_ids = items.filter_map { |item| item[:occurrence_id] }
      private_ids = if occurrence_ids.any?
        AttentionManager.private_only_occurrences(cohort.school_id).where(id: occurrence_ids).ids.to_set
      else
        Set.new
      end

      items.each do |item|
        next if item[:occurrence_id] && private_ids.include?(item[:occurrence_id])

        CohortEmailAttentionItem.create_or_find_open!(
          cohort: cohort,
          dedupe_key: item.fetch(:dedupe_key),
          reason_code: "reapproval_required",
          schedule_revision_id: item.fetch(:schedule_revision_id),
          occurrence_id: item[:occurrence_id],
          cohort_locked: true
        )
      end
    end

    def self.required_entry?(entry)
      rules = entry.is_a?(Hash) ? entry["rules"] || {} : {}
      rules["category"] == "required_logistics" ||
        Array(rules["variants"]).any? { |variant| variant["enabled"] && variant["category"] == "required_logistics" }
    end

    class << self
      private

      def expand_contradictory_boundaries(affected, phase_result:, phase_validator:)
        contradictory_phases = phase_result.fetch(:validation_errors).filter_map do |issue|
          issue[:path][/\Aphase_bindings\.([^.]+)\./, 1] if issue[:code] == "contradictory_dates"
        end.uniq
        return affected if contradictory_phases.empty?

        expanded = affected.dup
        contradictory_phases.each do |phase_key|
          next unless expanded.any? { |key, _boundary| key == phase_key }

          expanded.add([ phase_key, "start_anchor" ])
          expanded.add([ phase_key, "end_anchor" ])
        end
        phase_validator.propagate_affected_boundaries(expanded)
      end

      def hold_affected_revision_entries!(cohort:, inputs:, affected:, after_dates:, now:)
        return [] unless CohortEmailScheduleRevision.table_exists?

        revision = CohortEmailScheduleRevision.active
          .where(school_id: cohort.school_id, cohort_id: cohort.id)
          .order(:id).lock("FOR NO KEY UPDATE").first
        return [] unless revision

        entries = revision.schedule_snapshot.fetch("entries", [])
        return [] if entries.empty?

        template_ids = entries.filter_map { |entry| entry["template_version_id"] }.uniq
        templates = if template_ids.any?
          CohortEmailTemplateVersion.where(school_id: cohort.school_id, id: template_ids).index_by(&:id)
        else
          {}
        end
        affected_entries = entries.select do |entry|
          snapshot_affected?(entry, templates[entry["template_version_id"]], inputs, affected)
        end
        return [] if affected_entries.empty?

        hold_unmaterialized_entries!(cohort:, revision:, entries: affected_entries, after_dates:, now:)
      end

      def fixed_entry?(entry)
        entry.is_a?(Hash) && entry["target_date"].present? &&
          TimelineDates::FIXED.include?(entry.dig("rules", "trigger", "kind"))
      end

      def event_entry?(entry)
        entry.is_a?(Hash) && %w[first_enrollment personal_start].include?(entry.dig("rules", "trigger", "kind"))
      end

      def resolved_cutoff_at(entry, cohort:, dates:)
        validity = entry.dig("rules", "validity")
        return nil unless validity

        cutoff_date = dates.resolve(validity)
        return nil unless cutoff_date

        window = WindowCalculator.new(
          school_zone: entry.fetch("school_time_zone"),
          window: entry.fetch("send_window"),
          quiet_window: cohort.quiet_window
        )
        window.school_cutoff(cutoff_date)
      end
    end
  end
end
