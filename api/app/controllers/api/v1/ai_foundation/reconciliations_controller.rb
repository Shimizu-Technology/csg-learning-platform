module Api
  module V1
    module AiFoundation
      class ReconciliationsController < ApplicationController
        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_ai_platform_owner!

        # POST /api/v1/ai_foundation/reconciliations
        def create
          claim = find_scoped_claim
          return if performed?

          actual_microdollars = parse_non_negative_integer(params[:actual_microdollars])
          unless actual_microdollars
            return render json: { error: "actual_microdollars must be a non-negative integer" }, status: :unprocessable_entity
          end

          result = Ai::SpendLedger.reconcile!(
            claim: claim,
            actor: current_user,
            actual_microdollars: actual_microdollars,
            note: params[:note],
            provider_request_id: scalar_param(:provider_request_id)
          )

          if result.ok?
            render json: {
              claim: claim_summary_json(result.claim),
              ledger: ledger_summary_json(result.ledger)
            }
          else
            render_reconcile_error(result.status)
          end
        end

        private

        def find_scoped_claim
          scope = current_school_context.scope(AiDispatchClaim)
          token = scalar_param(:claim_token)
          if token.present?
            claim = scope.find_by(claim_token: token)
            raise ActiveRecord::RecordNotFound unless claim

            return claim
          end

          claim_id = parse_positive_integer(params[:claim_id])
          if claim_id
            return scope.find(claim_id)
          end

          render json: { error: "claim_token or claim_id is required" }, status: :unprocessable_entity
          nil
        end

        def render_reconcile_error(status)
          case status
          when :forbidden
            render_forbidden("Platform owner access required", code: "platform_owner_required")
          when :claim_not_found
            render json: { error: "Not found" }, status: :not_found
          when :invalid_amount
            render json: { error: "actual_microdollars must be a non-negative integer" }, status: :unprocessable_entity
          when :missing_note
            render json: { error: "note is required" }, status: :unprocessable_entity
          when :invalid_state
            render json: { error: "Claim must be in ambiguous_hold status to reconcile" }, status: :unprocessable_entity
          else
            render json: { error: "Unable to reconcile claim" }, status: :unprocessable_entity
          end
        end

        def claim_summary_json(claim)
          {
            id: claim.id,
            school_id: claim.school_id,
            feature_key: claim.feature_key,
            claim_token: claim.claim_token,
            billing_month: claim.billing_month,
            status: claim.status,
            reserved_microdollars: claim.reserved_microdollars,
            settled_microdollars: claim.settled_microdollars,
            provider_request_id: claim.provider_request_id,
            reconciled_by_user_id: claim.reconciled_by_user_id,
            reconciled_at: claim.reconciled_at&.iso8601,
            reconciliation_note: claim.reconciliation_note
          }
        end

        def ledger_summary_json(ledger)
          {
            school_id: ledger.school_id,
            feature_key: ledger.feature_key,
            billing_month: ledger.billing_month,
            settled_microdollars: ledger.settled_microdollars,
            held_microdollars: ledger.held_microdollars
          }
        end
      end
    end
  end
end
