module Api
  module V1
    module AiFoundation
      class ApprovalsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_school_admin_or_platform_owner!, only: %i[index revoke]
        before_action :require_ai_platform_owner!, only: %i[create]

        # GET /api/v1/ai_foundation/approvals
        def index
          scope = current_school_context.scope(AiFeatureApproval)
          if scalar_param(:feature_key)
            scope = scope.where(feature_key: parse_feature_key!(scalar_param(:feature_key)))
          end
          if scalar_param(:status)
            status = scalar_param(:status)
            unless AiFeatureApproval::STATUSES.include?(status)
              return render json: { error: "Unknown approval status: #{status}" }, status: :unprocessable_entity
            end
            scope = scope.where(status: status)
          end

          rows = scope.order(created_at: :desc, id: :desc).to_a
          render json: { approvals: rows.map { |row| approval_json(row) } }
        end

        # POST /api/v1/ai_foundation/approvals
        def create
          feature_key = parse_feature_key!(params[:feature_key])
          effective_on = parse_effective_on!(params[:effective_on])
          provider_terms_verified_at = parse_optional_timestamp!(params[:provider_terms_verified_at])
          now = Time.current

          approval = AiFeatureApproval.transaction do
            School.lock("FOR NO KEY UPDATE").find(current_school_context.school_id)
            record = AiFeatureApproval.create!(
              school_id: current_school_context.school_id,
              feature_key: feature_key,
              status: "active",
              approval_reference: scalar_param(:approval_reference),
              permitted_use: scalar_param(:permitted_use),
              policy_version: scalar_param(:policy_version),
              effective_on: effective_on,
              provider_terms_verified_at: provider_terms_verified_at,
              disclosure_summary: scalar_param(:disclosure_summary),
              approved_by_user_id: current_user.id
            )

            AiAuditEvent.create!(
              school_id: current_school_context.school_id,
              feature_key: feature_key,
              event_type: "approval_recorded",
              actor_user_id: current_user.id,
              payload_meta: {
                "approval_id" => record.id,
                "approval_reference" => record.approval_reference,
                "policy_version" => record.policy_version,
                "effective_on" => record.effective_on.iso8601,
                "provider_terms_verified_at" => record.provider_terms_verified_at&.iso8601
              },
              expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
              created_at: now
            )

            record
          end

          render json: { approval: approval_json(approval) }, status: :created
        rescue ArgumentError, ActiveRecord::RecordInvalid => e
          render json: { error: e.message }, status: :unprocessable_entity
        rescue ActiveRecord::RecordNotUnique
          render json: { error: "An active approval already exists for this feature and school" }, status: :unprocessable_entity
        end

        # POST /api/v1/ai_foundation/approvals/:id/revoke
        def revoke
          now = Time.current
          switch_disabled = false

          approval = AiFeatureApproval.transaction do
            School.lock("FOR NO KEY UPDATE").find(current_school_context.school_id)
            record = current_school_context.scope(AiFeatureApproval).lock("FOR UPDATE").find(params[:id])
            if record.revoked?
              raise ArgumentError, "Approval is already revoked"
            end

            record.update!(
              status: "revoked",
              revoked_by_user_id: current_user.id,
              revoked_at: now
            )

            switch_disabled = disable_school_switch_if_enabled!(record.feature_key)

            AiAuditEvent.create!(
              school_id: current_school_context.school_id,
              feature_key: record.feature_key,
              event_type: "approval_revoked",
              actor_user_id: current_user.id,
              payload_meta: {
                "approval_id" => record.id,
                "approval_reference" => record.approval_reference,
                "policy_version" => record.policy_version,
                "revoked_at" => now.iso8601,
                "switch_disabled" => switch_disabled
              },
              expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
              created_at: now
            )

            record
          end

          render json: { approval: approval_json(approval), switch_disabled: switch_disabled }
        rescue ArgumentError, ActiveRecord::RecordInvalid => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        private

        def disable_school_switch_if_enabled!(feature_key)
          switch_key = Ai::Features.switch_key_for(feature_key)
          setting = SchoolSetting.lock("FOR UPDATE").find_by(school_id: current_school_context.school_id)
          return false unless setting && setting.features.to_h[switch_key] == true

          before_features = FeatureSwitches.for_setting(
            setting,
            school_id: current_school_context.school_id,
            school_slug: current_school_context.school_slug
          )
          before_snapshot = switch_audit_snapshot(setting, before_features)

          setting.features = setting.features.to_h.merge(switch_key => false)
          setting.save!

          after_features = FeatureSwitches.for_setting(
            setting,
            school_id: current_school_context.school_id,
            school_slug: current_school_context.school_slug
          )
          after_snapshot = switch_audit_snapshot(setting, after_features)

          current_school_context.scope(FeatureSwitchChange).create!(
            actor: current_user,
            cohort: nil,
            before: before_snapshot,
            after: after_snapshot
          )
          true
        end

        def switch_audit_snapshot(setting, features)
          {
            review_response_time: setting.review_response_time,
            review_response_time_override: nil,
            review_response_time_default: setting.review_response_time,
            features: features,
            defaults: features,
            overrides: {},
            cohort: nil,
            public_catalog_mode: setting.public_catalog_mode
          }
        end

        def parse_effective_on!(value)
          raise ArgumentError, "effective_on is required" if value.blank?

          Date.iso8601(value.to_s)
        rescue Date::Error
          raise ArgumentError, "effective_on must be a valid ISO-8601 date (YYYY-MM-DD)"
        end

        def parse_optional_timestamp!(value)
          return nil if value.blank?

          Time.iso8601(value.to_s)
        rescue ArgumentError
          raise ArgumentError, "provider_terms_verified_at must be a valid ISO-8601 timestamp"
        end

        def approval_json(record)
          {
            id: record.id,
            school_id: record.school_id,
            feature_key: record.feature_key,
            status: record.status,
            approval_reference: record.approval_reference,
            permitted_use: record.permitted_use,
            policy_version: record.policy_version,
            effective_on: record.effective_on.iso8601,
            provider_terms_verified_at: record.provider_terms_verified_at&.iso8601,
            disclosure_summary: record.disclosure_summary,
            approved_by_user_id: record.approved_by_user_id,
            revoked_by_user_id: record.revoked_by_user_id,
            revoked_at: record.revoked_at&.iso8601,
            created_at: record.created_at.iso8601,
            updated_at: record.updated_at.iso8601
          }
        end
      end
    end
  end
end
