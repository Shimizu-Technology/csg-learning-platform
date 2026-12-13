module Api
  module V1
    class CohortEmailConfigurationsController < ApplicationController
      self.school_access = :required

      include CohortSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_configuration_access!
      before_action :require_storage!

      FIELDS = %w[
        phase_bindings class_schedule_override approved_resource_links field_alias_bindings sequence_overrides send_window_override
      ].freeze

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Cohort not found" }, status: :not_found
      end

      rescue_from ArgumentError, ActiveRecord::RecordInvalid do |error|
        render json: { error: error.message }, status: :unprocessable_entity
      end

      rescue_from ActiveRecord::StaleObjectError do
        render_stale_resource("This cohort email draft")
      end

      def show
        setting = current_school_setting
        require_enabled!(setting)
        cohort = cohort_scope.find(params[:cohort_id])
        unless StaffCohortScope.new(current_user, context: current_school_context).visible?(cohort.id)
          raise ActiveRecord::RecordNotFound
        end

        render json: package(cohort, setting, configuration_for(cohort))
      end

      def update
        attributes = configuration_input
        data = with_school_membership_lock("admin") do
          setting = current_school_setting
          require_enabled!(setting) unless setting&.persisted?
          setting.with_lock("FOR NO KEY UPDATE") do
            require_enabled!(setting)
            cohort = cohort_scope.lock("FOR NO KEY UPDATE").find(params[:cohort_id])
            configuration = configuration_for(cohort)
            if attributes.key?("updated_at") && attributes["updated_at"] != revision(configuration)
              raise ActiveRecord::StaleObjectError.new(configuration, "update")
            end

            resolver = resolver_for(cohort, setting, configuration)
            fields = attributes.slice(*FIELDS)
            fields["sequence_overrides"] = resolver.pin_sequence(fields.fetch("sequence_overrides", resolver.sequence))
            if fields.key?("field_alias_bindings") && !fields["field_alias_bindings"].is_a?(Hash)
              raise ArgumentError, "Field aliases must be keyed by field"
            end
            fields["field_alias_bindings"] = resolver.aliases_for_save.merge(fields.fetch("field_alias_bindings", {}))
            fields["class_schedule_override"] = nil if fields["class_schedule_override"] == ""

            fields = resolver.defaults_for_draft.merge(fields) if configuration.new_record?
            configuration.assign_attributes(fields)
            changed = configuration.changed & FIELDS
            if configuration.new_record? || changed.any?
              configuration.save!
              SchoolAuditLedger.record!(school_id: cohort.school_id, action: "cohort_email.config_updated",
                subject_type: "CohortEmailConfiguration", subject_id: configuration.id, details: { sections: changed.sort })
            end

            package(cohort, setting, configuration)
          end
        end

        render json: data
      end

      private

      def require_configuration_access!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        action_name == "show" ? require_staff! : require_admin!
      end

      def require_storage!
        return if CohortEmailConfiguration.table_exists? && CohortEmailTemplateVersion.table_exists?

        render json: { error: "Cohort email configuration is unavailable", code: "school_settings_unavailable" },
          status: :service_unavailable
      end

      def require_enabled!(setting)
        return if setting && CohortEmails::Gate.new(School.find(current_school_context.school_id), setting).enabled?

        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end

      def configuration_input
        input = params[:cohort_email_configuration]
        unless input.is_a?(ActionController::Parameters) && (input.keys - (FIELDS + [ "updated_at" ])).empty?
          raise ArgumentError, "Enter supported cohort email draft settings"
        end

        if !input[:class_schedule_override].nil? && !input[:class_schedule_override].is_a?(String)
          raise ArgumentError, "Enter a class schedule summary as text"
        end

        input.to_unsafe_h.to_h
      end

      def configuration_for(cohort)
        current_school_context.scope(CohortEmailConfiguration).find_or_initialize_by(cohort: cohort)
      end

      def resolver_for(cohort, setting, configuration)
        CohortEmails::TemplateResolver.new(cohort, setting: setting, configuration: configuration)
      end

      def package(cohort, setting, configuration)
        resolver = resolver_for(cohort, setting, configuration)
        draft = configuration.attributes.slice(*FIELDS)
        draft = draft.merge(resolver.defaults_for_draft) unless configuration.persisted?
        draft["sequence_overrides"] = resolver.sequence
        phase_bindings = draft.fetch("phase_bindings")
        teaching_slots = CohortLearningDateLookup.teaching_slots_reader(
          cohort,
          module_ids: CohortEmails::PhaseBindingValidator.referenced_module_ids(phase_bindings),
          context: current_school_context
        )
        phase_validator = CohortEmails::PhaseBindingValidator.new(cohort, phase_bindings, context: current_school_context, teaching_slots:)
        entries = resolver.resolved_entries(resolver.sequence)
        feedback = phase_validator.call(
          aliases: resolver.aliases,
          roles: resolver.roles,
          entries: entries,
          ignore_unused_phases: resolver.self_paced_class_defaults?,
          inherited_phase_alias_keys: resolver.inherited_only_phase_alias_keys
        )
        templates = (resolver.template_options + entries.pluck(:template).compact).uniq(&:id)
        feedback[:validation_errors].concat(entries.filter_map do |entry|
          next if entry[:template]

          { path: "sequence_overrides.#{entry.fetch(:key)}", code: "unresolved_template", message: "Choose an available version for a sequence entry." }
        end)

        time_zone = LearningCalendar.time_zone(school_id: cohort.school_id)
        draft.merge(feedback).merge(
          updated_at: revision(configuration), school_time_zone: time_zone,
          inherited_send_window: resolver.default_for("send_window_override") || {},
          inherited_phase_alias_bindings: resolver.inherited_phase_aliases,
          templates: templates.map { |version| template_option(version, resolver.template_options.include?(version)) },
          roles: resolver.roles,
          modules: phase_validator.modules.values.map { |mod| { id: mod.id, name: mod.name } },
          sessions: phase_validator.sessions.values.map do |session|
            { id: session.id, name: session.title, date: session.starts_at.in_time_zone(time_zone).to_date }
          end
        )
      end

      def template_option(version, selectable)
        version.as_json(only: %i[id template_key version name cohort_id archived_at]).merge(
          selectable: selectable, variants: version.rules.fetch("variants", []).map { |variant| variant.slice("key", "progress_filter", "enabled") },
          recipient_local_send_window: version.rules.fetch("recipient_local_send_window", true)
        )
      end

      def revision(configuration)
        configuration.updated_at&.iso8601(6)
      end
    end
  end
end
