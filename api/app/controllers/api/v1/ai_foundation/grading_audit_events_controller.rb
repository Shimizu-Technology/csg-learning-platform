module Api
  module V1
    module AiFoundation
      # School-scoped minimized staff audit read endpoint for AI grading
      # decision events and suggestion/claim usage metadata.
      #
      # Explicitly strips ALL learner work, excerpts, quotes, draft feedback,
      # learner identity strings, and secret tokens (never exposes claim_token).
      class GradingAuditEventsController < ApplicationController
        DEFAULT_LIMIT = 50
        MAX_LIMIT = 100

        SAFE_DECISION_META_KEYS = %w[
          source
          stale
          stale_confirmed
          fresh_adoption_credited
          final_grade
          recommended_grade
          suggestion_status
          suggestion_status_before
          exercise_config_version
          model
          prompt_version
          teaching_guide_version
        ].freeze

        SAFE_VALIDATION_OUTCOME_KEYS = %w[
          some_evidence_unverified
          verified_criterion_count
          total_criterion_count
          missing_criterion_ids
          verified_claim_count
          dropped_claim_count
          dropped_quote_count
          dropped_rating_count
          dropped_feedback_sentence_count
          rejection_reasons
          suppressed_reason
          settlement_denied_reason
          dismissed_at
        ].freeze

        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_school_admin_or_platform_owner!

        # GET /api/v1/ai_foundation/grading_audit_events
        def index
          now = Time.current
          limit = requested_limit
          submission_id = parse_positive_integer(scalar_param(:submission_id))
          cohort_id = parse_positive_integer(scalar_param(:cohort_id))

          events_scope = current_school_context.scope(AiGradingDecisionEvent)
            .where("metadata_expires_at > ?", now)
          suggestions_scope = current_school_context.scope(AiGradingSuggestion)
            .includes(:ai_dispatch_claim)
            .where("metadata_expires_at > ?", now)

          if submission_id
            events_scope = events_scope.where(submission_id: submission_id)
            suggestions_scope = suggestions_scope.where(submission_id: submission_id)
          end
          if cohort_id
            events_scope = events_scope.where(cohort_id: cohort_id)
            suggestions_scope = suggestions_scope.where(cohort_id: cohort_id)
          end

          events = events_scope.order(created_at: :desc, id: :desc).limit(limit).to_a
          suggestions = suggestions_scope.order(created_at: :desc, id: :desc).limit(limit).to_a

          render json: {
            decision_events: events.map { |event| decision_event_json(event) },
            suggestions: suggestions.map { |suggestion| suggestion_meta_json(suggestion) }
          }
        end

        private

        def requested_limit
          parsed = parse_positive_integer(scalar_param(:limit))
          parsed ? [ parsed, MAX_LIMIT ].min : DEFAULT_LIMIT
        end

        def decision_event_json(event)
          meta = event.metadata.is_a?(Hash) ? event.metadata.slice(*SAFE_DECISION_META_KEYS) : {}
          {
            id: event.id,
            school_id: event.school_id,
            cohort_id: event.cohort_id,
            submission_id: event.submission_id,
            learner_user_id: event.learner_user_id,
            actor_user_id: event.actor_user_id,
            ai_grading_suggestion_id: event.ai_grading_suggestion_id,
            attempt_number: event.attempt_number,
            grade_disposition: event.grade_disposition,
            feedback_disposition: event.feedback_disposition,
            metadata: meta,
            metadata_expires_at: event.metadata_expires_at.iso8601,
            created_at: event.created_at.iso8601
          }
        end

        def suggestion_meta_json(suggestion)
          claim = suggestion.ai_dispatch_claim
          outcome = suggestion.validation_outcome.is_a?(Hash) ? suggestion.validation_outcome.slice(*SAFE_VALIDATION_OUTCOME_KEYS) : {}
          {
            id: suggestion.id,
            school_id: suggestion.school_id,
            cohort_id: suggestion.cohort_id,
            submission_id: suggestion.submission_id,
            learner_user_id: suggestion.learner_user_id,
            requested_by_user_id: suggestion.requested_by_user_id,
            ai_dispatch_claim_id: suggestion.ai_dispatch_claim_id,
            attempt_number: suggestion.attempt_number,
            status: suggestion.status,
            safe_reason: suggestion.safe_reason,
            exercise_config_version: suggestion.exercise_config_version,
            model: suggestion.model,
            prompt_version: suggestion.prompt_version,
            teaching_guide_version: suggestion.teaching_guide_version,
            price_schedule_version: suggestion.price_schedule_version,
            provider_request_id: suggestion.provider_request_id,
            recommended_grade: suggestion.recommended_grade,
            validation_outcome: outcome,
            content_expires_at: suggestion.content_expires_at&.iso8601,
            content_purged_at: suggestion.content_purged_at&.iso8601,
            metadata_expires_at: suggestion.metadata_expires_at.iso8601,
            suppressed_at: suggestion.suppressed_at&.iso8601,
            created_at: suggestion.created_at.iso8601,
            claim_usage: claim && {
              id: claim.id,
              status: claim.status,
              billing_month: claim.billing_month,
              reserved_microdollars: claim.reserved_microdollars,
              settled_microdollars: claim.settled_microdollars,
              input_tokens: claim.input_tokens,
              cache_write_tokens: claim.cache_write_tokens,
              cache_read_tokens: claim.cache_read_tokens,
              output_tokens: claim.output_tokens,
              transmitted_at: claim.transmitted_at&.iso8601,
              settled_at: claim.settled_at&.iso8601
            }
          }
        end
      end
    end
  end
end
