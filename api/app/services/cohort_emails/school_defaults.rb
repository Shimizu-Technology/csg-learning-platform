module CohortEmails
  class SchoolDefaults
    STANDARD_ROLES = {
      "program_lead" => { "label" => "Program lead" }.freeze,
      "prework_instructor" => { "label" => "Prework instructor" }.freeze,
      "lead_instructor" => { "label" => "Lead instructor" }.freeze,
      "school" => { "label" => "School" }.freeze
    }.freeze
    ROLE_ALIASES = {
      "instructor_name" => "lead_instructor",
      "program_lead_name" => "program_lead",
      "program_lead_title" => "program_lead",
      "lead_instructor_name" => "lead_instructor"
    }.freeze
    PHASE_ALIASES = %w[live_start_date live_class_link].freeze

    def initialize(defaults)
      @defaults = defaults.to_h
    end

    def roles = STANDARD_ROLES.merge(@defaults.fetch("roles", {}))
    def aliases = ROLE_ALIASES.merge(@defaults.fetch("field_alias_bindings", {}))

    def as_json
      { roles: roles, field_alias_bindings: aliases }
    end

    # Merge changes by stable key under the school settings row lock.
    def apply(update)
      unless update.is_a?(Hash) && (update.keys - %w[roles field_alias_bindings]).empty?
        raise ArgumentError, "School email defaults must contain roles or field aliases"
      end

      stored_roles = @defaults.fetch("roles", {}).merge(validate_roles(update.fetch("roles", {})))
      stored_aliases = @defaults.fetch("field_alias_bindings", {}).merge(
        validate_aliases(update.fetch("field_alias_bindings", {}), STANDARD_ROLES.merge(stored_roles))
      ).compact
      @defaults.merge("roles" => stored_roles, "field_alias_bindings" => stored_aliases)
    end

    private

    def validate_roles(roles)
      raise ArgumentError, "Sender roles must be keyed by role" unless roles.is_a?(Hash)

      roles.to_h do |key, value|
        unless CohortEmailTemplateVersion::KEY_FORMAT.match?(key) && value.is_a?(Hash) &&
            (value.keys - %w[label title]).empty? && valid_label?(value["label"])
          raise ArgumentError, "A sender role needs a stable key and a label up to 120 characters"
        end

        title = value["title"]
        raise ArgumentError, "Enter a title up to 120 characters" unless title.nil? || valid_label?(title)

        [ key, { "label" => value.fetch("label").strip, "title" => title&.strip }.compact ]
      end
    end

    def validate_aliases(aliases, available_roles)
      raise ArgumentError, "Field aliases must be keyed by field" unless aliases.is_a?(Hash)

      aliases.each do |alias_key, target|
        allowed = ROLE_ALIASES.key?(alias_key) || PHASE_ALIASES.include?(alias_key)
        valid_target = target.nil? || (target.is_a?(String) && CohortEmailTemplateVersion::KEY_FORMAT.match?(target) &&
          (PHASE_ALIASES.include?(alias_key) || available_roles.key?(target)))
        raise ArgumentError, "Choose a valid role or phase for each field alias" unless allowed && valid_target
      end
    end

    def valid_label?(value)
      value.is_a?(String) && value.present? && value.length <= 120 && !value.match?(CohortEmailTemplateVersion::SUBJECT_CONTROL)
    end
  end
end
