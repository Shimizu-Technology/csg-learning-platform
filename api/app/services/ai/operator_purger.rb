module Ai
  # Platform-owner-only, school- and user-scoped operator purge and
  # de-identification procedure for approved deletion requests.
  #
  # Strictly scoped to (school_id, target_user_id):
  #   1. Invokes registered per-feature user-content purgers.
  #   2. Deletes ai_learner_exclusions for (school_id, target_user_id) while
  #      leaving other schools' exclusions untouched.
  #   3. Scrubs personal fields (requester_user_id, subject_user_id, cohort_id,
  #      dedupe_key, fingerprint, reconciliation_note) on unsettled ai_dispatch_claims
  #      at that school without deleting the claims or changing
  #      ai_spend_ledgers.held_microdollars.
  #   4. Scrubs/de-identifies finalized ai_dispatch_claims (including
  #      reconciliation_note) and ai_audit_events referencing target_user_id at
  #      that school, and nulls staff attribution (set_by_user_id /
  #      cleared_by_user_id) on other users' exclusions at that school.
  #   5. Writes one minimized operator_purge ai_audit_events row with actor_user_id,
  #      subject_user_id: nil, and structured aggregate counts only (zero user PII).
  class OperatorPurger
    Result = Data.define(:ok, :status, :school_id, :feature_keys, :counts, :audit_event, :purged_at) do
      def ok? = ok == true
      def denied? = !ok?
    end

    USER_IDENTIFYING_KEY_PATTERN = /\A(?:.*_)?(?:user_id|actor_id|subject_id|learner_id|student_id|requester_id|email|full_name|first_name|last_name|name|handle|clerk_id|github_username|cohort_id|fingerprint|dedupe_key)\z/i

    @mutex = Mutex.new
    @user_content_purgers = {}

    class << self
      def register_user_content_purger(feature_key, callable = nil, &block)
        normalized = Ai::Features.normalize!(feature_key)
        purger = callable || block
        raise ArgumentError, "A callable or block is required to register a user content purger" unless purger.respond_to?(:call)

        @mutex.synchronize do
          @user_content_purgers[normalized] = purger
        end
        purger
      end

      def unregister_user_content_purger(feature_key)
        normalized = Ai::Features.normalize!(feature_key)
        @mutex.synchronize do
          @user_content_purgers.delete(normalized)
        end
      end

      def reset_user_content_purgers!
        @mutex.synchronize do
          @user_content_purgers.clear
        end
      end

      def registered_user_content_purgers
        @mutex.synchronize do
          @user_content_purgers.dup
        end
      end

      def scrub_payload_meta(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, item), cleaned|
            next if USER_IDENTIFYING_KEY_PATTERN.match?(key.to_s)

            cleaned[key] = scrub_payload_meta(item)
          end
        when Array
          value.map { |item| scrub_payload_meta(item) }
        else
          value
        end
      end
    end

    def call(school:, target_user_id:, actor:, feature_key: nil, now: Time.current)
      return denied(:forbidden) unless PlatformOwner.granted_to?(actor)
      return denied(:missing_school) unless school&.persisted?
      return denied(:invalid_user_id) unless target_user_id.is_a?(Integer) && target_user_id.positive?

      feature_keys = if feature_key.present?
        [ Ai::Features.normalize!(feature_key) ]
      else
        Ai::Features::KEYS
      end

      counts = {
        user_content_purged: 0,
        exclusions_deleted: 0,
        exclusion_staff_refs_cleared: 0,
        unsettled_claims_scrubbed: 0,
        finalized_claims_scrubbed: 0,
        audit_events_scrubbed: 0
      }

      audit_event = nil

      AiAuditEvent.transaction do
        School.lock("FOR NO KEY UPDATE").find(school.id)

        # Step 1: Registered per-feature user-content purgers.
        counts[:user_content_purged] = purge_user_content!(
          school_id: school.id,
          user_id: target_user_id,
          feature_keys: feature_keys,
          now: now
        )

        # Step 2: Delete target learner's school-scoped exclusions (D-S4).
        counts[:exclusions_deleted] = AiLearnerExclusion
          .where(school_id: school.id, feature_key: feature_keys, user_id: target_user_id)
          .delete_all

        # Clear staff attribution on other users' exclusions in this school.
        counts[:exclusion_staff_refs_cleared] = clear_exclusion_staff_refs!(
          school_id: school.id,
          feature_keys: feature_keys,
          user_id: target_user_id,
          now: now
        )

        # Step 3: Scrub unsettled claims without deleting rows or changing held_microdollars (D-S3).
        counts[:unsettled_claims_scrubbed] = scrub_claims!(
          school_id: school.id,
          feature_keys: feature_keys,
          user_id: target_user_id,
          statuses: AiDispatchClaim::UNSETTLED_STATUSES,
          now: now
        )

        # Step 4: Scrub finalized claims and audit events referencing user_id at this school.
        counts[:finalized_claims_scrubbed] = scrub_claims!(
          school_id: school.id,
          feature_keys: feature_keys,
          user_id: target_user_id,
          statuses: AiDispatchClaim::TERMINAL_STATUSES,
          now: now
        )

        counts[:audit_events_scrubbed] = scrub_audit_events!(
          school_id: school.id,
          feature_keys: feature_keys,
          user_id: target_user_id
        )

        # Step 5: Write one minimized operator_purge audit event (zero target user PII).
        audit_event = AiAuditEvent.create!(
          school_id: school.id,
          feature_key: feature_keys.first,
          event_type: "operator_purge",
          actor_user_id: actor.id,
          subject_user_id: nil,
          cohort_id: nil,
          payload_meta: {
            "scope" => feature_key.present? ? "single_feature" : "all_features",
            "feature_keys" => feature_keys,
            "user_content_purged" => counts[:user_content_purged],
            "exclusions_deleted" => counts[:exclusions_deleted],
            "exclusion_staff_refs_cleared" => counts[:exclusion_staff_refs_cleared],
            "unsettled_claims_scrubbed" => counts[:unsettled_claims_scrubbed],
            "finalized_claims_scrubbed" => counts[:finalized_claims_scrubbed],
            "audit_events_scrubbed" => counts[:audit_events_scrubbed]
          },
          expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
          created_at: now
        )
      end

      Result.new(
        ok: true,
        status: :purged,
        school_id: school.id,
        feature_keys: feature_keys,
        counts: counts,
        audit_event: audit_event,
        purged_at: now
      )
    end

    private

    def purge_user_content!(school_id:, user_id:, feature_keys:, now:)
      purgers = self.class.registered_user_content_purgers
      total = 0

      feature_keys.each do |fk|
        purger = purgers[fk]
        next unless purger

        result = Ai::RetentionPurger.invoke_callable(
          purger,
          school_id: school_id,
          user_id: user_id,
          feature_key: fk,
          now: now
        )
        if result.is_a?(Integer) && result >= 0
          total += result
        elsif result.is_a?(Hash)
          val = result[:purged] || result["purged"] || result[:deleted] || result["deleted"]
          total += val if val.is_a?(Integer) && val >= 0
        end
      end

      total
    end

    def clear_exclusion_staff_refs!(school_id:, feature_keys:, user_id:, now:)
      scope = AiLearnerExclusion.where(school_id: school_id, feature_key: feature_keys)
      ids = scope.where("set_by_user_id = :uid OR cleared_by_user_id = :uid", uid: user_id)
        .lock("FOR UPDATE")
        .pluck(:id)
      return 0 if ids.empty?

      AiLearnerExclusion.where(id: ids, set_by_user_id: user_id).update_all(set_by_user_id: nil, updated_at: now)
      AiLearnerExclusion.where(id: ids, cleared_by_user_id: user_id).update_all(cleared_by_user_id: nil, updated_at: now)
      ids.size
    end

    def scrub_claims!(school_id:, feature_keys:, user_id:, statuses:, now:)
      claims = AiDispatchClaim
        .where(school_id: school_id, feature_key: feature_keys, status: statuses)
        .where(
          "requester_user_id = :uid OR subject_user_id = :uid OR reconciled_by_user_id = :uid",
          uid: user_id
        )
        .order(:id)
        .lock("FOR UPDATE")
        .to_a
      return 0 if claims.empty?

      claims.each do |claim|
        # Clearing reconciliation_note also scrubs notes written by the purged operator when they acted as reconciler (reconciled_by_user_id).
        updates = { updated_at: now, reconciliation_note: nil }
        if claim.requester_user_id == user_id || claim.subject_user_id == user_id
          updates[:requester_user_id] = nil
          updates[:subject_user_id] = nil
          updates[:cohort_id] = nil
          updates[:dedupe_key] = nil
          updates[:fingerprint] = nil
        end
        updates[:reconciled_by_user_id] = nil if claim.reconciled_by_user_id == user_id
        claim.update_columns(updates)
      end

      claims.size
    end

    def scrub_audit_events!(school_id:, feature_keys:, user_id:)
      events = AiAuditEvent
        .where(school_id: school_id, feature_key: feature_keys)
        .where("actor_user_id = :uid OR subject_user_id = :uid", uid: user_id)
        .order(:id)
        .lock("FOR UPDATE")
        .to_a
      return 0 if events.empty?

      events.each do |event|
        cleaned_meta = self.class.scrub_payload_meta(event.payload_meta)
        event.update_columns(
          actor_user_id: nil,
          subject_user_id: nil,
          cohort_id: nil,
          payload_meta: cleaned_meta
        )
      end

      events.size
    end

    def denied(status)
      Result.new(
        ok: false,
        status: status,
        school_id: nil,
        feature_keys: [],
        counts: {},
        audit_event: nil,
        purged_at: nil
      )
    end
  end
end
