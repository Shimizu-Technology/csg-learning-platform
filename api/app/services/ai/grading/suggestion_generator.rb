module Ai
  module Grading
    # Bounded synchronous orchestrator for Phase 1 AI grading suggestions.
    #
    # Enforces eligibility, excerpt attestation, deterministic payload screening,
    # freshness coalescing, conservative token/pricing bounds, nonblocking
    # per-process concurrency slot, durable atomic throttles, spend ledger
    # reservation, pre-transport DB recheck, external provider call outside any
    # DB transaction, unconditional usage settlement, post-transmission
    # suppression on revocation, and deterministic evidence validation.
    #
    # Never publishes grades, sends learner notifications, or logs prompts,
    # raw responses, learner identities, or submission content.
    class SuggestionGenerator
      FEATURE_KEY = "grading".freeze
      SWITCH_KEY = Ai::Features.switch_key_for(FEATURE_KEY)
      COALESCABLE_STATUSES = %w[ready insufficient_evidence].freeze

      Result = Data.define(
        :status,
        :safe_reason,
        :suggestion,
        :claim,
        :coalesced,
        :resets_at,
        :throttle_scope,
        :block_reasons
      ) do
        def coalesced? = coalesced == true
      end

      class << self
        attr_writer :client_factory

        def client_factory
          @client_factory ||= -> { Ai::AnthropicClient.new }
        end

        def call(school_context:, actor:, submission:, attested_excerpt: nil,
                 attested_excerpt_confirmed: false,
                 screened_payload_reviewed: false, screened_payload_digest: nil,
                 client: nil, pre_transport_hook: nil, post_transmission_hook: nil,
                 now: nil, price_schedule_version: Ai::Pricing::CURRENT_VERSION)
          new(
            school_context: school_context,
            actor: actor,
            submission: submission,
            attested_excerpt: attested_excerpt,
            attested_excerpt_confirmed: attested_excerpt_confirmed,
            screened_payload_reviewed: screened_payload_reviewed,
            screened_payload_digest: screened_payload_digest,
            client: client,
            pre_transport_hook: pre_transport_hook,
            post_transmission_hook: post_transmission_hook,
            now: now,
            price_schedule_version: price_schedule_version
          ).call
        end
      end

      def initialize(school_context:, actor:, submission:, attested_excerpt: nil,
                     attested_excerpt_confirmed: false,
                     screened_payload_reviewed: false, screened_payload_digest: nil,
                     client: nil, pre_transport_hook: nil, post_transmission_hook: nil,
                     now: nil, price_schedule_version: Ai::Pricing::CURRENT_VERSION)
        @school_context = school_context
        @actor = actor
        @submission = submission
        @attested_excerpt = attested_excerpt
        @attested_excerpt_confirmed = attested_excerpt_confirmed == true
        @screened_payload_reviewed = screened_payload_reviewed == true
        @screened_payload_digest = screened_payload_digest.is_a?(String) ? screened_payload_digest.strip : nil
        @client = client || self.class.client_factory.call
        @pre_transport_hook = pre_transport_hook
        @post_transmission_hook = post_transmission_hook
        @now = now || Time.current
        @price_schedule_version = price_schedule_version
      end

      def call
        # 1. Eligibility & local zero-call short-circuits.
        eligibility = EligibilityChecker.call(
          school_context: @school_context,
          actor: @actor,
          submission: @submission,
          attested_excerpt: @attested_excerpt
        )
        if eligibility.ineligible?
          return build_result(status: "ineligible", safe_reason: eligibility.reason.to_s)
        end
        if eligibility.insufficient_evidence?
          return build_result(status: "insufficient_evidence", safe_reason: eligibility.reason.to_s)
        end

        # 2. Excerpt attestation requirement for link submissions with excerpts.
        has_excerpt = link_submission?(eligibility.submission_type) && present_text?(@attested_excerpt)
        if has_excerpt && !@attested_excerpt_confirmed
          return build_result(status: "ineligible", safe_reason: "excerpt_attestation_required")
        end

        # 3. Deterministic screening of evidence & instructional context.
        evidence = EvidenceBuilder.call(
          submission: @submission,
          config: eligibility.config,
          criteria: eligibility.criteria,
          attested_excerpt: has_excerpt ? @attested_excerpt : nil
        )
        if evidence.blocked?
          return build_result(
            status: "unavailable",
            safe_reason: "payload_blocked",
            block_reasons: evidence.block_reasons
          )
        end

        # 3b. Require explicit screened payload preview review & matching digest.
        if !@screened_payload_reviewed || @screened_payload_digest.blank?
          return build_result(status: "ineligible", safe_reason: "screened_payload_review_required")
        end
        unless ActiveSupport::SecurityUtils.secure_compare(@screened_payload_digest, evidence.screened_payload_digest.to_s)
          return build_result(status: "ineligible", safe_reason: "screened_payload_changed")
        end

        school = School.find(@school_context.school_id)
        cohort = @submission.enrollment.cohort
        config = eligibility.config

        # 4. Freshness fingerprint & coalescing (zero extra provider calls).
        fingerprint = FreshnessFingerprint.compute(
          submission: @submission,
          config: config,
          attested_excerpt: has_excerpt ? @attested_excerpt : nil
        )
        dedupe_key = build_dedupe_key(school: school, fingerprint: fingerprint)

        existing_suggestion = find_fresh_existing_suggestion(
          school: school,
          config: config,
          fingerprint: fingerprint
        )
        if existing_suggestion
          return build_result(
            status: existing_suggestion.status,
            safe_reason: existing_suggestion.safe_reason,
            suggestion: existing_suggestion,
            claim: existing_suggestion.ai_dispatch_claim,
            coalesced: true
          )
        end

        active_claim = Ai::SpendLedger.find_active_dedupe_claim(
          school: school,
          feature_key: FEATURE_KEY,
          dedupe_key: dedupe_key,
          now: @now
        )
        if active_claim
          linked = AiGradingSuggestion.find_by(ai_dispatch_claim_id: active_claim.id)
          return build_result(
            status: "pending",
            safe_reason: "in_flight_coalesced",
            suggestion: linked,
            claim: active_claim,
            coalesced: true
          )
        end

        # 5. Prompt construction & conservative token/byte + pricing bounds.
        prompt = PromptBuilder.call(
          school: school,
          submission: @submission,
          evidence: evidence,
          grading_scale: @submission.grading_scale,
          rubric: eligibility.rubric,
          criteria: eligibility.criteria,
          price_schedule_version: @price_schedule_version
        )
        if prompt.error?
          return build_result(status: "unavailable", safe_reason: prompt.error_code.to_s)
        end

        worst_case_microdollars = begin
          Ai::Pricing.worst_case_microdollars(
            feature_key: FEATURE_KEY,
            max_output_tokens: prompt.max_tokens,
            version: prompt.price_schedule_version,
            model_id: prompt.model_id
          )
        rescue Ai::PricingUnavailableError
          return build_result(status: "unavailable", safe_reason: "pricing_unavailable")
        end

        # 6 & 7. Nonblocking per-process slot before DB throttle/spend writes.
        slot_result = Ai::ProcessSlot.with_slot(feature_key: FEATURE_KEY) do
          execute_within_slot(
            school: school,
            cohort: cohort,
            config: config,
            eligibility: eligibility,
            evidence: evidence,
            prompt: prompt,
            fingerprint: fingerprint,
            dedupe_key: dedupe_key,
            worst_case_microdollars: worst_case_microdollars,
            has_excerpt: has_excerpt
          )
        end

        if slot_result.busy?
          return build_result(status: "unavailable", safe_reason: "process_busy")
        end

        slot_result.value
      end

      private

      def execute_within_slot(school:, cohort:, config:, eligibility:, evidence:, prompt:,
                              fingerprint:, dedupe_key:, worst_case_microdollars:, has_excerpt:)
        throttle_hold_tokens = []
        throttle_holds_committed = false

        begin
          # 6. Hold durable atomic grading throttles (5/min grader, 80/day grader,
          #    20/min school, 3 dispatches per attempt). Holds are ONLY committed
          #    after authorize_transport! succeeds and pending suggestion is created;
          #    all earlier denials/errors release the holds cleanly.
          throttle = hold_grading_throttles!(
            school: school,
            actor_key: "user:#{@actor.id}",
            attempt_key: "submission:#{@submission.id}:attempt:#{@submission.num_submissions}",
            now: @now,
            hold_tokens: throttle_hold_tokens
          )
          if throttle.throttled?
            return build_result(
              status: "unavailable",
              safe_reason: "rate_limited",
              throttle_scope: throttle.scope_type,
              resets_at: school_local_time(throttle.reset_at, school)
            )
          end

          # 8. Reserve worst-case cost & persist one-time AiDispatchClaim.
          reservation = Ai::SpendLedger.reserve_single!(
            school: school,
            feature_key: FEATURE_KEY,
            reserved_microdollars: worst_case_microdollars,
            model_id: prompt.model_id,
            prompt_version: prompt.prompt_version,
            teaching_guide_version: prompt.teaching_guide_version,
            price_schedule_version: prompt.price_schedule_version,
            requester_user: @actor,
            subject_user: @submission.user,
            cohort: cohort,
            dedupe_key: dedupe_key,
            fingerprint: fingerprint,
            school_context: @school_context,
            now: @now
          )
          if reservation.denied?
            if reservation.status == :duplicate_in_flight
              linked = reservation.claim && AiGradingSuggestion.find_by(ai_dispatch_claim_id: reservation.claim.id)
              return build_result(
                status: "pending",
                safe_reason: "in_flight_coalesced",
                suggestion: linked,
                claim: reservation.claim,
                coalesced: true
              )
            end

            return build_result(
              status: "unavailable",
              safe_reason: reservation.status.to_s,
              resets_at: school_local_time(reservation.resets_at, school),
              claim: reservation.claim
            )
          end

          claim = reservation.claim

          # 9. Pre-transport hook + local client preflight + authoritative DB recheck.
          @pre_transport_hook.call(claim) if @pre_transport_hook

          preflight_error = run_client_preflight(prompt: prompt)
          if preflight_error
            released = Ai::SpendLedger.release_unused_allocation!(claim: claim, now: current_time)
            return build_result(
              status: "unavailable",
              safe_reason: preflight_error,
              claim: released.claim || claim.reload
            )
          end

          transport_auth = authorize_pre_transport!(
            claim: claim,
            school: school,
            cohort: cohort,
            fingerprint: fingerprint,
            attested_excerpt: has_excerpt ? @attested_excerpt : nil
          )
          if transport_auth.denied?
            return build_result(
              status: "unavailable",
              safe_reason: transport_auth.status.to_s,
              resets_at: school_local_time(transport_auth.resets_at, school),
              claim: transport_auth.claim
            )
          end

          claim = transport_auth.claim
          dispatched_at = current_time

          suggestion = begin
            AiGradingSuggestion.create!(
              school_id: school.id,
              cohort_id: cohort.id,
              submission_id: @submission.id,
              learner_user_id: @submission.user_id,
              requested_by_user_id: @actor.id,
              ai_dispatch_claim_id: claim.id,
              attempt_number: @submission.num_submissions,
              status: "pending",
              input_fingerprint: fingerprint,
              exercise_config_version: config.config_version,
              model: prompt.model_id,
              prompt_version: prompt.prompt_version,
              teaching_guide_version: prompt.teaching_guide_version,
              price_schedule_version: prompt.price_schedule_version,
              content_expires_at: dispatched_at + content_retention_for(school),
              metadata_expires_at: dispatched_at + AiGradingSuggestion::DEFAULT_METADATA_RETENTION
            )
          rescue StandardError
            released = Ai::SpendLedger.release_unbilled_dispatch!(
              claim: claim,
              reason: "suggestion_create_failed_before_transport",
              now: current_time
            )
            return build_result(
              status: "unavailable",
              safe_reason: "suggestion_create_failed",
              claim: released.claim || claim.reload
            )
          end

          commit_throttle_holds!(throttle_hold_tokens, now: dispatched_at)
          throttle_holds_committed = true

          # 10. Execute provider call outside any DB transaction.
          response = invoke_provider_outside_transaction(prompt: prompt)
          @post_transmission_hook.call(claim) if @post_transmission_hook

          # 11. Post-transmission settlement, revocation suppression, and validation.
          finalize_after_transmission!(
            claim: claim,
            suggestion: suggestion,
            response: response,
            school: school,
            cohort: cohort,
            eligibility: eligibility,
            evidence: evidence,
            fingerprint: fingerprint,
            has_excerpt: has_excerpt,
            dispatched_at: dispatched_at
          )
        ensure
          release_throttle_holds!(throttle_hold_tokens) unless throttle_holds_committed
        end
      end

      def hold_grading_throttles!(school:, actor_key:, attempt_key:, now:, hold_tokens:, limits: Ai::Throttles::GRADING_LIMITS)
        minute_start = now.utc.beginning_of_minute
        minute_window = minute_start.strftime("%Y%m%d%H%M")
        minute_expires = minute_start + 2.minutes

        local_now = now.in_time_zone(school.time_zone)
        day_window = local_now.strftime("%Y-%m-%d")
        day_expires = local_now.end_of_day + 1.second

        checks = [
          {
            scope_type: "actor_day",
            scope_key: actor_key.to_s,
            window_key: day_window,
            limit: limits.fetch(:actor_day),
            expires_at: day_expires
          },
          {
            scope_type: "actor_minute",
            scope_key: actor_key.to_s,
            window_key: minute_window,
            limit: limits.fetch(:actor_minute),
            expires_at: minute_expires
          },
          {
            scope_type: "attempt_dispatch",
            scope_key: attempt_key.to_s,
            window_key: "lifetime",
            limit: limits.fetch(:attempt_dispatch),
            expires_at: now + Ai::Throttles::ATTEMPT_WINDOW_TTL
          },
          {
            scope_type: "school_minute",
            scope_key: "school:#{school.id}",
            window_key: minute_window,
            limit: limits.fetch(:school_minute),
            expires_at: minute_expires
          }
        ].sort_by { |c| [ c[:scope_type], c[:scope_key], c[:window_key] ] }

        last_result = nil
        checks.each do |spec|
          result = Ai::Throttles.hold_quota!(
            school: school,
            feature_key: FEATURE_KEY,
            scope_type: spec[:scope_type],
            scope_key: spec[:scope_key],
            window_key: spec[:window_key],
            limit: spec[:limit],
            expires_at: spec[:expires_at],
            now: now
          )
          return result if result.throttled?

          hold_tokens << result.hold_token if result.hold_token.present?
          last_result = result
        end

        last_result
      end

      def commit_throttle_holds!(hold_tokens, now:)
        hold_tokens.each do |token|
          Ai::Throttles.commit_quota!(hold_token: token, now: now)
        end
      end

      def release_throttle_holds!(hold_tokens)
        return if hold_tokens.empty?

        now = current_time
        hold_tokens.each do |token|
          Ai::Throttles.release_quota!(hold_token: token, now: now)
        rescue StandardError
          nil
        end
      end

      def run_client_preflight(prompt:)
        return nil unless @client.respond_to?(:preflight_check)

        preflight = @client.preflight_check(
          feature_key: FEATURE_KEY,
          messages: prompt.messages,
          system: prompt.system,
          max_tokens: prompt.max_tokens,
          prompt_version: prompt.prompt_version,
          teaching_guide_version: prompt.teaching_guide_version,
          model_id: prompt.model_id,
          price_schedule_version: prompt.price_schedule_version,
          thinking: nil,
          tools: nil
        )
        preflight.error? ? preflight.error_code.to_s : nil
      rescue Ai::EvaluationInProductionError
        "evaluation_mode_forbidden"
      rescue Ai::PricingUnavailableError
        "pricing_unavailable"
      rescue ArgumentError
        "preflight_invalid_request"
      end

      def authorize_pre_transport!(claim:, school:, cohort:, fingerprint:, attested_excerpt:)
        Ai::SpendLedger.authorize_transport!(
          claim: claim,
          school: school,
          school_context: @school_context,
          check_exclusion: true,
          switches_check: -> { fresh_switches_enabled?(school: school, cohort_id: cohort.id) },
          permission_check: -> { fresh_permission_and_config_valid?(school: school, cohort_id: cohort.id) },
          freshness_check: -> { fresh_input_matches?(school: school, fingerprint: fingerprint, attested_excerpt: attested_excerpt) },
          now: current_time
        )
      end

      def invoke_provider_outside_transaction(prompt:)
        @client.create_message(
          feature_key: FEATURE_KEY,
          messages: prompt.messages,
          system: prompt.system,
          max_tokens: prompt.max_tokens,
          prompt_version: prompt.prompt_version,
          teaching_guide_version: prompt.teaching_guide_version,
          model_id: prompt.model_id,
          price_schedule_version: prompt.price_schedule_version,
          thinking: nil,
          tools: nil
        )
      rescue Ai::EvaluationInProductionError
        non_ambiguous_preflight_error_response(prompt: prompt, error_code: :evaluation_mode_forbidden)
      rescue Ai::PricingUnavailableError
        non_ambiguous_preflight_error_response(prompt: prompt, error_code: :pricing_unavailable)
      rescue ArgumentError
        non_ambiguous_preflight_error_response(prompt: prompt, error_code: :preflight_invalid_request)
      rescue StandardError
        Ai::AnthropicClient::Response.new(
          status: :error,
          error_code: :transport_error,
          http_status: nil,
          provider_request_id: nil,
          model_id: prompt.model_id,
          content_text: nil,
          usage: nil,
          ambiguous: true,
          estimated_input_tokens: prompt.estimated_input_tokens,
          serialized_bytesize: prompt.serialized_bytesize,
          prompt_version: prompt.prompt_version,
          teaching_guide_version: prompt.teaching_guide_version
        )
      end

      def non_ambiguous_preflight_error_response(prompt:, error_code:)
        Ai::AnthropicClient::Response.new(
          status: :error,
          error_code: error_code,
          http_status: nil,
          provider_request_id: nil,
          model_id: prompt.model_id,
          content_text: nil,
          usage: nil,
          ambiguous: false,
          estimated_input_tokens: prompt.estimated_input_tokens,
          serialized_bytesize: prompt.serialized_bytesize,
          prompt_version: prompt.prompt_version,
          teaching_guide_version: prompt.teaching_guide_version
        )
      end

      def finalize_after_transmission!(claim:, suggestion:, response:, school:, cohort:,
                                       eligibility:, evidence:, fingerprint:, has_excerpt:, dispatched_at:)
        finish_now = current_time

        if response.error?
          if response.ambiguous?
            hold_result = Ai::SpendLedger.mark_ambiguous_hold!(
              claim: claim,
              provider_request_id: response.provider_request_id,
              now: finish_now
            )
            reason = "provider_#{response.error_code || 'interrupted'}"
            update_suggestion_if_pending!(
              suggestion,
              status: "interrupted",
              safe_reason: reason,
              provider_request_id: response.provider_request_id
            )
            return build_result(
              status: suggestion.status,
              safe_reason: suggestion.safe_reason || reason,
              suggestion: visible_suggestion_or_nil(suggestion),
              claim: hold_result.claim || claim.reload
            )
          else
            reason = "provider_#{response.error_code || 'error'}"
            released = Ai::SpendLedger.release_unbilled_dispatch!(
              claim: claim,
              reason: "#{reason}_#{response.http_status || 'unknown'}",
              now: finish_now
            )
            update_suggestion_if_pending!(
              suggestion,
              status: "failed",
              safe_reason: reason,
              provider_request_id: response.provider_request_id
            )
            return build_result(
              status: suggestion.status,
              safe_reason: suggestion.safe_reason || reason,
              suggestion: visible_suggestion_or_nil(suggestion),
              claim: released.claim || claim.reload
            )
          end
        end

        # Always settle once from complete provider usage BEFORE validation or
        # post-transmission revocation handling.
        settlement = Ai::SpendLedger.settle!(
          claim: claim,
          usage: response.usage,
          provider_request_id: response.provider_request_id,
          now: finish_now
        )
        if settlement.denied? && settlement.status != :already_settled
          hold_result = Ai::SpendLedger.mark_ambiguous_hold!(
            claim: claim,
            provider_request_id: response.provider_request_id,
            now: finish_now
          )
          reason = "settlement_#{settlement.status || 'failed'}"
          Rails.logger.warn(
            "[Ai::Grading::SuggestionGenerator] settlement_denied reason=#{settlement.status || 'unknown'} " \
            "claim_id=#{claim.id} suggestion_id=#{suggestion.id}"
          )
          update_suggestion_if_pending!(
            suggestion,
            status: "interrupted",
            safe_reason: reason,
            provider_request_id: response.provider_request_id,
            evidence_segments: [],
            attested_excerpt: nil,
            attested_excerpt_confirmed_at: nil,
            validated_claims: [],
            criterion_ratings: [],
            recommended_grade: nil,
            draft_feedback: nil,
            validation_outcome: { "settlement_denied_reason" => settlement.status.to_s }
          )
          return build_result(
            status: suggestion.status,
            safe_reason: suggestion.safe_reason || reason,
            suggestion: visible_suggestion_or_nil(suggestion),
            claim: hold_result.claim || claim.reload
          )
        end
        settled_claim = settlement.claim || claim.reload

        # Post-transmission revocation / freshness recheck from DB.
        post_failure = post_transmission_revocation_reason(
          school: school,
          cohort_id: cohort.id,
          fingerprint: fingerprint,
          attested_excerpt: has_excerpt ? @attested_excerpt : nil
        )
        if post_failure
          safe_reason = "post_transmission_#{post_failure}"
          update_suggestion_if_pending!(
            suggestion,
            status: "suppressed",
            safe_reason: safe_reason,
            provider_request_id: response.provider_request_id,
            suppressed_at: finish_now,
            content_purged_at: finish_now,
            evidence_segments: [],
            attested_excerpt: nil,
            attested_excerpt_confirmed_at: nil,
            validated_claims: [],
            criterion_ratings: [],
            recommended_grade: nil,
            draft_feedback: nil,
            validation_outcome: { "suppressed_reason" => post_failure.to_s }
          )
          return build_result(
            status: "suppressed",
            safe_reason: safe_reason,
            suggestion: nil,
            claim: settled_claim
          )
        end

        # Deterministic server-side evidence validation & grade derivation.
        validation = EvidenceValidator.call(
          raw_content: response.content_text,
          evidence_segments: evidence.evidence_segments,
          submission_type: eligibility.submission_type,
          config: eligibility.config,
          criteria: eligibility.criteria,
          grading_scale: @submission.grading_scale
        )

        update_suggestion_if_pending!(
          suggestion,
          status: validation.status,
          safe_reason: validation.safe_reason,
          provider_request_id: response.provider_request_id,
          evidence_segments: evidence.persisted_evidence_segments,
          attested_excerpt: has_excerpt ? @attested_excerpt : nil,
          attested_excerpt_confirmed_at: has_excerpt ? dispatched_at : nil,
          validated_claims: validation.validated_claims,
          criterion_ratings: validation.criterion_ratings,
          recommended_grade: validation.recommended_grade,
          draft_feedback: validation.draft_feedback,
          validation_outcome: validation.validation_outcome
        )

        build_result(
          status: suggestion.status,
          safe_reason: suggestion.safe_reason,
          suggestion: visible_suggestion_or_nil(suggestion),
          claim: settled_claim
        )
      end

      def update_suggestion_if_pending!(suggestion, **attributes)
        updated = false
        suggestion.with_lock do
          if suggestion.status == "pending"
            suggestion.update!(**attributes)
            updated = true
          end
        end
        updated
      end

      def visible_suggestion_or_nil(suggestion)
        return nil if suggestion.nil? || suggestion.suppressed? || suggestion.content_purged?

        suggestion
      end

      def school_local_time(time, school)
        return nil unless time
        return time unless school&.time_zone.present?

        time.in_time_zone(school.time_zone)
      end

      def fresh_switches_enabled?(school:, cohort_id:)
        ActiveRecord::Base.uncached do
          fresh_setting = load_fresh_school_setting(school.id)
          fresh_school_features = FeatureSwitches.for_setting(
            fresh_setting,
            school_id: school.id,
            school_slug: school.slug
          )
          return false unless fresh_school_features[SWITCH_KEY] == true

          fresh_cohort = Cohort.find_by(id: cohort_id, school_id: school.id)
          return false unless fresh_cohort

          FeatureSwitches.enabled?(SWITCH_KEY, cohort: fresh_cohort, school: fresh_school_features)
        end
      end

      def fresh_permission_and_config_valid?(school:, cohort_id:)
        ActiveRecord::Base.uncached do
          fresh_actor = User.find_by(id: @actor.id)
          return false unless fresh_actor && !fresh_actor.archived?

          fresh_context = SchoolContext.for_school(fresh_actor, school.id)
          return false unless fresh_context&.staff? && !fresh_context.observer?

          fresh_cohort = Cohort.find_by(id: cohort_id, school_id: school.id)
          return false unless fresh_cohort
          return false unless fresh_actor.can_teach_cohort?(fresh_cohort, context: fresh_context)

          fresh_config = AiGradingExerciseConfig.find_by(school_id: school.id)
          return false unless fresh_config&.pilot_cohort_id == fresh_cohort.id
          return false unless fresh_config.approved_exercise?(@submission.content_block_id)

          fresh_block = ContentBlock.find_by(id: @submission.content_block_id, school_id: school.id)
          return false unless fresh_block&.gradable_work_block?
          return false if fresh_block.runner_config["enabled"] == true

          pinned_format = fresh_config.approved_format_for(fresh_block.id)
          return false if pinned_format.blank? || fresh_block.submission_type.to_s != pinned_format

          true
        end
      end

      def fresh_input_matches?(school:, fingerprint:, attested_excerpt:)
        ActiveRecord::Base.uncached do
          fresh_submission = Submission
            .includes(:enrollment, content_block: [ :rubric, { lesson: { curriculum_module: :curriculum } } ])
            .find_by(id: @submission.id, school_id: school.id)
          return false unless fresh_submission
          return false unless fresh_submission.latest_attempt&.id == fresh_submission.id

          fresh_config = AiGradingExerciseConfig.find_by(school_id: school.id)
          return false unless fresh_config

          computed = FreshnessFingerprint.compute(
            submission: fresh_submission,
            config: fresh_config,
            attested_excerpt: attested_excerpt
          )
          ActiveSupport::SecurityUtils.secure_compare(computed, fingerprint)
        end
      end

      def post_transmission_revocation_reason(school:, cohort_id:, fingerprint:, attested_excerpt:)
        ActiveRecord::Base.uncached do
          return :inactive_school unless SchoolContext.enabled? && SchoolContext.active_slugs.include?(school.slug)
          return :unapproved unless AiFeatureApproval.for_school_feature(school.id, FEATURE_KEY).active.exists?

          if AiLearnerExclusion.for_school_feature(school.id, FEATURE_KEY).active.exists?(user_id: @submission.user_id)
            return :learner_excluded
          end

          return :switches_disabled unless fresh_switches_enabled?(school: school, cohort_id: cohort_id)
          return :permission_revoked unless fresh_permission_and_config_valid?(school: school, cohort_id: cohort_id)
          return :stale_input unless fresh_input_matches?(school: school, fingerprint: fingerprint, attested_excerpt: attested_excerpt)

          nil
        end
      end

      def load_fresh_school_setting(school_id)
        if school_id == School::CSG_ID
          SchoolSetting.find_by(id: 1, school_id: [ school_id, nil ])
        else
          SchoolSetting.find_by(school_id: school_id)
        end
      end

      def find_fresh_existing_suggestion(school:, config:, fingerprint:)
        AiGradingSuggestion
          .where(
            school_id: school.id,
            submission_id: @submission.id,
            attempt_number: @submission.num_submissions,
            input_fingerprint: fingerprint,
            exercise_config_version: config.config_version,
            status: COALESCABLE_STATUSES,
            suppressed_at: nil,
            content_purged_at: nil
          )
          .where("content_expires_at > ?", @now)
          .order(created_at: :desc, id: :desc)
          .first
      end

      def build_dedupe_key(school:, fingerprint:)
        "grading:s#{school.id}:sub#{@submission.id}:a#{@submission.num_submissions}:#{fingerprint}"
      end

      def content_retention_for(_school)
        AiGradingSuggestion::DEFAULT_CONTENT_RETENTION
      end

      def link_submission?(submission_type)
        EligibilityChecker::LINK_SUBMISSION_TYPES.include?(submission_type.to_s)
      end

      def present_text?(value)
        return false unless value.is_a?(String)
        return true unless value.valid_encoding?

        !Submission.blank_feedback?(value)
      end

      def current_time
        Time.current
      end

      def build_result(status:, safe_reason: nil, suggestion: nil, claim: nil, coalesced: false,
                       resets_at: nil, throttle_scope: nil, block_reasons: [])
        Result.new(
          status: status,
          safe_reason: safe_reason,
          suggestion: suggestion,
          claim: claim,
          coalesced: coalesced,
          resets_at: resets_at,
          throttle_scope: throttle_scope,
          block_reasons: block_reasons
        )
      end
    end
  end
end
