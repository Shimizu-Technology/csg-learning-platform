class CohortEmailConfiguration < ApplicationRecord
  belongs_to :school
  belongs_to :cohort

  validate :validate_scope
  validate :validate_configuration
  validate :validate_sequence_overrides

  def approved_resource_urls_for(audience:)
    approved_resource_links.filter_map do |link|
      link.fetch("url") if link.fetch("allowed_audiences").include?(audience)
    end
  end

  # A draft can retain unresolved ids so the administrator can repair them.
  def remap_phase_modules!(module_ids)
    updated = self.class.remap_phase_bindings(phase_bindings, module_ids)
    update_columns(phase_bindings: updated, updated_at: Time.current) if updated != phase_bindings
  end

  def self.remap_phase_bindings(bindings, module_ids)
    updated = bindings.deep_dup
    updated.each_value do |phase|
      %w[start_anchor end_anchor].each do |field|
        anchor = phase[field]
        next unless anchor && CohortEmails::PhaseBindingValidator::MODULE_ANCHORS.include?(anchor["kind"])

        id = anchor["module_id"]
        anchor["module_id"] = module_ids.fetch(id, id)
      end
      if phase.key?("progress_module_ids")
        phase["progress_module_ids"].map! { |id| module_ids.fetch(id, id) }
      end
    end
    updated
  end

  private

  def validate_scope
    errors.add(:cohort, "must belong to the school") if cohort && cohort.school_id != school_id
  end

  def validate_configuration
    CohortEmails::PhaseBindingValidator.validate_shape!(phase_bindings)
    CohortEmails::ConfigurationOptions.new(cohort).validate!(
      class_schedule_override: class_schedule_override, approved_resource_links: approved_resource_links,
      aliases: field_alias_bindings, send_window: send_window_override
    )
  rescue ArgumentError => error
    errors.add(:base, error.message)
  end

  def validate_sequence_overrides
    CohortEmails::TemplateResolver.validate_shape!(sequence_overrides) unless sequence_overrides == {}
  rescue ArgumentError => error
    errors.add(:sequence_overrides, error.message)
  end
end
