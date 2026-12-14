# Validates the cohort email part of a class template: an ordered selection of
# school library versions, default phase bindings and sender role labels and
# titles. Staff are never stored; each cohort maps its own signers.
class ClassTemplateEmailDefaults
  FIELDS = %w[sequence phase_bindings roles].freeze
  ENTRY_FIELDS = %w[key template_key template_version_id variant_overrides].freeze

  def self.enabled?(school_id)
    setting = SchoolSetting.for_school_id(school_id)
    school = School.find_by(id: school_id)
    school.present? && CohortEmails::Gate.new(school, setting).enabled? &&
      CohortEmailTemplateVersion.table_exists?
  end

  def self.clear_curriculum_modules(phase_bindings)
    return {} unless phase_bindings.is_a?(Hash)

    phase_bindings.transform_values do |phase|
      next phase unless phase.is_a?(Hash)

      cleaned = phase.dup
      CohortEmails::PhaseBindingValidator::BOUNDARIES.each do |boundary|
        anchor = cleaned[boundary]
        if anchor.is_a?(Hash) && CohortEmails::PhaseBindingValidator::MODULE_ANCHORS.include?(anchor["kind"])
          cleaned[boundary] = nil
        end
      end
      cleaned["progress_module_ids"] = [] if cleaned.key?("progress_module_ids")
      cleaned
    end
  end

  def self.library(school_id)
    CohortEmailTemplateVersion.where(school_id: school_id, cohort_id: nil)
  end

  # Options for the template editor. Older selected versions stay listed so a
  # resave keeps them, but only current library versions can be newly chosen.
  def self.options(school_id, selected_ids: [])
    current = library(school_id).latest_active.to_a
    pinned = library(school_id).where(id: selected_ids - current.map(&:id)).to_a
    (current + pinned).map do |version|
      rules = version.rules
      version.as_json(only: %i[id template_key version name]).merge(
        "selectable" => current.include?(version), "signer_role_key" => rules["signer_role_key"],
        "trigger" => rules.fetch("trigger"),
        "variants" => rules.fetch("variants", []).map { |variant| variant.slice("key", "progress_filter", "enabled") }
      )
    end
  end

  def initialize(input, school_id:, module_ids:, previous: nil)
    @input = input
    @school_id = school_id
    @module_ids = module_ids.to_set
    @pinned_ids = Array(previous&.dig("sequence")).each_with_object({}) do |entry, pinned|
      next unless entry.is_a?(Hash) && entry["key"].present? && entry["template_version_id"].present?

      pinned[entry["key"]] = entry["template_version_id"]
    end
  end

  def call
    raise invalid("Cohort email defaults must be an object") unless @input.is_a?(Hash) && (@input.keys - FIELDS).empty?

    { "sequence" => sequence, "phase_bindings" => phase_bindings, "roles" => roles }
  end

  private

  def sequence
    entries = @input.fetch("sequence", [])
    entries = entries.map { |entry| entry.is_a?(Hash) ? { "variant_overrides" => {} }.merge(entry) : entry } if entries.is_a?(Array)
    unless entries.is_a?(Array) && entries.size <= 100 && entries.all? { |entry| valid_entry?(entry) } &&
        entries.pluck("key").uniq.size == entries.size
      raise invalid("Choose distinct emails for the template sequence")
    end

    ids = entries.pluck("template_version_id")
    current = self.class.library(@school_id).latest_active.where(id: ids).index_by(&:id)
    pinned_version_ids = entries.filter_map do |entry|
      version_id = entry["template_version_id"]
      version_id if !current.key?(version_id) && @pinned_ids[entry["key"]] == version_id
    end
    pinned = self.class.library(@school_id).where(id: pinned_version_ids).index_by(&:id)
    entries.map do |entry|
      version_id = entry["template_version_id"]
      version = current[version_id]
      version ||= pinned[version_id] if @pinned_ids[entry["key"]] == version_id
      unless version && entry.fetch("template_key", version.template_key) == version.template_key
        raise invalid("Choose an available email version for each template email")
      end

      variants = version.rules.fetch("variants", []).pluck("key")
      unless (entry["variant_overrides"].keys - variants).empty?
        raise invalid("Choose on or off for variants of the selected email")
      end

      { "key" => entry["key"], "template_key" => version.template_key, "template_version_id" => version.id,
        "variant_overrides" => entry["variant_overrides"] }
    end
  end

  def valid_entry?(entry)
    entry.is_a?(Hash) && (entry.keys - ENTRY_FIELDS).empty? && CohortEmails::PhaseBindingValidator.key?(entry["key"]) &&
      CohortEmails::PhaseBindingValidator.id?(entry["template_version_id"]) && entry["variant_overrides"].is_a?(Hash) &&
      entry["variant_overrides"].values.all? { |enabled| [ true, false ].include?(enabled) }
  end

  # Cohort sessions and calendar dates belong to each cohort, so a template
  # binds phases to cohort, module or offset anchors only.
  def phase_bindings
    bindings = @input.fetch("phase_bindings", {})
    CohortEmails::PhaseBindingValidator.validate_shape!(bindings)
    bindings.each_value do |phase|
      raise invalid("Choose a session for each cohort after it is created") unless phase["session_office_hour_id"].nil?

      CohortEmails::PhaseBindingValidator::BOUNDARIES.each do |boundary|
        anchor = phase[boundary]
        raise invalid("Choose calendar dates for each cohort after it is created") if anchor&.dig("kind") == "date"
      end
    end
    unless (CohortEmails::PhaseBindingValidator.referenced_module_ids(bindings) +
        bindings.each_value.flat_map { |phase| Array(phase["progress_module_ids"]) }).all? { |id| @module_ids.include?(id) }
      raise invalid("Choose email phase modules included in this template")
    end

    bindings.transform_values { |phase| phase.except("session_office_hour_id") }
  rescue ArgumentError => error
    raise invalid(error.message)
  end

  def roles
    roles = @input.fetch("roles", {})
    raise invalid("A template can define up to 50 sender roles") unless roles.is_a?(Hash) && roles.size <= 50

    CohortEmails::SchoolDefaults.new({}).apply("roles" => roles).fetch("roles")
  rescue ArgumentError => error
    raise invalid(error.message)
  end

  def invalid(message)
    ClassTemplateDefaults::Invalid.new(message)
  end
end
