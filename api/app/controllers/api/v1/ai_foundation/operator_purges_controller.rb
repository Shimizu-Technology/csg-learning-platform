module Api
  module V1
    module AiFoundation
      class OperatorPurgesController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_ai_platform_owner!

        # POST /api/v1/ai_foundation/operator_purges
        def create
          target_user_id = parse_positive_integer(params[:user_id])
          unless target_user_id
            return render json: { error: "user_id must be a positive integer" }, status: :unprocessable_entity
          end

          feature_key = nil
          if params.key?(:feature_key) && !params[:feature_key].nil?
            raw_feature_key = params[:feature_key]
            unless raw_feature_key.is_a?(String) && Ai::Features.valid?(raw_feature_key.strip)
              return render json: { error: "Invalid feature_key." }, status: :unprocessable_entity
            end

            feature_key = parse_feature_key!(raw_feature_key.strip)
          end

          result = Ai::OperatorPurger.new.call(
            school: current_school,
            target_user_id: target_user_id,
            actor: current_user,
            feature_key: feature_key
          )

          if result.ok?
            render json: {
              purge: {
                school_id: result.school_id,
                feature_keys: result.feature_keys,
                counts: result.counts,
                audit_event_id: result.audit_event.id,
                purged_at: result.purged_at.iso8601
              }
            }
          else
            render_purge_error(result.status)
          end
        end

        private

        def render_purge_error(status)
          case status
          when :forbidden
            render_forbidden("Platform owner access required", code: "platform_owner_required")
          when :invalid_user_id
            render json: { error: "user_id must be a positive integer" }, status: :unprocessable_entity
          else
            render json: { error: "Unable to complete operator purge" }, status: :unprocessable_entity
          end
        end
      end
    end
  end
end
