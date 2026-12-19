module Api
  module V1
    module AiFoundation
      class UsageSummaryController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_school_admin_or_platform_owner!

        # GET /api/v1/ai_foundation/usage_summary
        def show
          owner = PlatformOwner.granted_to?(current_user)
          feature_keys = if scalar_param(:feature_key)
            requested = parse_feature_key!(scalar_param(:feature_key))
            if requested == "study_helper" && !owner
              return require_ai_platform_owner!
            end

            [ requested ]
          elsif owner
            Ai::Features::KEYS
          else
            Ai::Features::KEYS - [ "study_helper" ]
          end

          school = current_school
          now = Time.current
          billing_month = Ai::SpendLedger.billing_month_for(school, at: now)
          reset_at = Ai::SpendLedger.next_billing_month_reset_at(school, at: now)

          approvals = current_school_context.scope(AiFeatureApproval).active
            .where(feature_key: feature_keys).index_by(&:feature_key)
          budgets = current_school_context.scope(AiFeatureBudget)
            .where(feature_key: feature_keys).index_by(&:feature_key)
          ledgers = current_school_context.scope(AiSpendLedger)
            .where(feature_key: feature_keys, billing_month: billing_month).index_by(&:feature_key)
          ambiguous_counts = current_school_context.scope(AiDispatchClaim)
            .where(feature_key: feature_keys, billing_month: billing_month, status: "ambiguous_hold")
            .group(:feature_key).count

          features = feature_keys.map do |feature_key|
            approval = approvals[feature_key]
            budget = budgets[feature_key]
            ledger = ledgers[feature_key]
            monthly_limit = budget&.monthly_limit_microdollars
            settled = ledger&.settled_microdollars || 0
            held = ledger&.held_microdollars || 0
            remaining = monthly_limit ? [ monthly_limit - settled - held, 0 ].max : nil

            {
              feature_key: feature_key,
              billing_month: billing_month,
              school_time_zone: school.time_zone,
              reset_at: reset_at.iso8601,
              active_approval: approval && {
                id: approval.id,
                approval_reference: approval.approval_reference,
                policy_version: approval.policy_version,
                effective_on: approval.effective_on.iso8601,
                provider_terms_verified_at: approval.provider_terms_verified_at&.iso8601
              },
              monthly_limit_microdollars: monthly_limit,
              warning_threshold_bps: budget&.warning_threshold_bps,
              dispatch_paused: budget&.dispatch_paused || false,
              dispatch_paused_at: budget&.dispatch_paused_at&.iso8601,
              dispatch_pause_reason: budget&.dispatch_pause_reason,
              settled_microdollars: settled,
              held_microdollars: held,
              remaining_microdollars: remaining,
              ambiguous_hold_count: ambiguous_counts.fetch(feature_key, 0),
              warning_emitted_at: ledger&.warning_emitted_at&.iso8601
            }
          end

          render json: {
            school_id: school.id,
            school_time_zone: school.time_zone,
            billing_month: billing_month,
            reset_at: reset_at.iso8601,
            features: features
          }
        end
      end
    end
  end
end
