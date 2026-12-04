module Api
  module V1
    class CohortEmailRoleAssignmentsController < ApplicationController
      self.school_access = :required

      include CohortSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_assignment_access!
      before_action :require_storage!

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "Cohort not found" }, status: :not_found
      end

      rescue_from ArgumentError, ActiveRecord::RecordInvalid do |error|
        render json: { error: error.message }, status: :unprocessable_entity
      end

      rescue_from ActiveRecord::StaleObjectError do
        render_stale_resource("This cohort's signer setup")
      end

      def show
        school = School.find(current_school_context.school_id)
        setting = current_school_setting
        require_enabled!(school, setting)
        render json: package(cohort_scope.find(params[:cohort_id]), school, setting)
      end

      def update
        data = with_school_membership_lock(current_school_context.role) do |school|
          setting = current_school_setting
          require_enabled!(school, setting) unless setting&.persisted?
          setting.with_lock("FOR NO KEY UPDATE") do
            require_enabled!(school, setting)
            cohort = cohort_scope.find(params[:cohort_id])
            resolver = CohortEmails::SignerResolver.new(cohort, school: school, setting: setting)
            changes = assignment_input(resolver.roles)
            require_eligible_staff!(cohort, changes.values.compact.pluck(:staff_user_id).uniq)
            # Account deletion takes user locks before cohort locks.
            cohort.lock!("FOR NO KEY UPDATE")
            unless params[:revision] == resolver.revision
              raise ActiveRecord::StaleObjectError.new(cohort, "update")
            end

            save_assignments!(cohort, changes)
            package(cohort, school, setting)
          end
        end

        render json: data
      end

      private

      def require_assignment_access!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        return if PlatformOwner.granted_to?(current_user)

        require_admin!
      end

      def require_storage!
        return if CohortEmailRoleAssignment.table_exists?

        render json: { error: "Cohort email signers are unavailable", code: "school_settings_unavailable" },
          status: :service_unavailable
      end

      def require_enabled!(school, setting)
        return if setting && CohortEmails::Gate.new(school, setting).enabled?

        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end

      def assignment_input(roles)
        input = params[:assignments]
        raise ArgumentError, "Enter assignments keyed by sender role" unless input.is_a?(ActionController::Parameters)

        input.to_unsafe_h.each_pair.to_h do |role_key, value|
          unless roles.key?(role_key) && role_key != CohortEmails::SignerResolver::SCHOOL_ROLE
            raise ArgumentError, "Choose a staff signing role from this school"
          end
          next [ role_key, nil ] if value.nil?

          unless value.is_a?(Hash) && (value.keys - %w[staff_user_id title_override]).empty? &&
              CohortEmails::PhaseBindingValidator.id?(value["staff_user_id"]) &&
              valid_title?(value["title_override"])
            raise ArgumentError, "Choose a staff member and enter any title as text"
          end

          [ role_key, { staff_user_id: value.fetch("staff_user_id"), title_override: value["title_override"]&.strip.presence } ]
        end
      end

      def valid_title?(title)
        title.nil? || (title.is_a?(String) && title.length <= 120 && !title.match?(CohortEmailTemplateVersion::SUBJECT_CONTROL))
      end

      def require_eligible_staff!(cohort, ids)
        return if ids.empty?

        staff = CohortEmails::SignerResolver.staff_for(cohort).where(id: ids)
        # Lock users in a fixed order. Recheck after locking because account
        # deletion requests serialize on the user row as well.
        locked_staff = staff.order(:id).lock("FOR NO KEY UPDATE").to_a
        return if locked_staff.size == ids.size && staff.count == ids.size

        raise ArgumentError, "Choose staff authorized to sign for this cohort"
      end

      def save_assignments!(cohort, changes)
        scope = CohortEmails::SignerResolver.assignments_for(cohort)
        changed = changes.filter_map do |key, values|
          if values.nil?
            key if scope.where(role_key: key).delete_all.positive?
          else
            assignment = scope.find_or_initialize_by(role_key: key)
            assignment.assign_attributes(values)
            next unless assignment.changed?

            assignment.save!
            key
          end
        end
        return if changed.empty?

        SchoolAuditLedger.record!(school_id: cohort.school_id, action: "cohort_email.signers_updated",
          subject_type: "Cohort", subject_id: cohort.id, details: { role_keys: changed.sort })
      end

      def package(cohort, school, setting)
        resolver = CohortEmails::SignerResolver.new(cohort, school: school, setting: setting)
        resolved = resolver.resolve(resolver.roles.keys).map do |signer|
          role = resolver.roles.fetch(signer.fetch(:role_key))
          signer.merge(label: role.fetch("label"), default_title: role["title"])
        end
        { revision: resolver.revision, roles: resolved,
          staff: resolver.staff.values.map { |person| { id: person.id, name: person.full_name } } }
      end
    end
  end
end
