module Ai
  module Grading
    # Purging and deletion cleanup for AI grading tables:
    # - OperatorPurger user-content purger for (school, user)
    # - RetentionPurger 90-day content purger + retained_probe
    # - RetentionPurger 12-month metadata purger (never deleting unsettled claims)
    # - User, Cohort, and Submission deletion cleanup hooks
    class Purger
      FEATURE_KEY = "grading".freeze
      DEFAULT_BATCH_SIZE = 200

      class << self
        def register!
          Ai::OperatorPurger.register_user_content_purger(FEATURE_KEY, method(:purge_user_content))
          Ai::RetentionPurger.register_content_purger(
            FEATURE_KEY,
            method(:purge_expired_content),
            retained_probe: method(:retained_content?)
          )
          Ai::RetentionPurger.register_metadata_purger(FEATURE_KEY, method(:purge_expired_metadata))
        end

        # Registered on Ai::OperatorPurger for feature "grading".
        def purge_user_content(school_id:, user_id:, now: Time.current)
          return 0 unless tables_ready?

          total = 0

          # Scrub target learner's suggestions completely and null both user links.
          learner_suggestions = AiGradingSuggestion
            .where(school_id: school_id, learner_user_id: user_id)
            .order(:id)
            .lock("FOR UPDATE")
            .to_a
          if learner_suggestions.any?
            total += scrub_suggestions!(learner_suggestions, now: now, suppress: true, clear_users: true)
          end

          # Null staff requester links on any other suggestions in this school.
          requester_count = AiGradingSuggestion
            .where(school_id: school_id, requested_by_user_id: user_id)
            .update_all(requested_by_user_id: nil, updated_at: now)
          total += requester_count

          # De-identify decision events referencing the user in this school.
          total += deidentify_decision_events_for_user!(school_id: school_id, user_id: user_id, now: now)

          # Null updated_by_user_id on the school's exercise config if it referenced this user.
          AiGradingExerciseConfig
            .where(school_id: school_id, updated_by_user_id: user_id)
            .update_all(updated_by_user_id: nil, updated_at: now)

          total
        end

        # Registered on Ai::RetentionPurger as 90-day content purger.
        def purge_expired_content(now: Time.current, batch_size: DEFAULT_BATCH_SIZE)
          return 0 unless tables_ready?

          purged_total = 0
          after_id = 0

          loop do
            batch_count = 0
            last_id = after_id

            AiGradingSuggestion.transaction do
              suggestions = AiGradingSuggestion.content_expired(now: now)
                .where("id > ?", after_id)
                .order(:id)
                .limit(batch_size)
                .lock("FOR UPDATE SKIP LOCKED")
                .to_a
              break if suggestions.empty?

              last_id = suggestions.last.id
              batch_count = suggestions.size
              purged_total += scrub_suggestions!(suggestions, now: now, suppress: false, clear_users: false)
            end

            break if batch_count < batch_size

            after_id = last_id
          end

          purged_total
        end

        # Registered as RetentionPurger retained_probe for public disclosure retirement checks.
        def retained_content?(school_id:, feature_key: FEATURE_KEY, now: Time.current)
          _ = now
          return false unless tables_ready?
          return false unless school_id && feature_key.to_s == FEATURE_KEY

          AiGradingSuggestion.where(school_id: school_id, content_purged_at: nil).exists?
        end

        # Registered on Ai::RetentionPurger as 12-month metadata purger.
        def purge_expired_metadata(now: Time.current, batch_size: DEFAULT_BATCH_SIZE)
          return 0 unless tables_ready?

          total = 0
          total += delete_expired_deletable_suggestions!(now: now, batch_size: batch_size)
          total += scrub_expired_unsettled_claim_suggestions!(now: now, batch_size: batch_size)
          total += delete_expired_decision_events!(now: now, batch_size: batch_size)
          total
        end

        # Called from User#before_destroy.
        def cleanup_for_deleted_user!(user_id, now: Time.current)
          return 0 unless user_id && tables_ready?

          total = 0
          learner_suggestions = AiGradingSuggestion.where(learner_user_id: user_id).order(:id).lock("FOR UPDATE").to_a
          if learner_suggestions.any?
            total += scrub_suggestions!(learner_suggestions, now: now, suppress: true, clear_users: true)
          end

          total += AiGradingSuggestion.where(requested_by_user_id: user_id)
            .update_all(requested_by_user_id: nil, updated_at: now)
          total += deidentify_decision_events_for_user!(school_id: nil, user_id: user_id, now: now)
          AiGradingExerciseConfig.where(updated_by_user_id: user_id)
            .update_all(updated_by_user_id: nil, updated_at: now)
          total
        end

        # Called from Cohort#before_destroy.
        # Preserves unsettled AiDispatchClaim holds and school-wide AiLearnerExclusion rows.
        def cleanup_for_deleted_cohort!(cohort_id, now: Time.current)
          return 0 unless cohort_id && tables_ready?

          total = 0
          cohort_suggestions = AiGradingSuggestion.where(cohort_id: cohort_id).order(:id).lock("FOR UPDATE").to_a
          if cohort_suggestions.any?
            total += scrub_suggestions!(cohort_suggestions, now: now, suppress: true, clear_cohort: true)
          end

          total += AiGradingDecisionEvent.where(cohort_id: cohort_id)
            .update_all(cohort_id: nil, updated_at: now)
          AiGradingExerciseConfig.where(pilot_cohort_id: cohort_id)
            .update_all(pilot_cohort_id: nil, updated_at: now)
          total
        end

        # Called from Submission#before_destroy.
        def cleanup_for_deleted_submission!(submission_id, now: Time.current)
          return 0 unless submission_id && tables_ready?

          total = 0
          submission_suggestions = AiGradingSuggestion.where(submission_id: submission_id).order(:id).lock("FOR UPDATE").to_a
          if submission_suggestions.any?
            total += scrub_suggestions!(submission_suggestions, now: now, suppress: true, clear_submission: true)
          end

          total += AiGradingDecisionEvent.where(submission_id: submission_id)
            .update_all(submission_id: nil, updated_at: now)
          total
        end

        private

        def tables_ready?
          conn = ApplicationRecord.connection
          conn.data_source_exists?(:ai_grading_suggestions) &&
            conn.data_source_exists?(:ai_grading_decision_events) &&
            conn.data_source_exists?(:ai_grading_exercise_configs)
        end

        def scrub_suggestions!(suggestions, now:, suppress:, clear_users: false, clear_cohort: false, clear_submission: false)
          suggestions.each do |suggestion|
            updates = {
              evidence_segments: [],
              attested_excerpt: nil,
              attested_excerpt_confirmed_at: nil,
              validated_claims: [],
              criterion_ratings: [],
              recommended_grade: nil,
              draft_feedback: nil,
              content_purged_at: suggestion.content_purged_at || now,
              updated_at: now
            }
            updates[:suppressed_at] = suggestion.suppressed_at || now if suppress
            if clear_users
              updates[:learner_user_id] = nil
              updates[:requested_by_user_id] = nil
            end
            updates[:cohort_id] = nil if clear_cohort
            updates[:submission_id] = nil if clear_submission
            suggestion.update_columns(updates)
          end
          suggestions.size
        end

        def deidentify_decision_events_for_user!(school_id:, user_id:, now:)
          scope = AiGradingDecisionEvent.where("learner_user_id = :uid OR actor_user_id = :uid", uid: user_id)
          scope = scope.where(school_id: school_id) if school_id
          events = scope.order(:id).lock("FOR UPDATE").to_a
          return 0 if events.empty?

          events.each do |event|
            updates = {
              metadata: Ai::OperatorPurger.scrub_payload_meta(event.metadata),
              updated_at: now
            }
            updates[:learner_user_id] = nil if event.learner_user_id == user_id
            updates[:actor_user_id] = nil if event.actor_user_id == user_id
            event.update_columns(updates)
          end
          events.size
        end

        def delete_expired_deletable_suggestions!(now:, batch_size:)
          deleted_total = 0
          terminal_claim_ids = AiDispatchClaim.where(status: AiDispatchClaim::TERMINAL_STATUSES).select(:id)

          loop do
            expired = AiGradingSuggestion.metadata_expired(now: now)
            ids = expired.where(ai_dispatch_claim_id: nil)
              .or(expired.where(ai_dispatch_claim_id: terminal_claim_ids))
              .order(:id)
              .limit(batch_size)
              .pluck(:id)
            break if ids.empty?

            deleted_total += AiGradingSuggestion.where(id: ids).delete_all
            break if ids.size < batch_size
          end

          deleted_total
        end

        def scrub_expired_unsettled_claim_suggestions!(now:, batch_size:)
          scrubbed_total = 0
          after_id = 0
          unsettled_claim_ids = AiDispatchClaim.unsettled.select(:id)

          loop do
            batch_count = 0
            last_id = after_id

            AiGradingSuggestion.transaction do
              suggestions = AiGradingSuggestion.metadata_expired(now: now)
                .where(ai_dispatch_claim_id: unsettled_claim_ids)
                .where(
                  "content_purged_at IS NULL OR learner_user_id IS NOT NULL OR " \
                  "requested_by_user_id IS NOT NULL OR cohort_id IS NOT NULL"
                )
                .where("id > ?", after_id)
                .order(:id)
                .limit(batch_size)
                .lock("FOR UPDATE SKIP LOCKED")
                .to_a
              break if suggestions.empty?

              last_id = suggestions.last.id
              batch_count = suggestions.size
              scrubbed_total += scrub_suggestions!(
                suggestions,
                now: now,
                suppress: true,
                clear_users: true,
                clear_cohort: true
              )
            end

            break if batch_count < batch_size

            after_id = last_id
          end

          scrubbed_total
        end

        def delete_expired_decision_events!(now:, batch_size:)
          deleted_total = 0

          loop do
            ids = AiGradingDecisionEvent.metadata_expired(now: now)
              .order(:id)
              .limit(batch_size)
              .pluck(:id)
            break if ids.empty?

            deleted_total += AiGradingDecisionEvent.where(id: ids).delete_all
            break if ids.size < batch_size
          end

          deleted_total
        end
      end
    end
  end
end
