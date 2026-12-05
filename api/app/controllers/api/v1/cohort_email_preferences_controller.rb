module Api
  module V1
    class CohortEmailPreferencesController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_enabled_school!

      def show
        render json: payload(active_membership!)
      end

      def update
        enabled = request.request_parameters["optional_cohort_email_enabled"]
        unless [ true, false ].include?(enabled)
          return render json: { error: "optional_cohort_email_enabled must be true or false" }, status: :unprocessable_entity
        end

        result = SchoolMembership.transaction do
          membership = active_membership!(lock: true)
          membership.update!(optional_cohort_email_enabled: enabled)
          payload(membership)
        end
        render json: result
      end

      private

      def require_enabled_school!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        return if current_school_setting&.features&.fetch(CohortEmails::Gate::SWITCH, false) == true

        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end

      def active_membership!(lock: false)
        context = current_school_context
        scope = context.memberships.active.where(role: %w[student instructor admin])
        scope = scope.lock if lock
        scope.find_by(id: context.membership_id, user_id: current_user.id) || raise(SchoolContext::Denied)
      end

      def payload(membership)
        {
          optional_cohort_email_enabled: membership.optional_cohort_email_enabled,
          effective_enabled: membership.effective_optional_cohort_email_enabled?(current_user),
          inherited_from_account: membership.student? && membership.optional_cohort_email_enabled.nil?,
          school_name: membership.school.name
        }
      end
    end
  end
end
