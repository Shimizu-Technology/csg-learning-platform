module Api
  module V1
    module AiFoundation
      class AuditEventsController < ApplicationController
        DEFAULT_LIMIT = 50
        MAX_LIMIT = 100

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

        def audit_event_json(row)
          {
            id: row.id,
            school_id: row.school_id,
            feature_key: row.feature_key,
            event_type: row.event_type,
            actor_user_id: row.actor_user_id,
            subject_user_id: row.subject_user_id,
            cohort_id: row.cohort_id,
            payload_meta: row.payload_meta,
            expires_at: row.expires_at.iso8601,
            created_at: row.created_at.iso8601
          }
        end
      end
    end
  end
end
