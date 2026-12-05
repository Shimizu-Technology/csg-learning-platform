module Api
  module V1
    class CohortEmailSettingsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      include CohortSchoolBoundary
      before_action :require_settings_access!
      before_action :require_settings_storage!

      def show
        render json: payload(current_school_setting)
      end

      def update
        return update_defaults if params.key?(:defaults)

        if params.key?(:cohort_email_reply_to)
          CohortEmails::Gate.require_owner!(current_user)
          address = params[:cohort_email_reply_to]
          unless address.is_a?(String) && SchoolSetting.valid_cohort_email_address?(address.strip)
            raise ArgumentError, "Enter a Reply-To email address up to 254 characters"
          end
        end
        return render json: payload(current_school_setting) unless address || params.key?(:enabled)

        result = SchoolSetting.transaction do
          school.lock!("FOR NO KEY UPDATE")
          setting = SchoolSetting.find_or_create_for_context!(current_school_context)
          setting.with_lock("FOR NO KEY UPDATE") do
            unless platform_owner?
              raise SchoolContext::Denied unless current_school_context.memberships.active.where(role: "admin")
                .joins(:user).merge(User.not_archived).exists?(id: current_school_context.membership_id, user_id: current_user.id)
            end
            before = rollout_snapshot(setting)
            setting.cohort_email_reply_to = address if address
            if params.key?(:enabled)
              enabled = params[:enabled]
              CohortEmails::Gate.validate_switch_change!(enabled, context: current_school_context, setting: setting, actor: current_user)
              setting.features = setting.features.to_h.merge(CohortEmails::Gate::SWITCH => enabled)
            end
            setting.school_id = current_school_context.school_id
            setting.save!
            CohortEmails::SchoolDisableHandler.after_settings_write!(setting, actor: current_user)
            record_switch_change(before, setting)
            payload(setting)
          end
        end
        render json: result
      rescue ArgumentError, ActiveRecord::RecordInvalid => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      private

      def require_settings_access!
        response.headers["Cache-Control"] = "private, no-store"
        CohortEmails::Gate.require_active_school!(current_school_context)
        require_admin! unless platform_owner?
      end

      def require_settings_storage!
        return if SchoolSetting.column_names.include?("cohort_email_reply_to")

        render json: { error: "Cohort email settings are unavailable", code: "school_settings_unavailable" },
          status: :service_unavailable
      end

      def update_defaults
        if params.key?(:enabled) || params.key?(:cohort_email_reply_to)
          raise ArgumentError, "Save email authoring defaults separately from email activation settings"
        end

        updates = params[:defaults]
        updates = updates.to_unsafe_h.to_h if updates.is_a?(ActionController::Parameters)
        result = with_school_membership_lock(current_school_context.role) do
          setting = current_school_setting
          unless setting&.persisted?
            raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
          end
          setting.with_lock("FOR NO KEY UPDATE") do
            unless CohortEmails::Gate.new(school, setting).enabled?
              raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
            end

            update = CohortEmails::SchoolDefaults.new(setting.cohort_email_defaults).apply(updates)
            if update != setting.cohort_email_defaults
              setting.update!(cohort_email_defaults: update)
              SchoolAuditLedger.record!(school_id: school.id, action: "cohort_email.defaults_updated",
                subject_type: "SchoolSetting", subject_id: setting.id)
            end
            payload(setting).merge(defaults: CohortEmails::SchoolDefaults.new(setting.cohort_email_defaults).as_json)
          end
        end
        render json: result
      end

      def platform_owner? = PlatformOwner.granted_to?(current_user)

      def school
        @school ||= School.find(current_school_context.school_id)
      end

      def payload(setting)
        gate = CohortEmails::Gate.new(school, setting)
        {
          enabled: gate.switched_on?, reply_to_configured: gate.reply_to_configured?,
          can_enable: platform_owner?, sender_ready: gate.sender_ready?,
          suggested_support_email: (school.support_email if platform_owner?)
        }.compact
      end

      def rollout_snapshot(setting)
        { features: { CohortEmails::Gate::SWITCH => CohortEmails::Gate.new(school, setting).switched_on? } }
      end

      def record_switch_change(before, setting)
        after = rollout_snapshot(setting)
        return if before == after

        current_school_context.scope(FeatureSwitchChange).create!(actor: current_user, before: before, after: after)
      end
    end
  end
end
