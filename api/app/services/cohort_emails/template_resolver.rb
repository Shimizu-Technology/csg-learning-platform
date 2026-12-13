module CohortEmails
  class TemplateResolver
    SEQUENCE_KEYS = %w[mode entries omitted_keys].freeze
    ENTRY_KEYS = %w[key template_key template_version_id variant_overrides].freeze

    def self.validate_shape!(input)
      if input.is_a?(Hash) && input.keys.sort == SEQUENCE_KEYS.sort && %w[inherit custom].include?(input["mode"])
        entries, omitted = input.values_at("entries", "omitted_keys")
        if entries.is_a?(Array) && entries.size <= 100 && entries.all? { |entry| valid_entry?(entry) } &&
            entries.pluck("key").uniq.size == entries.size && omitted.is_a?(Array) && omitted.size <= 100 &&
            omitted.all? { |key| PhaseBindingValidator.key?(key) } && omitted.uniq == omitted &&
            (entries.pluck("key") & omitted).empty?
          return
        end
      end

      raise ArgumentError, "Choose distinct sequence entries, template versions and omissions"
    end

    def self.valid_entry?(entry)
      return false unless entry.is_a?(Hash) && entry.keys.sort == ENTRY_KEYS.sort

      variants = entry["variant_overrides"]
      PhaseBindingValidator.key?(entry["key"]) && PhaseBindingValidator.key?(entry["template_key"]) &&
        PhaseBindingValidator.id?(entry["template_version_id"]) && variants.is_a?(Hash) &&
        variants.values.all? { |enabled| [ true, false ].include?(enabled) }
    end
    private_class_method :valid_entry?

    # A class template supplies selected versions and defaults through the
    # same contract. They come from the cohort's setup snapshot unless given.
    def initialize(cohort, setting:, configuration:, class_defaults: nil)
      @cohort = cohort
      @school_defaults = setting.cohort_email_defaults
      @class_defaults = class_defaults || ClassDefaults.for(cohort)
      @configuration = configuration
    end

    def roles
      SchoolDefaults.new(@school_defaults).roles.deep_merge(@class_defaults.fetch("roles", {}))
    end

    def aliases
      inherited_phase_aliases.merge(aliases_for_save)
    end

    def aliases_for_save
      @configuration.persisted? ? @configuration.field_alias_bindings : inherited_aliases.except(*SchoolDefaults::PHASE_ALIASES)
    end

    def inherited_phase_aliases
      inherited_aliases.slice(*SchoolDefaults::PHASE_ALIASES)
    end

    def inherited_only_phase_alias_keys
      inherited_phase_aliases.keys - aliases_for_save.keys
    end

    def inherited_aliases
      SchoolDefaults.new(@school_defaults).aliases.merge(@class_defaults.fetch("field_alias_bindings", {}))
    end

    def self_paced_class_defaults?
      @cohort.self_paced? && @class_defaults.key?("phase_bindings")
    end

    def phase_validation_options(entries)
      {
        aliases: aliases,
        roles: roles,
        entries: entries,
        ignore_unused_phases: self_paced_class_defaults?,
        inherited_phase_alias_keys: inherited_only_phase_alias_keys
      }
    end

    def default_for(key)
      @class_defaults.fetch(key) { @school_defaults[key] }
    end

    def defaults_for_draft
      {
        "phase_bindings" => default_for("phase_bindings") || {},
        "field_alias_bindings" => aliases_for_save
      }
    end

    def sequence
      stored = @configuration.sequence_overrides
      return stored if @configuration.persisted? && stored.is_a?(Hash) && stored.key?("entries")

      { "mode" => "inherit", "entries" => default_entries, "omitted_keys" => [] }
    end

    def pin_sequence(input)
      self.class.validate_shape!(input)
      selected = input.fetch("entries")
      omitted = input.fetch("omitted_keys")
      inherited = sequence.fetch("entries")
      if input["mode"] == "inherit"
        selected_keys = selected.pluck("key").to_set
        remaining = inherited.reject { |entry| selected_keys.include?(entry["key"]) }
        selected = selected + remaining
      end
      entries = selected.reject { |entry| omitted.include?(entry["key"]) }
      raise ArgumentError, "A sequence can contain up to 100 entries" if entries.size > 100

      pinned_ids = inherited.to_h { |entry| entry.values_at("key", "template_version_id") }
      pinned = scope.where(id: pinned_ids.values.compact).index_by(&:id)
      options = template_options.index_by(&:id)
      entries.each do |entry|
        version_id = entry.fetch("template_version_id")
        version = options[version_id]
        version ||= pinned[version_id] if pinned_ids[entry.fetch("key")] == version_id
        validate_pin!(entry, version)
      end
      input.merge("entries" => entries)
    end

    def template_options
      @template_options ||= scope.latest_active.to_a
    end

    def resolved_entries(selected)
      version_ids = selected.fetch("entries").pluck("template_version_id").compact
      templates = scope.where(id: version_ids).index_by(&:id)
      selected.fetch("entries").map do |entry|
        template = templates[entry["template_version_id"]]
        template = nil if template&.template_key != entry["template_key"]
        entry.symbolize_keys.merge(template: template)
      end
    end

    private

    def scope
      CohortEmailTemplateVersion.where(school_id: @cohort.school_id, cohort_id: [ nil, @cohort.id ])
    end

    def default_entries
      Array(default_for("sequence")).map do |entry|
        override = active_version(entry.fetch("template_key"), cohort_id: @cohort.id)
        id = override&.id || entry["template_version_id"] || active_version(entry.fetch("template_key"), cohort_id: nil)&.id
        entry.merge("template_version_id" => id, "variant_overrides" => entry.fetch("variant_overrides", {}))
      end
    end

    def active_version(key, cohort_id:)
      template_options.find { |version| version.template_key == key && version.cohort_id == cohort_id }
    end

    def validate_pin!(entry, version)
      unless version && version.template_key == entry["template_key"]
        raise ArgumentError, "Choose an available template version for each sequence entry"
      end

      variants = version.rules.fetch("variants", []).pluck("key")
      unless entry.fetch("variant_overrides").all? { |key, enabled| variants.include?(key) && [ true, false ].include?(enabled) }
        raise ArgumentError, "Choose on or off for variants of the selected template"
      end
    end
  end
end
