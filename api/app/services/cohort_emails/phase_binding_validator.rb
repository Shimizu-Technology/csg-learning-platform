module CohortEmails
  class PhaseBindingValidator
    COHORT_ANCHORS = %w[cohort_start cohort_end].freeze
    MODULE_ANCHORS = %w[module_start module_end].freeze
    PHASE_FIELDS = %w[label start_anchor end_anchor session_office_hour_id progress_module_ids].freeze
    BOUNDARIES = %w[start_anchor end_anchor].freeze

    PHASE_ANCHORS = { "phase_start" => "start_anchor", "phase_end" => "end_anchor" }.freeze

    def self.referenced_phase_fields(entries, required_only: false)
      Array(entries).flat_map do |entry|
        template = entry[:template]
        next [] unless template

        rules = entry.fetch(:rules) { template.rules } || {}
        overrides = entry[:variant_overrides] || {}
        variants = rules.fetch("variants", []).select { |variant| overrides.fetch(variant["key"], variant["enabled"]) }
        texts = [ template.subject, template.body ] + variants.flat_map { |variant| variant.values_at("subject", "body") }
        fallbacks = rules["fields"].is_a?(Hash) ? rules["fields"] : {}
        texts.flat_map { |text| text.to_s.scan(TemplateValidator::MERGE_FIELD).flatten }.select do |field|
          next false unless SchoolDefaults::PHASE_ALIASES.include?(field) || MergeFieldCatalog::PHASE_FIELDS.match?(field)

          !required_only || fallbacks[field].blank?
        end
      end.uniq
    end

    def self.rule_phase_selection(rule)
      return unless rule.is_a?(Hash) && rule["phase_key"].present?

      field = case rule["kind"]
      when "phase" then "progress_module_ids"
      when "phase_weekday", "phase_week_end" then "start_anchor"
      else rule["anchor"] == "phase_end" ? "end_anchor" : "start_anchor"
      end
      [ rule["phase_key"], field ]
    end

    def self.field_phase_selection(field, aliases = {})
      case field
      when "live_class_link" then [ aliases[field], "session_office_hour_id" ]
      when "live_start_date" then [ aliases[field], "start_anchor" ]
      else
        _, key, target = field.split(".")
        [ key, { "start_date" => "start_anchor", "end_date" => "end_anchor", "session_link" => "session_office_hour_id" }.fetch(target) ]
      end
    end

    def self.consumed_phase_selections(bindings, entries:, aliases: {}, required_only: true)
      consumed = Set.new
      Array(entries).each do |entry|
        template = entry[:template]
        next unless template

        rules = entry.fetch(:rules) { template.rules } || {}
        [ rules["trigger"], rules["validity"], rules["progress_scope"] ].each do |rule|
          selection = rule_phase_selection(rule)
          consumed << selection if selection
        end
      end

      referenced_phase_fields(entries, required_only:).each do |field|
        key, target_field = field_phase_selection(field, aliases)
        consumed << [ key, target_field ] if key.present?
      end

      if bindings.is_a?(Hash) && bindings.any?
        loop do
          before = consumed.size
          consumed.to_a.each do |key, field|
            next unless BOUNDARIES.include?(field)

            reference = offset_reference(bindings.dig(key, field))
            consumed << reference if reference && reference.first.present?
          end
          break if consumed.size == before
        end
      end

      consumed
    end

    def self.offset_reference(anchor)
      return unless anchor.is_a?(Hash) && anchor["kind"] == "offset" && anchor["days"]

      boundary = PHASE_ANCHORS[anchor["relative_to"]]
      [ anchor["phase_key"], boundary ] if boundary
    end

    def self.referenced_module_ids(bindings)
      return [] unless bindings.is_a?(Hash)

      bindings.each_value.flat_map do |phase|
        next [] unless phase.is_a?(Hash)

        BOUNDARIES.filter_map do |boundary|
          anchor = phase[boundary]
          anchor["module_id"] if anchor.is_a?(Hash) && MODULE_ANCHORS.include?(anchor["kind"]) && anchor["module_id"]
        end
      end.uniq
    end

    def affected_date_boundaries(changed_module_ids = [], changed_module_boundaries: nil)
      changed_anchors = if changed_module_boundaries
        changed_module_boundaries.to_set
      else
        Array(changed_module_ids).flat_map { |id| MODULE_ANCHORS.map { |kind| [ id, kind ] } }.to_set
      end
      return Set.new if changed_anchors.empty?

      affected = phase_dependencies.filter_map do |node, anchor|
        node if MODULE_ANCHORS.include?(anchor["kind"]) && changed_anchors.include?([ anchor["module_id"], anchor["kind"] ])
      end.to_set

      propagate_affected_boundaries(affected)
    end

    def propagate_affected_boundaries(initial)
      affected = initial.to_set
      return affected if affected.empty?

      dependencies = phase_dependencies
      loop do
        before = affected.size
        dependencies.each do |node, anchor|
          reference = self.class.offset_reference(anchor)
          affected.add(node) if reference && affected.include?(reference)
        end
        return affected if affected.size == before
      end
    end

    def self.validate_shape!(bindings)
      unless bindings.is_a?(Hash) && bindings.size <= 100 && bindings.all? { |key, phase| key?(key) && phase?(phase) }
        raise ArgumentError, "Each phase needs a stable key, a label and valid date, session and module selections"
      end
    end

    def self.phase?(phase)
      return false unless phase.is_a?(Hash) && (phase.keys - PHASE_FIELDS).empty?

      label, session, modules = phase.values_at("label", "session_office_hour_id", "progress_module_ids")
      label.is_a?(String) && label.present? && label.size <= 120 &&
        !label.match?(CohortEmailTemplateVersion::SUBJECT_CONTROL) &&
        (session.nil? || id?(session)) &&
        (!phase.key?("progress_module_ids") || (modules.is_a?(Array) && modules.size <= 500 &&
          modules.uniq == modules && modules.all? { |id| id?(id) })) &&
        BOUNDARIES.all? { |boundary| phase[boundary].nil? || anchor?(phase[boundary]) }
    end

    def self.anchor?(anchor)
      return false unless anchor.is_a?(Hash)

      case anchor["kind"]
      when *COHORT_ANCHORS
        anchor.keys == [ "kind" ]
      when *MODULE_ANCHORS
        (anchor.keys - %w[kind module_id]).empty? && (anchor["module_id"].nil? || id?(anchor["module_id"]))
      when "date"
        (anchor.keys - %w[kind date]).empty? && (anchor["date"].nil? ||
          (anchor["date"].is_a?(String) && anchor["date"].match?(/\A\d{4}-\d{2}-\d{2}\z/)))
      when "offset"
        day = anchor["days"]
        (anchor.keys - %w[kind relative_to phase_key days]).empty? &&
          (day.nil? || (day.is_a?(Integer) && (-3650..3650).cover?(day))) &&
          (COHORT_ANCHORS + %w[phase_start phase_end]).include?(anchor["relative_to"]) &&
          (anchor["phase_key"].nil? || key?(anchor["phase_key"])) &&
          (anchor["relative_to"].start_with?("phase_") || anchor["phase_key"].nil?)
      else
        false
      end
    end

    def self.key?(value)
      value.is_a?(String) && CohortEmailTemplateVersion::KEY_FORMAT.match?(value)
    end

    def self.id?(value)
      value.is_a?(Integer) && (1..(2**63 - 1)).cover?(value)
    end

    # The teaching-slot reader can supply B1 effective dates for one bound module.
    # Without it, use the cohort's scheduled start and nominal teaching slots.
    def initialize(cohort, bindings, context:, teaching_slots: nil)
      @cohort = cohort
      @bindings = bindings
      @context = context
      @teaching_slots = teaching_slots
      @dates = {}
      @visiting = {}
      @errors = []
    end

    def call(aliases: {}, roles: {}, entries: [], ignore_unused_phases: false, inherited_phase_alias_keys: [])
      required_fields = ignore_unused_phases ? self.class.referenced_phase_fields(entries, required_only: true) : []
      consumed_selections = ignore_unused_phases ? self.class.consumed_phase_selections(@bindings, entries: entries, aliases: aliases) : nil

      phases = @bindings.to_h do |key, phase|
        label = phase.fetch("label")
        start_date, end_date = BOUNDARIES.map { |boundary| resolve(key, boundary) }
        if !phase["start_anchor"] && !phase["end_anchor"]
          issue(key, "start_anchor", "missing_anchor", "Choose a start or end for #{label}.")
        end
        if start_date && end_date && end_date < start_date
          issue(key, "end_anchor", "contradictory_dates", "The end of #{label} is before its start.")
        end
        validate_selections(key, phase)

        [ key, { start_date: start_date, end_date: end_date } ]
      end

      if ignore_unused_phases
        used_selections = nil
        @errors.select! do |error|
          match = error[:path].match(/\Aphase_bindings\.([^.]+)\.([^.]+)\z/)
          next true unless match

          phase_key, field = match.captures
          if error[:code] == "contradictory_dates"
            used_selections ||= self.class.consumed_phase_selections(@bindings, entries: entries, aliases: aliases, required_only: false)
            BOUNDARIES.all? { |boundary| used_selections.include?([ phase_key, boundary ]) }
          else
            consumed_selections.include?([ phase_key, field ])
          end
        end
      end

      validate_aliases(
        aliases,
        roles,
        ignore_unused_inherited_phase_aliases: ignore_unused_phases,
        inherited_phase_alias_keys: inherited_phase_alias_keys,
        required_fields: required_fields
      )
      entries.each { |entry| validate_template_bindings(entry, aliases) }
      { resolved_phases: phases, validation_errors: @errors.uniq }
    end

    def modules
      @modules ||= begin
        relation = @cohort.curriculum_id ? @cohort.teaching_modules(context: @context) : CurriculumModule.none
        if (defaults = @cohort.content_defaults)
          relation = relation.where(id: defaults.filter_map { |id, config| id if config["assigned"] })
        end
        relation.order(:position, :id).index_by(&:id)
      end
    end

    def sessions
      @sessions ||= @cohort.office_hours.active.where(school_id: @cohort.school_id).ordered.index_by(&:id)
    end

    private

    def validate_selections(key, phase)
      label = phase.fetch("label")
      session_id = phase["session_office_hour_id"]
      if session_id && !sessions.key?(session_id)
        issue(key, "session_office_hour_id", "unresolved_session", "Choose an active cohort session for #{label}.")
      end
      unless (Array(phase["progress_module_ids"]) - modules.keys).empty?
        issue(key, "progress_module_ids", "unresolved_progress", "Choose assigned modules for #{label}.")
      end
    end

    def validate_aliases(aliases, roles, ignore_unused_inherited_phase_aliases: false, inherited_phase_alias_keys: [], required_fields: [])
      aliases.each do |name, target|
        is_phase_alias = SchoolDefaults::PHASE_ALIASES.include?(name)
        group = is_phase_alias ? @bindings : roles
        next if group.key?(target)

        next if target.nil?
        if ignore_unused_inherited_phase_aliases && is_phase_alias &&
            inherited_phase_alias_keys.include?(name) && !required_fields.include?(name)
          next
        end

        label = MergeFieldCatalog::BASIC_FIELDS.fetch(name)
        @errors << { path: "field_alias_bindings.#{name}", code: "unresolved_alias", message: "Choose a target for #{label.downcase}." }
      end
    end

    def validate_template_bindings(entry, aliases)
      template = entry.fetch(:template)
      return if template.nil?

      rules = template.rules
      [ rules["trigger"], rules["validity"], rules["progress_scope"] ].each do |rule|
        selection = self.class.rule_phase_selection(rule)
        require_selection(entry, *selection) if selection
      end

      self.class.referenced_phase_fields([ entry ], required_only: true).each do |field|
        require_selection(entry, *self.class.field_phase_selection(field, aliases))
      end
    end

    def require_selection(entry, key, field)
      phase = @bindings[key]
      selection = phase&.[](field)
      available = case field
      when "session_office_hour_id" then sessions.key?(selection)
      when "progress_module_ids" then selection.present? && (selection - modules.keys).empty?
      else @dates[[ key, field ]].present?
      end
      return if available

      label, code = case field
      when "session_office_hour_id" then [ "an active session", "unresolved_session" ]
      when "progress_module_ids" then [ "assigned progress modules", "unresolved_progress" ]
      when "start_anchor" then [ "a phase start", "missing_anchor" ]
      else [ "a phase end", "missing_anchor" ]
      end
      @errors << { path: "sequence_overrides.#{entry.fetch(:key)}", code: code, message: "#{entry.fetch(:template).name} needs #{label}." }
    end

    def resolve(key, boundary)
      node = [ key, boundary ]
      return @dates[node] if @dates.key?(node)
      if @visiting[node]
        issue(key, boundary, "cyclic_anchor", "An offset in the phase dates refers back to itself.")
        return
      end

      anchor = @bindings.dig(key, boundary)
      return unless anchor

      @visiting[node] = true
      date = resolve_anchor(anchor)
      @visiting.delete(node)
      label = @bindings.fetch(key).fetch("label")
      issue(key, boundary, "unresolved_anchor", "Choose a date that can be resolved for #{label}.") unless date
      @dates[node] = date
    end

    def resolve_anchor(anchor)
      if (reference = self.class.offset_reference(anchor))
        date = resolve(*reference)
        return date + anchor["days"] if date && anchor["days"]

        return
      end

      case anchor.fetch("kind")
      when "cohort_start" then @cohort.start_date
      when "cohort_end" then @cohort.end_date
      when "date" then Date.iso8601(anchor["date"]) if anchor["date"]
      when "offset"
        reference = case anchor.fetch("relative_to")
        when "cohort_start" then @cohort.start_date
        when "cohort_end" then @cohort.end_date
        end
        reference + anchor["days"] if reference && anchor["days"]
      when *MODULE_ANCHORS
        mod = modules[anchor["module_id"]]
        module_date(mod, ending: anchor["kind"] == "module_end") if mod
      end
    rescue Date::Error
      nil
    end

    def phase_dependencies
      @bindings.flat_map do |key, phase|
        BOUNDARIES.filter_map { |boundary| [ [ key, boundary ], phase[boundary] ] if phase[boundary] }
      end
    end

    def teaching_slots_reader
      @teaching_slots || (@default_teaching_slots ||= CohortLearningDateLookup.teaching_slots_reader(
        @cohort,
        module_ids: self.class.referenced_module_ids(@bindings),
        context: @context
      ))
    end

    def module_date(mod, ending:)
      if (reader = teaching_slots_reader)
        slots = reader.call(@cohort, mod)
        return ending ? slots.max : slots.min unless slots.nil?
      end

      start = @cohort.module_schedule_for(mod, context: @context)&.start_date ||
        (@cohort.start_date && mod.legacy_start_date_for(@cohort))
      return unless start
      return start unless ending

      teaching_days = mod.total_days || mod.week_count * 7
      last_slot = (0...teaching_days).reverse_each.find { |day| mod.valid_release_day?(day) }
      return unless last_slot

      start + mod.calendar_offset_for(last_slot)
    end

    def issue(key, field, code, message)
      @errors << { path: "phase_bindings.#{key}.#{field}", code: code, message: message }
    end
  end
end
