module Api
  module V1
    module AiFoundation
      class BudgetsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_school_admin_or_platform_owner!, only: %i[index]
        before_action :require_ai_platform_owner!, only: %i[update]

        # GET /api/v1/ai_foundation/budgets
        def index
          scope = current_school_context.scope(AiFeatureBudget)
          scope = scope.where.not(feature_key: "study_helper") unless PlatformOwner.granted_to?(current_user)
          rows = scope.order(:feature_key).to_a
          render json: { budgets: rows.map { |row| budget_json(row) } }
        end

        # PUT /api/v1/ai_foundation/budgets/:feature_key
        def update
          feature_key = parse_feature_key!(params[:feature_key])
          monthly_limit_provided = params.key?(:monthly_limit_microdollars) && !params[:monthly_limit_microdollars].nil?
          monthly_limit = nil
          if monthly_limit_provided
            monthly_limit = parse_non_negative_integer(params[:monthly_limit_microdollars])
            unless monthly_limit
              return render json: { error: "monthly_limit_microdollars must be a non-negative integer" }, status: :unprocessable_entity
            end
          end

          warning_bps_provided = params.key?(:warning_threshold_bps) && !params[:warning_threshold_bps].nil?
          warning_bps = nil
          if warning_bps_provided
            warning_bps = parse_non_negative_integer(params[:warning_threshold_bps])
            unless warning_bps && warning_bps <= 10_000
              return render json: { error: "warning_threshold_bps must be an integer between 0 and 10000" }, status: :unprocessable_entity
            end
          end

          dispatch_paused_provided = params.key?(:dispatch_paused) && !params[:dispatch_paused].nil?
          dispatch_paused = nil
          if dispatch_paused_provided
            raw_paused = params[:dispatch_paused]
            unless raw_paused == true || raw_paused == false
              return render json: { error: "dispatch_paused must be a boolean" }, status: :unprocessable_entity
            end
            dispatch_paused = raw_paused
          end

          unless monthly_limit_provided || dispatch_paused_provided || warning_bps_provided
            return render json: { error: "monthly_limit_microdollars must be a non-negative integer" }, status: :unprocessable_entity
          end

          now = Time.current
          missing_initial_limit = false
          budget = AiFeatureBudget.transaction do
            School.lock("FOR NO KEY UPDATE").find(current_school_context.school_id)
            record = current_school_context.scope(AiFeatureBudget).lock("FOR UPDATE").find_by(feature_key: feature_key)
            if record.nil? && !monthly_limit_provided
              missing_initial_limit = true
              next nil
            end

            before_limit = record&.monthly_limit_microdollars
            before_bps = record&.warning_threshold_bps
            before_dispatch_paused = record&.dispatch_paused
            created = record.nil?

            record ||= AiFeatureBudget.new(
              school_id: current_school_context.school_id,
              feature_key: feature_key,
              warning_threshold_bps: AiFeatureBudget::DEFAULT_WARNING_THRESHOLD_BPS
            )
            record.monthly_limit_microdollars = monthly_limit if monthly_limit_provided
            record.warning_threshold_bps = warning_bps if warning_bps_provided
            if dispatch_paused_provided
              if dispatch_paused
                record.dispatch_paused = true
                record.dispatch_paused_at = now
                record.dispatch_pause_reason = scalar_param(:dispatch_pause_reason).presence || "manual_pause"
              else
                record.dispatch_paused = false
                record.dispatch_paused_at = nil
                record.dispatch_pause_reason = nil
              end
            end
            record.updated_by_user_id = current_user.id
            record.save!

            AiAuditEvent.create!(
              school_id: current_school_context.school_id,
              feature_key: feature_key,
              event_type: "budget_updated",
              actor_user_id: current_user.id,
              payload_meta: {
                "budget_id" => record.id,
                "created" => created,
                "before_monthly_limit_microdollars" => before_limit,
                "after_monthly_limit_microdollars" => record.monthly_limit_microdollars,
                "before_warning_threshold_bps" => before_bps,
                "after_warning_threshold_bps" => record.warning_threshold_bps,
                "before_dispatch_paused" => before_dispatch_paused,
                "after_dispatch_paused" => record.dispatch_paused
              },
              expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
              created_at: now
            )

            record
          end

          if missing_initial_limit
            return render json: { error: "monthly_limit_microdollars must be a non-negative integer" }, status: :unprocessable_entity
          end

          render json: { budget: budget_json(budget) }
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        private

        def budget_json(record)
          {
            id: record.id,
            school_id: record.school_id,
            feature_key: record.feature_key,
            monthly_limit_microdollars: record.monthly_limit_microdollars,
            warning_threshold_bps: record.warning_threshold_bps,
            dispatch_paused: record.dispatch_paused,
            dispatch_paused_at: record.dispatch_paused_at&.iso8601,
            dispatch_pause_reason: record.dispatch_pause_reason,
            updated_by_user_id: record.updated_by_user_id,
            created_at: record.created_at.iso8601,
            updated_at: record.updated_at.iso8601
          }
        end
      end
    end
  end
end
