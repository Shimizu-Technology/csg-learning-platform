module Ai
  # Durable, school- and feature-scoped spend ledger, reservations, 2-call turn
  # envelopes, transport authorization with school-local month rollover, crash
  # recovery, idempotent settlement, and owner-only reconciliation.
  # Uses row-level FOR UPDATE locks only (Neon transaction-pooler safe; zero
  # session advisory locks).
  class SpendLedger
    DEFAULT_DEDUPE_GRACE_SECONDS = 15
    UUID_FORMAT = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
    BUDGET_WARNING_PATH = "/admin/settings".freeze
    FEATURE_LABELS = {
      "grading" => "AI grading assistant",
      "study_helper" => "AI study helper"
    }.freeze

    Result = Data.define(:ok, :status, :claim, :claims, :ledger, :resets_at) do
      def ok? = ok == true
      def denied? = !ok?
    end

    class << self
      def billing_month_for(school, at: Time.current)
        at.in_time_zone(school.time_zone).strftime("%Y-%m")
      end

      def next_billing_month_reset_at(school, at: Time.current)
        at.in_time_zone(school.time_zone).next_month.beginning_of_month
      end

      def find_active_dedupe_claim(school:, feature_key:, dedupe_key:, now: Time.current)
        return nil unless school && Ai::Features.valid?(feature_key) && dedupe_key.present?

        AiDispatchClaim.for_school_feature(school.id, feature_key)
          .active_dedupe(now: now)
          .find_by(dedupe_key: dedupe_key)
      end

      def reserve_single!(school:, feature_key:, reserved_microdollars:, model_id: Ai::AnthropicClient::MODEL_ID,
                          prompt_version:, teaching_guide_version: nil,
                          price_schedule_version: Ai::Pricing::CURRENT_VERSION,
                          requester_user: nil, subject_user: nil, cohort: nil,
                          dedupe_key: nil, dedupe_ttl: nil, fingerprint: nil,
                          turn_envelope_id: nil, school_context: nil, now: Time.current)
        result = reserve_turn_envelope!(
          school: school,
          feature_key: feature_key,
          allocations: [ reserved_microdollars ],
          model_id: model_id,
          prompt_version: prompt_version,
          teaching_guide_version: teaching_guide_version,
          price_schedule_version: price_schedule_version,
          requester_user: requester_user,
          subject_user: subject_user,
          cohort: cohort,
          dedupe_key: dedupe_key,
          dedupe_ttl: dedupe_ttl,
          fingerprint: fingerprint,
          turn_envelope_id: turn_envelope_id,
          school_context: school_context,
          now: now
        )
        Result.new(
          ok: result.ok,
          status: result.status,
          claim: result.claim || result.claims&.first,
          claims: result.claims,
          ledger: result.ledger,
          resets_at: result.resets_at
        )
      end

      def reserve_turn_envelope!(school:, feature_key:, allocations:, model_id: Ai::AnthropicClient::MODEL_ID,
                                 prompt_version:, teaching_guide_version: nil,
                                 price_schedule_version: Ai::Pricing::CURRENT_VERSION,
                                 requester_user: nil, subject_user: nil, cohort: nil,
                                 dedupe_key: nil, dedupe_ttl: nil, fingerprint: nil,
                                 turn_envelope_id: nil, school_context: nil, now: Time.current)
        precheck = validate_scope_and_feature(school: school, feature_key: feature_key, school_context: school_context)
        return precheck if precheck

        normalized_feature = feature_key.to_s
        if cohort && cohort.school_id != school.id
          return denied(:school_mismatch)
        end

        normalized_allocations = normalize_allocations(
          allocations: allocations,
          default_model_id: model_id,
          default_prompt_version: prompt_version,
          default_teaching_guide_version: teaching_guide_version,
          default_price_schedule_version: price_schedule_version
        )
        return denied(:invalid_allocations) unless normalized_allocations

        resolved_turn_envelope_id = resolve_turn_envelope_id(turn_envelope_id)
        return denied(:invalid_turn_envelope_id) unless resolved_turn_envelope_id

        # Fail closed on missing/unverified pricing schedule before any ledger mutation.
        begin
          normalized_allocations.each do |alloc|
            Ai::Pricing.schedule_for(version: alloc[:price_schedule_version], model_id: alloc[:model_id])
          end
        rescue Ai::PricingUnavailableError
          return denied(:pricing_unavailable)
        end

        unless AiFeatureApproval.for_school_feature(school.id, normalized_feature).active.exists?
          return denied(:unapproved)
        end

        budget = AiFeatureBudget.for_school_feature(school.id, normalized_feature).first
        return denied(:missing_budget) unless budget
        return denied(:dispatch_paused) if budget.dispatch_paused?

        if dedupe_key.present?
          dedupe_result = handle_existing_dedupe!(
            school: school,
            feature_key: normalized_feature,
            dedupe_key: dedupe_key,
            now: now
          )
          return dedupe_result if dedupe_result
        end

        billing_month = billing_month_for(school, at: now)
        total_reserve = normalized_allocations.sum { |alloc| alloc[:reserved_microdollars] }
        ttl_seconds = dedupe_ttl || (Ai::AnthropicClient.provider_timeout_seconds + DEFAULT_DEDUPE_GRACE_SECONDS)
        dedupe_expires_at = now + ttl_seconds

        AiSpendLedger.transaction(requires_new: true) do
          # Re-verify approval inside the reservation transaction.
          unless AiFeatureApproval.for_school_feature(school.id, normalized_feature).active.exists?
            return denied(:unapproved)
          end

          if !turn_envelope_id.nil? && AiDispatchClaim.exists?(turn_envelope_id: resolved_turn_envelope_id)
            return denied(:duplicate_turn_envelope)
          end

          ledger = upsert_and_lock_ledger!(
            school_id: school.id,
            feature_key: normalized_feature,
            billing_month: billing_month,
            now: now
          )

          # Read budget fresh AFTER locking the ledger row (ledger -> budget order)
          # so concurrent cap reductions or pauses committed before the ledger lock
          # are enforced without risking lock-order inversion deadlocks.
          current_budget = AiFeatureBudget.for_school_feature(school.id, normalized_feature)
            .lock("FOR SHARE").first
          return denied(:missing_budget) unless current_budget
          return denied(:dispatch_paused) if current_budget.dispatch_paused?

          if ledger.settled_microdollars + ledger.held_microdollars + total_reserve > current_budget.monthly_limit_microdollars
            return Result.new(
              ok: false,
              status: :budget_exceeded,
              claim: nil,
              claims: [],
              ledger: ledger,
              resets_at: next_billing_month_reset_at(school, at: now)
            )
          end

          ledger.held_microdollars += total_reserve
          maybe_emit_budget_warning!(ledger: ledger, budget: current_budget, now: now)
          ledger.save!

          claims = normalized_allocations.each_with_index.map do |alloc, idx|
            allocation_index = idx + 1
            AiDispatchClaim.create!(
              school_id: school.id,
              feature_key: normalized_feature,
              turn_envelope_id: resolved_turn_envelope_id,
              allocation_index: allocation_index,
              claim_token: SecureRandom.uuid,
              billing_month: billing_month,
              status: "reserved",
              requester_user_id: requester_user&.id,
              subject_user_id: subject_user&.id,
              cohort_id: cohort&.id,
              dedupe_key: allocation_index == 1 ? dedupe_key.presence : nil,
              dedupe_expires_at: dedupe_expires_at,
              fingerprint: fingerprint,
              model_id: alloc[:model_id],
              prompt_version: alloc[:prompt_version],
              teaching_guide_version: alloc[:teaching_guide_version],
              price_schedule_version: alloc[:price_schedule_version],
              reserved_microdollars: alloc[:reserved_microdollars],
              metadata_expires_at: now + AiDispatchClaim::DEFAULT_METADATA_RETENTION
            )
          end

          Result.new(
            ok: true,
            status: :reserved,
            claim: claims.first,
            claims: claims,
            ledger: ledger,
            resets_at: nil
          )
        end
      rescue ActiveRecord::RecordNotUnique => error
        if active_dedupe_conflict?(error)
          existing = find_active_dedupe_claim(
            school: school,
            feature_key: normalized_feature,
            dedupe_key: dedupe_key,
            now: now
          )
          Result.new(ok: false, status: :duplicate_in_flight, claim: existing, claims: [], ledger: nil, resets_at: nil)
        elsif turn_envelope_conflict?(error)
          denied(:duplicate_turn_envelope)
        else
          raise
        end
      rescue ActiveRecord::RecordInvalid => error
        raise unless duplicate_turn_envelope_validation_error?(error)

        denied(:duplicate_turn_envelope)
      end

      # Short DB admission transaction immediately before HTTP transport.
      # Re-verifies approval, scope, switches/permission/exclusion/freshness
      # callbacks, handles school-local month rollover atomically without
      # double-charging, and commits reserved -> dispatched before returning.
      def authorize_transport!(claim: nil, claim_token: nil, school:, school_context: nil,
                               switches_check: nil, permission_check: nil, freshness_check: nil,
                               check_exclusion: true, now: Time.current)
        token = claim_token || claim&.claim_token
        return denied(:claim_not_found) if token.blank?
        return denied(:missing_school) unless school&.persisted?
        return denied(:school_mismatch) if school_context && school_context.school_id != school.id

        AiDispatchClaim.transaction do
          locked_claim = AiDispatchClaim.lock("FOR UPDATE").find_by(claim_token: token)
          return denied(:claim_not_found) unless locked_claim
          return denied(:school_mismatch) unless locked_claim.school_id == school.id
          return denied(:school_mismatch) if school_context && school_context.school_id != locked_claim.school_id
          return Result.new(ok: false, status: :claim_not_reserved, claim: locked_claim, claims: [], ledger: nil, resets_at: nil) unless locked_claim.reserved?

          failure = check_transport_authorization(
            claim: locked_claim,
            school: school,
            switches_check: switches_check,
            permission_check: permission_check,
            freshness_check: freshness_check,
            check_exclusion: check_exclusion
          )
          if failure
            ledger = release_claim_hold!(claim: locked_claim, now: now)
            return Result.new(ok: false, status: failure, claim: locked_claim, claims: [], ledger: ledger, resets_at: nil)
          end

          budget = AiFeatureBudget.for_school_feature(school.id, locked_claim.feature_key).first
          unless budget
            ledger = release_claim_hold!(claim: locked_claim, now: now)
            return Result.new(ok: false, status: :missing_budget, claim: locked_claim, claims: [], ledger: ledger, resets_at: nil)
          end
          if budget.dispatch_paused?
            ledger = release_claim_hold!(claim: locked_claim, now: now)
            return Result.new(ok: false, status: :dispatch_paused, claim: locked_claim, claims: [], ledger: ledger, resets_at: nil)
          end

          current_month = billing_month_for(school, at: now)
          if current_month != locked_claim.billing_month
            rollover_status, rollover_ledger = perform_month_rollover!(
              claim: locked_claim,
              target_month: current_month,
              now: now
            )
            unless rollover_status == :ok
              resets_at = rollover_status == :rollover_budget_exceeded ? next_billing_month_reset_at(school, at: now) : nil
              return Result.new(
                ok: false,
                status: rollover_status,
                claim: locked_claim,
                claims: [],
                ledger: rollover_status == :rollover_budget_exceeded ? nil : rollover_ledger,
                resets_at: resets_at
              )
            end
          end

          refreshed_dedupe_expires_at = now + Ai::AnthropicClient.provider_timeout_seconds + DEFAULT_DEDUPE_GRACE_SECONDS
          locked_claim.update!(
            status: "dispatched",
            transmitted_at: now,
            dedupe_expires_at: refreshed_dedupe_expires_at
          )

          Result.new(ok: true, status: :dispatched, claim: locked_claim, claims: [ locked_claim ], ledger: nil, resets_at: nil)
        end
      end

      def settle!(claim: nil, claim_token: nil, usage:, provider_request_id: nil, now: Time.current)
        token = claim_token || claim&.claim_token
        return denied(:claim_not_found) if token.blank?
        return denied(:invalid_usage) unless valid_usage_hash?(usage)

        AiDispatchClaim.transaction do
          locked_claim = AiDispatchClaim.lock("FOR UPDATE").find_by(claim_token: token)
          return denied(:claim_not_found) unless locked_claim
          if locked_claim.settled?
            return Result.new(ok: true, status: :already_settled, claim: locked_claim, claims: [ locked_claim ], ledger: nil, resets_at: nil)
          end
          unless locked_claim.dispatched? || locked_claim.ambiguous_hold?
            return Result.new(ok: false, status: :invalid_state, claim: locked_claim, claims: [], ledger: nil, resets_at: nil)
          end

          actual_cost = begin
            Ai::Pricing.calculate_microdollars(
              input_tokens: usage[:input_tokens],
              output_tokens: usage[:output_tokens],
              cache_write_tokens: usage.fetch(:cache_write_tokens, 0),
              cache_read_tokens: usage.fetch(:cache_read_tokens, 0),
              version: locked_claim.price_schedule_version,
              model_id: locked_claim.model_id
            )
          rescue Ai::PricingUnavailableError
            return Result.new(ok: false, status: :pricing_unavailable, claim: locked_claim, claims: [], ledger: nil, resets_at: nil)
          end

          ledger = upsert_and_lock_ledger!(
            school_id: locked_claim.school_id,
            feature_key: locked_claim.feature_key,
            billing_month: locked_claim.billing_month,
            now: now
          )
          decrement_held!(ledger, locked_claim.reserved_microdollars)
          ledger.settled_microdollars += actual_cost

          current_budget = AiFeatureBudget.for_school_feature(locked_claim.school_id, locked_claim.feature_key)
            .lock("FOR UPDATE").first
          maybe_emit_budget_warning!(ledger: ledger, budget: current_budget, now: now) if current_budget
          ledger.save!

          locked_claim.update!(
            status: "settled",
            settled_microdollars: actual_cost,
            input_tokens: usage[:input_tokens],
            cache_write_tokens: usage.fetch(:cache_write_tokens, 0),
            cache_read_tokens: usage.fetch(:cache_read_tokens, 0),
            output_tokens: usage[:output_tokens],
            provider_request_id: provider_request_id.presence || locked_claim.provider_request_id,
            settled_at: now,
            dedupe_key: nil
          )

          handle_cost_overrun!(
            claim: locked_claim,
            actual_microdollars: actual_cost,
            budget: current_budget,
            actor_user_id: locked_claim.requester_user_id,
            now: now
          )

          Result.new(ok: true, status: :settled, claim: locked_claim, claims: [ locked_claim ], ledger: ledger, resets_at: nil)
        end
      end

      def mark_ambiguous_hold!(claim: nil, claim_token: nil, provider_request_id: nil, now: Time.current)
        token = claim_token || claim&.claim_token
        return denied(:claim_not_found) if token.blank?

        AiDispatchClaim.transaction do
          locked_claim = AiDispatchClaim.lock("FOR UPDATE").find_by(claim_token: token)
          return denied(:claim_not_found) unless locked_claim
          if locked_claim.ambiguous_hold?
            return Result.new(ok: true, status: :ambiguous_hold, claim: locked_claim, claims: [ locked_claim ], ledger: nil, resets_at: nil)
          end
          unless locked_claim.dispatched? || locked_claim.reserved?
            return Result.new(ok: false, status: :invalid_state, claim: locked_claim, claims: [], ledger: nil, resets_at: nil)
          end

          # Intentionally keep full reserved_microdollars in ledger held_microdollars.
          locked_claim.update!(
            status: "ambiguous_hold",
            dedupe_key: nil,
            provider_request_id: provider_request_id.presence || locked_claim.provider_request_id,
            updated_at: now
          )

          Result.new(ok: true, status: :ambiguous_hold, claim: locked_claim, claims: [ locked_claim ], ledger: nil, resets_at: nil)
        end
      end

      def release_unused_allocation!(claim: nil, claim_token: nil, now: Time.current)
        token = claim_token || claim&.claim_token
        return denied(:claim_not_found) if token.blank?

        AiDispatchClaim.transaction do
          locked_claim = AiDispatchClaim.lock("FOR UPDATE").find_by(claim_token: token)
          return denied(:claim_not_found) unless locked_claim
          if locked_claim.released_unsent?
            return Result.new(ok: true, status: :released_unsent, claim: locked_claim, claims: [ locked_claim ], ledger: nil, resets_at: nil)
          end
          unless locked_claim.reserved?
            return Result.new(ok: false, status: :invalid_state, claim: locked_claim, claims: [], ledger: nil, resets_at: nil)
          end

          ledger = release_claim_hold!(claim: locked_claim, now: now)
          Result.new(ok: true, status: :released_unsent, claim: locked_claim, claims: [ locked_claim ], ledger: ledger, resets_at: nil)
        end
      end

      # Release a dispatched claim whose provider response is definitively known
      # to be unbilled. Callers MUST invoke this ONLY when
      # `response.error? && !response.ambiguous?` (e.g., definitive 4xx/429
      # refusals). Ambiguous timeouts, 5xx, or lost responses MUST remain in
      # `ambiguous_hold` for owner reconciliation.
      def release_unbilled_dispatch!(claim: nil, claim_token: nil, reason:, now: Time.current)
        token = claim_token || claim&.claim_token
        return denied(:claim_not_found) if token.blank?

        trimmed_reason = reason.to_s.strip
        return denied(:missing_reason) if trimmed_reason.empty?

        AiDispatchClaim.transaction(requires_new: true) do
          locked_claim = AiDispatchClaim.lock("FOR UPDATE").find_by(claim_token: token)
          return denied(:claim_not_found) unless locked_claim
          if locked_claim.released_unsent?
            return Result.new(ok: true, status: :released_unsent, claim: locked_claim, claims: [ locked_claim ], ledger: nil, resets_at: nil)
          end
          unless locked_claim.dispatched?
            return Result.new(ok: false, status: :invalid_state, claim: locked_claim, claims: [], ledger: nil, resets_at: nil)
          end

          ledger = release_claim_hold!(claim: locked_claim, now: now)

          AiAuditEvent.create!(
            school_id: locked_claim.school_id,
            feature_key: locked_claim.feature_key,
            event_type: "unbilled_dispatch_released",
            actor_user_id: locked_claim.requester_user_id,
            subject_user_id: locked_claim.subject_user_id,
            cohort_id: locked_claim.cohort_id,
            payload_meta: {
              "claim_id" => locked_claim.id,
              "claim_token" => locked_claim.claim_token,
              "billing_month" => locked_claim.billing_month,
              "reason" => trimmed_reason,
              "reserved_microdollars" => locked_claim.reserved_microdollars
            },
            expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
            created_at: now
          )

          Result.new(ok: true, status: :released_unsent, claim: locked_claim, claims: [ locked_claim ], ledger: ledger, resets_at: nil)
        end
      end

      # Manual reconciliation of an ambiguous_hold claim against verified
      # Anthropic Console usage. Strictly PlatformOwner.granted_to?(actor).
      def reconcile!(claim: nil, claim_token: nil, actor:, actual_microdollars:, note:,
                     provider_request_id: nil, now: Time.current)
        return denied(:forbidden) unless PlatformOwner.granted_to?(actor)

        unless actual_microdollars.is_a?(Integer) && actual_microdollars >= 0
          return denied(:invalid_amount)
        end
        trimmed_note = note.to_s.strip
        return denied(:missing_note) if trimmed_note.empty?

        token = claim_token || claim&.claim_token
        return denied(:claim_not_found) if token.blank?

        AiDispatchClaim.transaction do
          locked_claim = AiDispatchClaim.lock("FOR UPDATE").find_by(claim_token: token)
          return denied(:claim_not_found) unless locked_claim
          unless locked_claim.ambiguous_hold?
            return Result.new(ok: false, status: :invalid_state, claim: locked_claim, claims: [], ledger: nil, resets_at: nil)
          end

          ledger = upsert_and_lock_ledger!(
            school_id: locked_claim.school_id,
            feature_key: locked_claim.feature_key,
            billing_month: locked_claim.billing_month,
            now: now
          )
          held_before = ledger.held_microdollars
          settled_before = ledger.settled_microdollars

          decrement_held!(ledger, locked_claim.reserved_microdollars)
          ledger.settled_microdollars += actual_microdollars

          current_budget = AiFeatureBudget.for_school_feature(locked_claim.school_id, locked_claim.feature_key)
            .lock("FOR UPDATE").first
          maybe_emit_budget_warning!(ledger: ledger, budget: current_budget, now: now) if current_budget
          ledger.save!

          locked_claim.update!(
            status: "reconciled",
            settled_microdollars: actual_microdollars,
            reconciled_by_user_id: actor.id,
            reconciled_at: now,
            reconciliation_note: trimmed_note,
            provider_request_id: provider_request_id.presence || locked_claim.provider_request_id,
            dedupe_key: nil
          )

          AiAuditEvent.create!(
            school_id: locked_claim.school_id,
            feature_key: locked_claim.feature_key,
            event_type: "reconciliation_applied",
            actor_user_id: actor.id,
            subject_user_id: locked_claim.subject_user_id,
            cohort_id: locked_claim.cohort_id,
            payload_meta: {
              "claim_id" => locked_claim.id,
              "claim_token" => locked_claim.claim_token,
              "billing_month" => locked_claim.billing_month,
              "reserved_microdollars" => locked_claim.reserved_microdollars,
              "actual_microdollars" => actual_microdollars,
              "ledger_held_before" => held_before,
              "ledger_held_after" => ledger.held_microdollars,
              "ledger_settled_before" => settled_before,
              "ledger_settled_after" => ledger.settled_microdollars
            },
            expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
            created_at: now
          )

          handle_cost_overrun!(
            claim: locked_claim,
            actual_microdollars: actual_microdollars,
            budget: current_budget,
            actor_user_id: actor.id,
            now: now
          )

          Result.new(ok: true, status: :reconciled, claim: locked_claim, claims: [ locked_claim ], ledger: ledger, resets_at: nil)
        end
      end

      # Shared stale-claim sweep used by both inline dedupe rollover and
      # Ai::RetentionPurger.
      # - Past-expiry `reserved` claims were provably never handed to HTTP
      #   transport (authorize_transport! commits `dispatched` before network
      #   send), so they transition to `released_unsent` and release their hold
      #   in strict claim -> ledger lock order.
      # - Past-expiry `dispatched` claims may have reached the provider, so they
      #   transition to `ambiguous_hold` while preserving full held_microdollars.
      def sweep_expired_claim!(claim, now: Time.current, reason: "expired")
        return nil unless claim

        claim_id = claim.is_a?(AiDispatchClaim) ? claim.id : claim
        return nil unless claim_id

        AiDispatchClaim.transaction(requires_new: true) do
          locked = AiDispatchClaim.where(id: claim_id).lock("FOR UPDATE SKIP LOCKED").first
          return nil unless locked
          return nil unless locked.reserved? || locked.dispatched?
          return nil if locked.dedupe_expires_at.nil? || locked.dedupe_expires_at > now

          previous_status = locked.status
          if locked.reserved?
            release_claim_hold!(claim: locked, now: now)
            outcome = "released_unsent"
          else
            # Dispatched claim may have reached the provider; preserve full
            # reserved_microdollars in ai_spend_ledgers.held_microdollars.
            locked.update!(status: "ambiguous_hold", dedupe_key: nil, updated_at: now)
            outcome = "ambiguous_hold"
          end

          AiAuditEvent.create!(
            school_id: locked.school_id,
            feature_key: locked.feature_key,
            event_type: "stale_claim_swept",
            actor_user_id: nil,
            subject_user_id: locked.subject_user_id,
            cohort_id: locked.cohort_id,
            payload_meta: {
              "claim_id" => locked.id,
              "claim_token" => locked.claim_token,
              "billing_month" => locked.billing_month,
              "previous_status" => previous_status,
              "outcome" => outcome,
              "reason" => reason.to_s,
              "reserved_microdollars" => locked.reserved_microdollars
            },
            expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
            created_at: now
          )

          locked
        end
      end

      private

      def validate_scope_and_feature(school:, feature_key:, school_context:)
        return denied(:unknown_feature) unless Ai::Features.valid?(feature_key)
        return denied(:missing_school) unless school&.persisted?
        return denied(:school_mismatch) if school_context && school_context.school_id != school.id
        return denied(:inactive_school) unless active_school?(school)

        nil
      end

      def active_school?(school)
        SchoolContext.active_slugs.include?(school.slug)
      end

      def normalize_allocations(allocations:, default_model_id:, default_prompt_version:,
                                default_teaching_guide_version:, default_price_schedule_version:)
        return nil unless allocations.is_a?(Array) && allocations.length.between?(1, 2)

        normalized = allocations.map do |entry|
          if entry.is_a?(Integer)
            return nil unless entry.positive?

            {
              reserved_microdollars: entry,
              model_id: default_model_id,
              prompt_version: default_prompt_version,
              teaching_guide_version: default_teaching_guide_version,
              price_schedule_version: default_price_schedule_version
            }
          elsif entry.is_a?(Hash)
            reserved = entry[:reserved_microdollars]
            return nil unless reserved.is_a?(Integer) && reserved.positive?

            {
              reserved_microdollars: reserved,
              model_id: entry[:model_id] || default_model_id,
              prompt_version: entry[:prompt_version] || default_prompt_version,
              teaching_guide_version: entry.key?(:teaching_guide_version) ? entry[:teaching_guide_version] : default_teaching_guide_version,
              price_schedule_version: entry[:price_schedule_version] || default_price_schedule_version
            }
          else
            return nil
          end
        end

        return nil if normalized.any? { |alloc| alloc[:prompt_version].to_s.strip.empty? || alloc[:model_id].to_s.strip.empty? }

        normalized
      end

      # Non-expired active dedupe returns :duplicate_in_flight.
      # Expired active dedupe (dedupe_expires_at <= now) is swept through the
      # shared helper (reserved -> released_unsent releasing hold; dispatched ->
      # ambiguous_hold keeping full hold), dedupe_key nulled, audited as
      # stale_claim_swept, and the fresh explicit retry proceeds.
      def handle_existing_dedupe!(school:, feature_key:, dedupe_key:, now:)
        existing = AiDispatchClaim.for_school_feature(school.id, feature_key)
          .active
          .find_by(dedupe_key: dedupe_key)
        return nil unless existing

        if existing.dedupe_expires_at.nil? || existing.dedupe_expires_at > now
          return Result.new(ok: false, status: :duplicate_in_flight, claim: existing, claims: [], ledger: nil, resets_at: nil)
        end

        sweep_expired_claim!(existing, now: now, reason: "dedupe_rollover")
        nil
      end

      def check_transport_authorization(claim:, school:, switches_check:,
                                        permission_check:, freshness_check:, check_exclusion:)
        return :inactive_school unless active_school?(school)
        return :unapproved unless AiFeatureApproval.for_school_feature(school.id, claim.feature_key).active.exists?

        if check_exclusion && claim.subject_user_id.present?
          excluded = AiLearnerExclusion.for_school_feature(school.id, claim.feature_key)
            .active
            .exists?(user_id: claim.subject_user_id)
          return :learner_excluded if excluded
        end

        return :switches_disabled if switches_check && !switches_check.call
        return :permission_revoked if permission_check && !permission_check.call
        return :stale_input if freshness_check && !freshness_check.call

        nil
      end

      def perform_month_rollover!(claim:, target_month:, now:)
        old_month = claim.billing_month
        ensure_ledger_row!(school_id: claim.school_id, feature_key: claim.feature_key, billing_month: old_month, now: now)
        ensure_ledger_row!(school_id: claim.school_id, feature_key: claim.feature_key, billing_month: target_month, now: now)

        # Lock both ledger rows in deterministic ascending billing_month order to prevent deadlocks.
        months = [ old_month, target_month ].sort
        locked = AiSpendLedger.where(
          school_id: claim.school_id,
          feature_key: claim.feature_key,
          billing_month: months
        ).order(:billing_month).lock("FOR UPDATE").index_by(&:billing_month)

        old_ledger = locked.fetch(old_month)
        new_ledger = locked.fetch(target_month)

        # Read budget fresh AFTER locking ledger rows (claim -> ledger -> budget order)
        # so concurrent cap reductions or pauses are enforced without lock inversion.
        fresh_budget = AiFeatureBudget.for_school_feature(claim.school_id, claim.feature_key)
          .lock("FOR SHARE").first
        denial_status = if fresh_budget.nil?
          :missing_budget
        elsif fresh_budget.dispatch_paused?
          :dispatch_paused
        elsif new_ledger.settled_microdollars + new_ledger.held_microdollars + claim.reserved_microdollars > fresh_budget.monthly_limit_microdollars
          :rollover_budget_exceeded
        end

        if denial_status
          decrement_held!(old_ledger, claim.reserved_microdollars)
          old_ledger.save!
          claim.update!(status: "released_unsent", dedupe_key: nil, updated_at: now)
          return [ denial_status, old_ledger ]
        end

        decrement_held!(old_ledger, claim.reserved_microdollars)
        old_ledger.save!

        new_ledger.held_microdollars += claim.reserved_microdollars
        maybe_emit_budget_warning!(ledger: new_ledger, budget: fresh_budget, now: now)
        new_ledger.save!

        claim.billing_month = target_month
        [ :ok, new_ledger ]
      end

      def release_claim_hold!(claim:, now: Time.current)
        ledger = upsert_and_lock_ledger!(
          school_id: claim.school_id,
          feature_key: claim.feature_key,
          billing_month: claim.billing_month,
          now: now
        )
        decrement_held!(ledger, claim.reserved_microdollars)
        ledger.save!
        claim.update!(status: "released_unsent", dedupe_key: nil, updated_at: now)
        ledger
      end

      def upsert_and_lock_ledger!(school_id:, feature_key:, billing_month:, now:)
        ensure_ledger_row!(school_id: school_id, feature_key: feature_key, billing_month: billing_month, now: now)
        AiSpendLedger.lock("FOR UPDATE").find_by!(
          school_id: school_id,
          feature_key: feature_key,
          billing_month: billing_month
        )
      end

      def ensure_ledger_row!(school_id:, feature_key:, billing_month:, now:)
        AiSpendLedger.with_connection do |conn|
          conn.exec_query(
            ActiveRecord::Base.sanitize_sql_array([
              <<~SQL,
                INSERT INTO ai_spend_ledgers
                  (school_id, feature_key, billing_month, settled_microdollars, held_microdollars, created_at, updated_at)
                VALUES (?, ?, ?, 0, 0, ?, ?)
                ON CONFLICT (school_id, feature_key, billing_month) DO NOTHING
              SQL
              school_id, feature_key, billing_month, now, now
            ])
          )
        end
      end

      def handle_cost_overrun!(claim:, actual_microdollars:, budget:, actor_user_id: nil, now:)
        return unless actual_microdollars > claim.reserved_microdollars

        if budget
          budget.update!(
            dispatch_paused: true,
            dispatch_paused_at: now,
            dispatch_pause_reason: "observed_cost_exceeded_reservation"
          )
        end

        AiAuditEvent.create!(
          school_id: claim.school_id,
          feature_key: claim.feature_key,
          event_type: "cost_overrun",
          actor_user_id: actor_user_id,
          subject_user_id: claim.subject_user_id,
          cohort_id: claim.cohort_id,
          payload_meta: {
            "billing_month" => claim.billing_month,
            "claim_id" => claim.id,
            "reserved_microdollars" => claim.reserved_microdollars,
            "actual_microdollars" => actual_microdollars
          },
          expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
          created_at: now
        )
      end

      def maybe_emit_budget_warning!(ledger:, budget:, now:)
        return if ledger.warning_emitted_at.present?
        return if budget.monthly_limit_microdollars <= 0

        committed = ledger.settled_microdollars + ledger.held_microdollars
        return unless committed * 10_000 >= budget.monthly_limit_microdollars * budget.warning_threshold_bps

        ledger.warning_emitted_at = now
        AiAuditEvent.create!(
          school_id: ledger.school_id,
          feature_key: ledger.feature_key,
          event_type: "budget_warning_emitted",
          payload_meta: {
            "billing_month" => ledger.billing_month,
            "settled_microdollars" => ledger.settled_microdollars,
            "held_microdollars" => ledger.held_microdollars,
            "monthly_limit_microdollars" => budget.monthly_limit_microdollars,
            "warning_threshold_bps" => budget.warning_threshold_bps
          },
          expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
          created_at: now
        )
        notify_budget_warning_recipients!(ledger: ledger, budget: budget, now: now)
      end

      def notify_budget_warning_recipients!(ledger:, budget:, now:)
        recipient_ids = budget_warning_recipient_ids(school_id: ledger.school_id)
        return if recipient_ids.empty?

        member_user_ids = SchoolMembership.where(school_id: ledger.school_id, user_id: recipient_ids).pluck(:user_id).to_set
        feature_label = FEATURE_LABELS.fetch(ledger.feature_key, ledger.feature_key)
        threshold_pct = format_threshold_percentage(budget.warning_threshold_bps)
        title = "#{feature_label} reached #{threshold_pct}% of monthly budget"
        body = "#{feature_label} usage for #{ledger.billing_month} has reached the #{threshold_pct}% monthly budget warning threshold."

        recipient_ids.each do |user_id|
          notification_school_id = member_user_ids.include?(user_id) ? ledger.school_id : nil
          Notification.transaction(requires_new: true) do
            Notification.create!(
              user_id: user_id,
              notifiable: ledger,
              school_id: notification_school_id,
              notification_type: :system,
              title: title,
              body: body,
              path: BUDGET_WARNING_PATH,
              created_at: now,
              updated_at: now
            )
          end
        rescue ActiveRecord::RecordNotUnique
          next
        end
      end

      def budget_warning_recipient_ids(school_id:)
        ids = SchoolMembership.active
          .where(school_id: school_id, role: "admin")
          .joins(:user)
          .merge(User.not_archived)
          .pluck(:user_id)

        if !SchoolContext.enabled? && school_id == School::CSG_ID
          ids.concat(LegacyCsgMembership.staff_recipients(User.not_archived, roles: :admin).pluck(:id))
        end

        owner = PlatformOwner.user
        ids << owner.id if owner && !owner.archived?

        ids.compact.uniq.sort
      end

      def format_threshold_percentage(bps)
        if (bps % 100).zero?
          (bps / 100).to_s
        else
          format("%.2f", bps / 100.0).sub(/0+\z/, "").sub(/\.\z/, "")
        end
      end

      def resolve_turn_envelope_id(turn_envelope_id)
        return SecureRandom.uuid if turn_envelope_id.nil?
        return nil unless turn_envelope_id.is_a?(String) && UUID_FORMAT.match?(turn_envelope_id)

        turn_envelope_id.downcase
      end

      def decrement_held!(ledger, amount)
        if ledger.held_microdollars < amount
          raise ActiveRecord::StatementInvalid,
            "Ledger held_microdollars underflow (held=#{ledger.held_microdollars}, release=#{amount})"
        end

        ledger.held_microdollars -= amount
      end

      def valid_usage_hash?(usage)
        return false unless usage.is_a?(Hash)

        input = usage[:input_tokens]
        output = usage[:output_tokens]
        cw = usage.fetch(:cache_write_tokens, 0)
        cr = usage.fetch(:cache_read_tokens, 0)
        [ input, output, cw, cr ].all? { |value| value.is_a?(Integer) && value >= 0 }
      end

      def unique_constraint_name(error)
        pg_error = error.cause
        pg_error.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) if pg_error.is_a?(PG::UniqueViolation)
      end

      def active_dedupe_conflict?(error)
        unique_constraint_name(error) == "idx_ai_dispatch_claims_active_dedupe" ||
          error.message.include?("idx_ai_dispatch_claims_active_dedupe")
      end

      def turn_envelope_conflict?(error)
        unique_constraint_name(error) == "idx_ai_dispatch_claims_envelope_allocation" ||
          error.message.include?("idx_ai_dispatch_claims_envelope_allocation")
      end

      def duplicate_turn_envelope_validation_error?(error)
        error.record.is_a?(AiDispatchClaim) && error.record.errors.of_kind?(:allocation_index, :taken)
      end

      def denied(status)
        Result.new(ok: false, status: status, claim: nil, claims: [], ledger: nil, resets_at: nil)
      end
    end
  end
end
