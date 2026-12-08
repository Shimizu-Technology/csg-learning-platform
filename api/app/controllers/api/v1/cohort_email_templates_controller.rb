module Api
  module V1
    class CohortEmailTemplatesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      include CohortSchoolBoundary
      before_action :require_library_access!
      before_action :require_storage!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Email template or cohort not found" }, status: :not_found
      end

      rescue_from ArgumentError, ActiveRecord::RecordInvalid do |error|
        render json: { error: error.message }, status: :unprocessable_entity
      end

      rescue_from ActiveRecord::StaleObjectError do
        render_stale_resource("This email template", action: action_name == "archive" ? "archiving" : "saving")
      end

      def index
        setting = current_school_setting
        require_enabled!(setting)
        scope = selected_templates
        versions = params[:history] == "true" ? scope.order(:template_key, version: :desc) : scope.latest_active
        defaults = school_defaults(setting)
        catalog = CohortEmails::MergeFieldCatalog.new(defaults)
        validator = CohortEmails::TemplateValidator.new(defaults, catalog: catalog)
        render json: {
          templates: versions.map { |version| package(version, validator.call(version)) },
          school_defaults: defaults.as_json, merge_field_catalog: catalog.items
        }
      end

      def create
        if template_input[:validate_only] == true
          setting = current_school_setting
          require_enabled!(setting)
          version = build_version(selected_templates(template_input), 1)
          version.valid?
          feedback = validator_for(setting).call(version)
          feedback[:validation_errors].concat(structural_issues(version))
          return render json: feedback
        end

        result = with_library_write do |setting|
          # L4 after the school and settings locks. Account deletion completion
          # takes this row first, so a completed deletion can't author a version.
          User.lock("FOR SHARE").find(current_user.id)
          raise SchoolContext::Denied if DataDeletionRequest.status_completed.exists?(user_id: current_user.id)

          scope = selected_templates(template_input)
          latest = scope.where(template_key: template_key).order(version: :desc).first
          if latest && template_input[:base_version] != latest.version
            raise ActiveRecord::StaleObjectError.new(latest, "update")
          end

          version = build_version(scope, latest ? latest.version + 1 : 1)
          version.save!
          record_template_change("cohort_email.template_saved", version)
          package(version, validator_for(setting).call(version))
        end
        render json: result, status: :created
      end

      def archive
        result = with_library_write do |setting|
          scope = template_scope
          version = scope.find(params[:id])
          latest_id = scope.where(template_key: version.template_key, cohort_id: version.cohort_id)
            .order(version: :desc).pick(:id)
          raise ActiveRecord::StaleObjectError.new(version, "archive") if latest_id != version.id

          unless version.archived_at?
            version.archive!
            record_template_change("cohort_email.template_archived", version)
          end
          package(version, validator_for(setting).call(version))
        end
        render json: result
      end

      private

      def require_library_access!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        return if PlatformOwner.granted_to?(current_user) && !current_school_context.observer?

        action_name == "index" && params.key?(:cohort_id) ? require_staff! : require_admin!
      end

      def require_storage!
        return if CohortEmailTemplateVersion.table_exists?

        render json: { error: "Email templates are unavailable", code: "school_settings_unavailable" },
          status: :service_unavailable
      end

      def require_enabled!(setting)
        return if CohortEmails::Gate.new(school, setting).enabled?

        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end

      def with_library_write
        with_school_membership_lock(current_school_context.role) do
          setting = current_school_setting
          require_enabled!(setting) unless setting&.persisted?
          setting.with_lock("FOR NO KEY UPDATE") do
            require_enabled!(setting)
            yield setting
          end
        end
      end

      def school
        @school ||= School.find(current_school_context.school_id)
      end

      def selected_templates(input = params)
        return template_scope.where(cohort_id: nil) unless input.key?(:cohort_id)

        cohort_id = input[:cohort_id]
        unless cohort_id.is_a?(Integer) || (cohort_id.is_a?(String) && cohort_id.match?(/\A[0-9]+\z/))
          raise ActiveRecord::RecordNotFound
        end

        cohort = current_school_context.cohorts.find(cohort_id)
        unless PlatformOwner.granted_to?(current_user) || StaffCohortScope.new(current_user, context: current_school_context).visible?(cohort.id)
          raise ActiveRecord::RecordNotFound
        end

        template_scope.where(cohort_id: cohort.id)
      end

      def template_scope
        current_school_context.scope(CohortEmailTemplateVersion)
      end

      def template_input
        input = params[:cohort_email_template]
        raise ArgumentError, "Email template data is required" unless input.is_a?(ActionController::Parameters)

        input
      end

      def template_key
        @template_key ||= if template_input.key?(:template_key)
          key = template_input[:template_key]
          unless key.is_a?(String) && CohortEmailTemplateVersion::KEY_FORMAT.match?(key)
            raise ArgumentError, "Enter a valid template key"
          end
          key
        else
          SecureRandom.uuid
        end
      end

      def build_version(scope, number)
        content = %i[name subject body].to_h do |key|
          value = template_input[key]
          raise ArgumentError, "#{key.to_s.capitalize} must be text" unless value.is_a?(String)

          [ key, value ]
        end
        rules = template_input.fetch(:rules, ActionController::Parameters.new)
        rules = rules.to_unsafe_h.to_h if rules.is_a?(ActionController::Parameters)

        scope.new(**content, rules: rules, template_key: template_key, version: number, created_by: current_user)
      end

      def structural_issues(version)
        version.errors.map do |issue|
          message = issue.attribute == :rules ? issue.message.capitalize : issue.full_message
          { path: issue.attribute.to_s, code: "invalid_structure", message: "#{message}." }
        end
      end

      def school_defaults(setting)
        CohortEmails::SchoolDefaults.new(setting.cohort_email_defaults)
      end

      def validator_for(setting)
        CohortEmails::TemplateValidator.new(school_defaults(setting))
      end

      def package(template, feedback)
        template.as_json(only: %i[id template_key version name subject body rules cohort_id archived_at created_at]).merge(feedback)
      end

      def record_template_change(action, version)
        SchoolAuditLedger.record!(school_id: school.id, action: action,
          subject_type: "CohortEmailTemplateVersion", subject_id: version.id, details: { version: version.version })
      end
    end
  end
end
