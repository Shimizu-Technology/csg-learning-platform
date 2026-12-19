module Api
  module V1
    module AiFoundation
      class AuditEventsController < ApplicationController
        DEFAULT_LIMIT = 50
        MAX_LIMIT = 100
        # Explicit per-event-type safe-key allowlist for minimized audit reads.
        # Tokens (such as claim_token), raw text, and unlisted keys are always stripped.
        SAFE_PAYLOAD_META_KEYS = {
          "approval_recorded" => %w[
            approval_id approval_reference policy_version effective_on provider_terms_verified_at
          ].freeze,
          "approval_revoked" => %w[
            approval_id approval_reference policy_version revoked_at switch_disabled
          ].freeze,
          "budget_updated" => %w[
            budget_id created before_monthly_limit_microdollars after_monthly_limit_microdollars
            before_warning_threshold_bps after_warning_threshold_bps
            before_dispatch_paused after_dispatch_paused
          ].freeze,
          "budget_warning_emitted" => %w[
            billing_month settled_microdollars held_microdollars
            monthly_limit_microdollars warning_threshold_bps
          ].freeze,
          "reconciliation_applied" => %w[
            claim_id billing_month reserved_microdollars actual_microdollars
            ledger_held_before ledger_held_after ledger_settled_before ledger_settled_after
          ].freeze,
          "stale_claim_swept" => %w[
            claim_id billing_month previous_status outcome reason reserved_microdollars
          ].freeze,
          "unbilled_dispatch_released" => %w[
            claim_id billing_month reason reserved_microdollars
          ].freeze,
          "cost_overrun" => %w[
            billing_month claim_id reserved_microdollars actual_microdollars
          ].freeze,
          "exclusion_set" => %w[exclusion_id action set_at].freeze,
          "exclusion_cleared" => %w[exclusion_id action cleared_at].freeze,
          "operator_purge" => %w[
            scope feature_keys user_content_purged exclusions_deleted
            exclusion_staff_refs_cleared unsettled_claims_scrubbed
            finalized_claims_scrubbed audit_events_scrubbed
          ].freeze,
          "config_updated" => %w[config_id version updated_fields approved_exercise_count].freeze,
          "readiness_set" => %w[course_id version status previous_status family_notified_on].freeze,
          "readiness_cleared" => %w[course_id version reason previous_status].freeze,
          "ladder_reset" => %w[lesson_id content_block_id reason].freeze,
          "conversation_read" => %w[conversation_id lesson_id content_block_id access_path].freeze,
          "review_marked" => %w[conversation_id review_status].freeze,
          "worrying_alert_sent" => %w[conversation_id alert_id category].freeze,
          "test_cohort_set" => %w[enabled previous_enabled daily_limit_override previous_daily_limit_override].freeze
        }.freeze

        GRADING_CONFIG_UPDATED_EXTRA_KEYS = %w[action before after].freeze
        STUDY_HELPER_OWNER_ONLY_META_KEYS = %w[
          warning_threshold_bps
          before_warning_threshold_bps
          after_warning_threshold_bps
          ledger_held_before
          ledger_held_after
          ledger_settled_before
          ledger_settled_after
        ].freeze

        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_school_admin_or_platform_owner!

        # GET /api/v1/ai_foundation/audit_events
        def index
          scope = current_school_context.scope(AiAuditEvent).where("expires_at > ?", Time.current)
          if scalar_param(:feature_key)
            scope = scope.where(feature_key: parse_feature_key!(scalar_param(:feature_key)))
          end
          if scalar_param(:event_type)
            event_type = scalar_param(:event_type)
            unless AiAuditEvent::EVENT_TYPES.include?(event_type)
              return render json: { error: "Unknown audit event_type: #{event_type}" }, status: :unprocessable_entity
            end
            scope = scope.where(event_type: event_type)
          end

          rows = scope.order(created_at: :desc, id: :desc).limit(requested_limit).to_a
          render json: { audit_events: rows.map { |row| audit_event_json(row) } }
        end

        private

        def requested_limit
          parsed = parse_positive_integer(scalar_param(:limit))
          parsed ? [ parsed, MAX_LIMIT ].min : DEFAULT_LIMIT
        end

        def sanitize_payload_meta(row)
          payload_meta = row.payload_meta
          return {} unless payload_meta.is_a?(Hash)

          allowed_keys = SAFE_PAYLOAD_META_KEYS.fetch(row.event_type, [])
          if row.feature_key == "grading" &&
              row.event_type == "config_updated" &&
              payload_meta["action"] == "grading_exercise_config_updated"
            allowed_keys = allowed_keys + GRADING_CONFIG_UPDATED_EXTRA_KEYS
          end
          sanitized = payload_meta.slice(*allowed_keys)
          if row.feature_key == "study_helper" && !PlatformOwner.granted_to?(current_user)
            sanitized = sanitized.reject { |key, _| study_helper_money_meta_key?(key) }
          end
          sanitized
        end

        def study_helper_money_meta_key?(key)
          key.end_with?("_microdollars") || STUDY_HELPER_OWNER_ONLY_META_KEYS.include?(key)
        end

        def audit_event_json(row)
          {
            id: row.id,
            school_id: row.school_id,
            feature_key: row.feature_key,
            event_type: row.event_type,
            actor_user_id: row.actor_user_id,
            subject_user_id: row.subject_user_id,
            cohort_id: row.cohort_id,
            payload_meta: sanitize_payload_meta(row),
            expires_at: row.expires_at.iso8601,
            created_at: row.created_at.iso8601
          }
        end
      end
    end
  end
end
