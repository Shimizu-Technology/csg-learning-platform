module Api
  module V1
    module AiGrading
      class SuggestionsController < ApplicationController
        DISMISSABLE_STATUSES = %w[ready insufficient_evidence validation_failed].freeze
        SCOPE_FORBIDDEN_REASONS = %w[
          inactive_school_context
          observer_not_allowed
          actor_school_context_mismatch
          school_not_found
          school_scope_mismatch
          non_csg_school_outside_phase1_scope
          cohort_outside_phase1_pilot_scope
          grader_not_authorized
          missing_feature_approval
          school_switch_disabled
          cohort_not_opted_in
          learner_excluded
          unapproved
          switches_disabled
          permission_revoked
          inactive_school
          school_mismatch
        ].freeze

        self.school_access = :required

        before_action :authenticate_user!
        include AuthenticatedRateLimits
        include GradingSupportSchoolBoundary
        include AiFoundationBoundary
        before_action :require_active_school_context!
        before_action :require_staff!
        before_action :set_submission

        # GET /api/v1/submissions/:submission_id/ai_grading_suggestion
        def show
          scope = Ai::Grading::Phase1ScopeGuard.call(
            school_context: current_school_context,
            actor: current_user,
            submission: @submission
          )
          if scope.denied?
            return render json: {
              error: "AI grading suggestion is not available for this submission",
              code: scope.reason.to_s
            }, status: :forbidden
          end

          now = Time.current
          suggestion = latest_suggestion_for_submission(school_id: scope.school.id)
          if suggestion.nil?
            return render json: { suggestion: nil }
          end
          if suggestion.suppressed?
            return render json: { suggestion: nil, hidden_reason: "suppressed" }
          end
          if suggestion.content_purged? || suggestion.content_expired?(now: now)
            return render json: { suggestion: nil, hidden_reason: "expired" }
          end

          stale_reasons = compute_stale_reasons(suggestion: suggestion, config: scope.config)
          render json: {
            suggestion: serialize_suggestion(
              suggestion,
              stale: stale_reasons.any?,
              stale_reasons: stale_reasons
            )
          }
        end

        # POST /api/v1/submissions/:submission_id/ai_grading_suggestion/preview
        def preview
          attested_excerpt = extract_attested_excerpt
          eligibility = Ai::Grading::EligibilityChecker.call(
            school_context: current_school_context,
            actor: current_user,
            submission: @submission,
            attested_excerpt: attested_excerpt
          )

          if eligibility.ineligible?
            status = forbidden_reason?(eligibility.reason) ? :forbidden : :unprocessable_entity
            return render json: {
              error: "AI grading suggestion is not eligible for this submission",
              code: eligibility.reason.to_s
            }, status: status
          end

          evidence = Ai::Grading::EvidenceBuilder.call(
            submission: @submission,
            config: eligibility.config,
            criteria: eligibility.criteria,
            attested_excerpt: attested_excerpt
          )

          if eligibility.insufficient_evidence?
            return render json: {
              status: "insufficient_evidence",
              safe_reason: eligibility.reason.to_s,
              eligible_for_provider: false,
              submission_type: eligibility.submission_type,
              requires_excerpt_attestation: false,
              screened_payload_digest: nil,
              preview: evidence.preview_payload
            }
          end

          if evidence.blocked?
            return render json: {
              error: "Submission payload could not be screened safely",
              code: "payload_blocked",
              reasons: evidence.block_reasons
            }, status: :unprocessable_entity
          end

          requires_attestation = Ai::Grading::EligibilityChecker::LINK_SUBMISSION_TYPES.include?(eligibility.submission_type) &&
            attested_excerpt.present?

          render json: {
            status: "ok",
            safe_reason: nil,
            eligible_for_provider: true,
            submission_type: eligibility.submission_type,
            requires_excerpt_attestation: requires_attestation,
            screened_payload_digest: evidence.screened_payload_digest,
            preview: evidence.preview_payload
          }
        end

        # POST /api/v1/submissions/:submission_id/ai_grading_suggestion
        def create
          attested_excerpt = extract_attested_excerpt
          attested_excerpt_confirmed = parse_strict_boolean(params[:attested_excerpt_confirmed])
          screened_payload_reviewed = parse_strict_boolean(params[:screened_payload_reviewed])
          screened_payload_digest = scalar_param(:screened_payload_digest)

          result = Ai::Grading::SuggestionGenerator.call(
            school_context: current_school_context,
            actor: current_user,
            submission: @submission,
            attested_excerpt: attested_excerpt,
            attested_excerpt_confirmed: attested_excerpt_confirmed,
            screened_payload_reviewed: screened_payload_reviewed,
            screened_payload_digest: screened_payload_digest
          )

          render_generator_result(result)
        end

        # POST /api/v1/submissions/:submission_id/ai_grading_suggestion/dismiss
        def dismiss
          scope = Ai::Grading::Phase1ScopeGuard.call(
            school_context: current_school_context,
            actor: current_user,
            submission: @submission
          )
          if scope.denied?
            return render json: {
              error: "AI grading suggestion is not available for this submission",
              code: scope.reason.to_s
            }, status: :forbidden
          end

          suggestion = find_dismiss_target(school_id: scope.school.id)
          return render json: { error: "Suggestion not found" }, status: :not_found unless suggestion

          outcome = AiGradingSuggestion.transaction do
            suggestion.lock!
            now = Time.current

            if suggestion.suppressed? || suggestion.content_purged? || suggestion.content_expired?(now: now)
              next { kind: :unprocessable, error: "Suggestion can no longer be dismissed", code: "suggestion_not_dismissable" }
            end

            if suggestion.status == "pending"
              next { kind: :conflict, error: "Suggestion is still generating and cannot be dismissed yet", code: "suggestion_pending" }
            end

            stale_reasons = compute_stale_reasons(suggestion: suggestion, config: scope.config)
            stale = stale_reasons.any?

            if suggestion.dismissed?
              existing_event = AiGradingDecisionEvent
                .where(
                  school_id: scope.school.id,
                  ai_grading_suggestion_id: suggestion.id,
                  grade_disposition: "dismissed",
                  feedback_disposition: "dismissed"
                )
                .order(created_at: :desc, id: :desc)
                .first
              next {
                kind: :ok,
                suggestion: suggestion,
                decision_event: existing_event,
                stale: stale,
                stale_reasons: stale_reasons
              }
            end

            unless DISMISSABLE_STATUSES.include?(suggestion.status)
              next { kind: :unprocessable, error: "Suggestion cannot be dismissed in its current state", code: "suggestion_not_dismissable" }
            end

            previous_status = suggestion.status
            updated_outcome = suggestion.validation_outcome.is_a?(Hash) ? suggestion.validation_outcome.dup : {}
            updated_outcome["dismissed_at"] = now.iso8601
            suggestion.update!(status: "dismissed", validation_outcome: updated_outcome)

            decision_event = AiGradingDecisionEvent.create!(
              school_id: scope.school.id,
              cohort_id: scope.cohort.id,
              submission_id: @submission.id,
              learner_user_id: @submission.user_id,
              actor_user_id: current_user.id,
              ai_grading_suggestion_id: suggestion.id,
              attempt_number: @submission.num_submissions,
              grade_disposition: "dismissed",
              feedback_disposition: "dismissed",
              metadata: {
                "source" => "dismiss_endpoint",
                "stale" => stale,
                "fresh_adoption_credited" => false,
                "suggestion_status_before" => previous_status,
                "recommended_grade" => suggestion.recommended_grade,
                "exercise_config_version" => suggestion.exercise_config_version,
                "model" => suggestion.model,
                "prompt_version" => suggestion.prompt_version,
                "teaching_guide_version" => suggestion.teaching_guide_version
              },
              metadata_expires_at: now + AiGradingDecisionEvent::DEFAULT_METADATA_RETENTION
            )

            {
              kind: :ok,
              suggestion: suggestion,
              decision_event: decision_event,
              stale: stale,
              stale_reasons: stale_reasons
            }
          end

          case outcome[:kind]
          when :conflict
            render json: { error: outcome[:error], code: outcome[:code] }, status: :conflict
          when :unprocessable
            render json: { error: outcome[:error], code: outcome[:code] }, status: :unprocessable_entity
          else
            render json: {
              suggestion: serialize_suggestion(
                outcome[:suggestion],
                stale: outcome[:stale],
                stale_reasons: outcome[:stale_reasons]
              ),
              decision_event: serialize_decision_event(outcome[:decision_event])
            }
          end
        end

        private

        def set_submission
          @submission = current_school_context.scope(Submission)
            .includes(:user, :enrollment, content_block: [ :rubric, { lesson: { curriculum_module: :curriculum } } ])
            .find(params[:submission_id])
        end

        def latest_suggestion_for_submission(school_id:)
          AiGradingSuggestion
            .where(
              school_id: school_id,
              submission_id: @submission.id,
              attempt_number: @submission.num_submissions
            )
            .order(created_at: :desc, id: :desc)
            .first
        end

        def find_dismiss_target(school_id:)
          scope = AiGradingSuggestion.where(
            school_id: school_id,
            submission_id: @submission.id,
            attempt_number: @submission.num_submissions
          )
          requested_id = parse_positive_integer(scalar_param(:suggestion_id))
          if requested_id
            scope.find_by(id: requested_id)
          else
            scope.order(created_at: :desc, id: :desc).first
          end
        end

        def extract_attested_excerpt
          raw = params[:attested_excerpt]
          raw.is_a?(String) ? raw : nil
        end

        def parse_strict_boolean(value)
          value == true || value == "true"
        end

        def forbidden_reason?(reason)
          SCOPE_FORBIDDEN_REASONS.include?(reason.to_s)
        end

        def compute_stale_reasons(suggestion:, config:)
          reasons = []
          reasons << "not_latest_attempt" unless @submission.latest_attempt&.id == @submission.id
          reasons << "exercise_not_approved" unless config.approved_exercise?(@submission.content_block_id)

          block = @submission.content_block
          if block&.runner_config&.[]("enabled") == true
            reasons << "code_runner_enabled"
          end

          pinned_format = block && config.approved_format_for(block.id)
          if block && (pinned_format.blank? || block.submission_type.to_s != pinned_format)
            reasons << "exercise_format_changed"
          end

          unless Ai::Grading::FreshnessFingerprint.fresh?(
            suggestion,
            submission: @submission,
            config: config,
            attested_excerpt: suggestion.attested_excerpt
          )
            reasons << "fingerprint_changed"
          end

          reasons.uniq
        end

        def render_generator_result(result)
          case result.status
          when "ready", "insufficient_evidence", "validation_failed"
            render json: success_generator_payload(result), status: :ok
          when "pending"
            render json: success_generator_payload(result), status: :accepted
          when "ineligible"
            if forbidden_reason?(result.safe_reason)
              render json: { error: "AI grading suggestion is not available for this submission", code: result.safe_reason.to_s }, status: :forbidden
            else
              render json: { error: "AI grading suggestion cannot be generated for this submission", code: result.safe_reason.to_s }, status: :unprocessable_entity
            end
          when "suppressed"
            render json: { error: "AI grading suggestion was suppressed after access changed", code: result.safe_reason.to_s }, status: :forbidden
          when "interrupted", "failed"
            render json: success_generator_payload(result), status: :service_unavailable
          when "unavailable"
            render_unavailable_result(result)
          else
            render json: success_generator_payload(result), status: :service_unavailable
          end
        end

        def success_generator_payload(result)
          payload = {
            status: result.status,
            safe_reason: result.safe_reason,
            coalesced: result.coalesced?,
            suggestion: result.suggestion ? serialize_suggestion(result.suggestion, stale: false, stale_reasons: []) : nil
          }
          payload[:resets_at] = result.resets_at.iso8601 if result.resets_at
          payload[:throttle_scope] = result.throttle_scope if result.throttle_scope
          payload[:block_reasons] = result.block_reasons if result.block_reasons.present?
          payload
        end

        def render_unavailable_result(result)
          if forbidden_reason?(result.safe_reason)
            render json: { error: "AI grading suggestion is not available for this submission", code: result.safe_reason.to_s }, status: :forbidden
          elsif %w[payload_blocked input_bound_exceeded].include?(result.safe_reason)
            body = { error: "Submission cannot be processed for AI grading suggestion", code: result.safe_reason.to_s }
            body[:reasons] = result.block_reasons if result.block_reasons.present?
            render json: body, status: :unprocessable_entity
          elsif %w[rate_limited budget_exceeded rollover_budget_exceeded].include?(result.safe_reason)
            local_resets_at = result.resets_at
            retry_after = local_resets_at ? [ (local_resets_at - Time.current).ceil, 1 ].max : 60
            response.headers["Retry-After"] = retry_after.to_s
            response.headers["X-AI-Grading-Reason"] = result.safe_reason.to_s
            response.headers["X-AI-Grading-Reset-At"] = local_resets_at.iso8601 if local_resets_at
            response.headers["X-AI-Grading-Throttle-Scope"] = result.throttle_scope.to_s if result.throttle_scope.present?
            body = {
              error: "AI grading limit reached; try again later",
              code: result.safe_reason.to_s,
              retry_after: retry_after
            }
            body[:resets_at] = local_resets_at.iso8601 if local_resets_at
            body[:throttle_scope] = result.throttle_scope.to_s if result.throttle_scope.present?
            render json: body, status: :too_many_requests
          else
            render json: success_generator_payload(result), status: :service_unavailable
          end
        end

        def serialize_decision_event(decision_event)
          return nil unless decision_event

          {
            id: decision_event.id,
            ai_grading_suggestion_id: decision_event.ai_grading_suggestion_id,
            attempt_number: decision_event.attempt_number,
            grade_disposition: decision_event.grade_disposition,
            feedback_disposition: decision_event.feedback_disposition,
            created_at: decision_event.created_at.iso8601
          }
        end

        def serialize_suggestion(suggestion, stale:, stale_reasons:)
          {
            id: suggestion.id,
            submission_id: suggestion.submission_id,
            attempt_number: suggestion.attempt_number,
            status: suggestion.status,
            safe_reason: suggestion.safe_reason,
            stale: stale,
            stale_reasons: stale_reasons,
            recommended_grade: suggestion.recommended_grade,
            draft_feedback: suggestion.draft_feedback,
            criterion_ratings: suggestion.criterion_ratings,
            validated_claims: suggestion.validated_claims,
            evidence_segments: suggestion.evidence_segments,
            validation_outcome: suggestion.validation_outcome,
            exercise_config_version: suggestion.exercise_config_version,
            model: suggestion.model,
            prompt_version: suggestion.prompt_version,
            teaching_guide_version: suggestion.teaching_guide_version,
            content_expires_at: suggestion.content_expires_at&.iso8601,
            created_at: suggestion.created_at&.iso8601,
            updated_at: suggestion.updated_at&.iso8601
          }
        end
      end
    end
  end
end
