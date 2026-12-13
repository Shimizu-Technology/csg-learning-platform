module CohortEmails
  class MaintenancePass
    PAGE_SIZE = 50
    MAX_PAGES = 4
    MAX_ROWS = PAGE_SIZE * MAX_PAGES
    MAX_SECONDS = 5

    def initialize(clock: -> { Time.current }, live_clock: clock, monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @clock, @live_clock, @monotonic = clock, live_clock, monotonic
      @settlement = Settlement.new(clock:, live_clock:)
    end

    # Invoked independently of send eligibility. Each row has a short,
    # ordered transaction that rechecks its expiry under L11.
    def call(school_id:, remaining: nil)
      Transport.require_committed_transaction!
      deadline = @monotonic.call + MAX_SECONDS
      seen = []
      expired = 0
      more = false
      MAX_PAGES.times do |page_index|
        if exhausted?(deadline, remaining)
          more = true
          break
        end

        page = expiry_page(school_id, @clock.call, @live_clock.call, seen:)
        page.each do |candidate|
          if exhausted?(deadline, remaining)
            more = true
            return { expired:, processed: seen.size, more: }
          end

          seen << candidate.id
          bool = ActiveModel::Type::Boolean.new
          if bool.cast(candidate[:is_expiry])
            outcome = @settlement.expire(candidate)
            if outcome == :locked
              more = true
            elsif outcome
              expired += 1
            end
          elsif bool.cast(candidate[:is_recheck])
            outcome = @settlement.recheck_signer_review(candidate)
            more = true if outcome == :locked
          end
        end
        if page.size < PAGE_SIZE
          break
        elsif page_index == MAX_PAGES - 1
          more = true
        end
      end
      { expired:, processed: seen.size, more: }
    end

    def preview_count(school_id:)
      now = @clock.call
      live_now = @live_clock.call
      binds = { school_id:, now:, live_now:, limit: MAX_ROWS }
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        SELECT COUNT(*) FROM (
          SELECT DISTINCT id FROM (
            (SELECT id FROM cohort_email_recipient_deliveries
             WHERE school_id = :school_id AND scrubbed = FALSE
               AND replay_body IS NOT NULL AND replay_deadline_at <= :live_now
             ORDER BY replay_deadline_at ASC, id ASC LIMIT :limit)
            UNION ALL
            (SELECT id FROM cohort_email_recipient_deliveries
             WHERE school_id = :school_id AND scrubbed = FALSE
               AND state IN ('planned', 'held', 'retryable_uncertain', 'review_required')
               AND resolved_cutoff_at IS NOT NULL AND resolved_cutoff_at <= :now
             ORDER BY resolved_cutoff_at ASC, id ASC LIMIT :limit)
            UNION ALL
            (SELECT id FROM cohort_email_recipient_deliveries
             WHERE school_id = :school_id AND scrubbed = FALSE
               AND state = 'authorized'
               AND resolved_cutoff_at <= :now AND attempt_lease_expires_at <= :live_now
             ORDER BY attempt_lease_expires_at ASC, id ASC LIMIT :limit)
          ) due
          LIMIT :limit
        ) capped
      SQL
      CohortEmailRecipientDelivery.connection.select_value(sql, "CohortEmailMaintenance Preview").to_i
    end

    private

    def expiry_page(school_id, now, live_now, seen:)
      # Literal state predicates let generic prepared plans use the partial indexes.
      exclude_sql = seen.any? ? "AND id NOT IN (:seen)" : ""
      binds = { school_id:, now:, live_now:, limit: PAGE_SIZE }
      binds[:seen] = seen if seen.any?
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        SELECT id, school_id, occurrence_id, recipient_user_id, MIN(due_at) AS due_at,
               BOOL_OR(is_expiry) AS is_expiry, BOOL_OR(is_recheck) AS is_recheck
        FROM (
          (SELECT id, school_id, occurrence_id, recipient_user_id, replay_deadline_at AS due_at,
                  TRUE AS is_expiry, FALSE AS is_recheck
           FROM cohort_email_recipient_deliveries
           WHERE school_id = :school_id AND scrubbed = FALSE
             AND replay_body IS NOT NULL AND replay_deadline_at <= :live_now #{exclude_sql}
           ORDER BY replay_deadline_at ASC, id ASC LIMIT :limit)
          UNION ALL
          (SELECT id, school_id, occurrence_id, recipient_user_id, resolved_cutoff_at AS due_at,
                  TRUE AS is_expiry, FALSE AS is_recheck
           FROM cohort_email_recipient_deliveries
           WHERE school_id = :school_id AND scrubbed = FALSE
             AND state IN ('planned', 'held', 'retryable_uncertain', 'review_required')
             AND resolved_cutoff_at IS NOT NULL AND resolved_cutoff_at <= :now #{exclude_sql}
           ORDER BY resolved_cutoff_at ASC, id ASC LIMIT :limit)
          UNION ALL
          (SELECT id, school_id, occurrence_id, recipient_user_id, attempt_lease_expires_at AS due_at,
                  TRUE AS is_expiry, FALSE AS is_recheck
           FROM cohort_email_recipient_deliveries
           WHERE school_id = :school_id AND scrubbed = FALSE
             AND state = 'authorized'
             AND resolved_cutoff_at <= :now AND attempt_lease_expires_at <= :live_now #{exclude_sql}
           ORDER BY attempt_lease_expires_at ASC, id ASC LIMIT :limit)
          UNION ALL
          (SELECT id, school_id, occurrence_id, recipient_user_id, resolved_cutoff_at AS due_at,
                  FALSE AS is_expiry, TRUE AS is_recheck
           FROM cohort_email_recipient_deliveries
           WHERE school_id = :school_id AND scrubbed = FALSE
             AND state IN ('planned', 'held', 'retryable_uncertain', 'review_required')
             AND resolved_cutoff_at IS NOT NULL
             AND dispatch_timing ->> 'signer_review_recheck' = 'true' #{exclude_sql}
           ORDER BY resolved_cutoff_at ASC, id ASC LIMIT :limit)
        ) candidates
        GROUP BY id, school_id, occurrence_id, recipient_user_id
        ORDER BY MIN(due_at) ASC, id ASC
        LIMIT :limit
      SQL
      CohortEmailRecipientDelivery.find_by_sql(sql)
    end

    def exhausted?(deadline, remaining)
      @monotonic.call >= deadline || (remaining && remaining.call <= 0)
    end
  end
end
