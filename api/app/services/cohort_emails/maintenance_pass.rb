module CohortEmails
  class MaintenancePass
    PAGE_SIZE = 50
    MAX_PAGES = 4
    MAX_ROWS = PAGE_SIZE * MAX_PAGES
    MAX_SECONDS = 5
    MAX_RECHECK_PAGES = MAX_PAGES
    MAX_RECHECK_SETTLEMENTS = PAGE_SIZE
    # Planner-visible literal predicate shared with the optional performance
    # partial index; correctness never depends on the index or a saved cursor.
    RECHECK_PREDICATE_SQL = <<~SQL.squish.freeze
      scrubbed = FALSE
        AND state = 'review_required'
        AND reason_code = 'signer_needs_reassignment'
        AND recipient_user_id IS NOT NULL
        AND resolved_cutoff_at IS NOT NULL
        AND dispatch_timing ->> 'signer_review_recheck' = 'true'
    SQL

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
      inline_rechecks = []
      inline_rechecks_more = false
      MAX_PAGES.times do |page_index|
        if exhausted?(deadline, remaining)
          more = true
          break
        end

        now = @clock.call
        probe = page_index.zero?
        page, probe_result = expiry_page(school_id, now, @live_clock.call, seen:, probe_rechecks: probe)
        if probe_result
          inline_rechecks = probe_result[:candidates]
          inline_rechecks_more = probe_result[:has_more]
        end
        page.each do |candidate|
          if exhausted?(deadline, remaining)
            return { expired:, rechecked: 0, processed: seen.size, more: true }
          end

          seen << candidate.id
          outcome = @settlement.expire(candidate)
          if outcome == :locked
            more = true
          elsif outcome
            expired += 1
          end
        end
        if page.size < PAGE_SIZE
          break
        elsif page_index == MAX_PAGES - 1
          more = true
        end
      end

      has_pending_rechecks = inline_rechecks.any?
      # Expiry gets the first pages. Reaching its row limit still leaves
      # a bounded recheck budget when time remains.
      if exhausted?(deadline, remaining)
        more ||= has_pending_rechecks
        return { expired:, rechecked: 0, processed: seen.size, more: }
      end

      unless has_pending_rechecks
        return { expired:, rechecked: 0, processed: seen.size, more: }
      end

      recheck_result = recheck_pass(
        school_id:,
        deadline:,
        remaining:,
        inline_candidates: inline_rechecks,
        inline_has_more: inline_rechecks_more
      )
      rechecked = recheck_result[:rechecked]
      more ||= recheck_result[:more]
      {
        expired:,
        rechecked:,
        processed: seen.size + rechecked,
        more:
      }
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

    def expiry_page(school_id, now, live_now, seen:, probe_rechecks: false)
      # Literal state predicates let generic prepared plans use the partial indexes.
      exclude_sql = seen.any? ? "AND id NOT IN (:seen)" : ""
      binds = { school_id:, now:, live_now:, limit: PAGE_SIZE }
      binds[:seen] = seen if seen.any?
      recheck_cap = [ PAGE_SIZE, MAX_RECHECK_SETTLEMENTS ].min
      if probe_rechecks
        binds[:recheck_limit] = recheck_cap + 1
        probe_sql = <<~SQL.squish
          UNION ALL
          (SELECT id, school_id, occurrence_id, recipient_user_id, resolved_cutoff_at AS due_at, 1 AS row_kind
           FROM cohort_email_recipient_deliveries
           WHERE school_id = :school_id
             AND #{RECHECK_PREDICATE_SQL}
             AND resolved_cutoff_at > :now
           ORDER BY resolved_cutoff_at ASC, id ASC
           LIMIT :recheck_limit)
        SQL
      else
        probe_sql = ""
      end
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        SELECT id, school_id, occurrence_id, recipient_user_id, due_at, row_kind
        FROM (
          (SELECT id, school_id, occurrence_id, recipient_user_id, MIN(due_at) AS due_at, 0 AS row_kind
           FROM (
             (SELECT id, school_id, occurrence_id, recipient_user_id, replay_deadline_at AS due_at
              FROM cohort_email_recipient_deliveries
              WHERE school_id = :school_id AND scrubbed = FALSE
                AND replay_body IS NOT NULL AND replay_deadline_at <= :live_now #{exclude_sql}
              ORDER BY replay_deadline_at ASC, id ASC LIMIT :limit)
             UNION ALL
             (SELECT id, school_id, occurrence_id, recipient_user_id, resolved_cutoff_at AS due_at
              FROM cohort_email_recipient_deliveries
              WHERE school_id = :school_id AND scrubbed = FALSE
                AND state IN ('planned', 'held', 'retryable_uncertain', 'review_required')
                AND resolved_cutoff_at IS NOT NULL AND resolved_cutoff_at <= :now #{exclude_sql}
              ORDER BY resolved_cutoff_at ASC, id ASC LIMIT :limit)
             UNION ALL
             (SELECT id, school_id, occurrence_id, recipient_user_id, attempt_lease_expires_at AS due_at
              FROM cohort_email_recipient_deliveries
              WHERE school_id = :school_id AND scrubbed = FALSE
                AND state = 'authorized'
                AND resolved_cutoff_at <= :now AND attempt_lease_expires_at <= :live_now #{exclude_sql}
              ORDER BY attempt_lease_expires_at ASC, id ASC LIMIT :limit)
           ) candidates
           GROUP BY id, school_id, occurrence_id, recipient_user_id
           ORDER BY MIN(due_at) ASC, id ASC
           LIMIT :limit)
          #{probe_sql}
        ) page_rows
        ORDER BY row_kind ASC, due_at ASC NULLS LAST, id ASC
      SQL
      rows = CohortEmailRecipientDelivery.find_by_sql(sql)
      time_type = CohortEmailRecipientDelivery.type_for_attribute(:resolved_cutoff_at)
      expiries = []
      recheck_rows = []
      rows.each do |row|
        if row[:row_kind].to_i.zero?
          expiries << row
        else
          recheck_rows << CohortEmailRecipientDelivery.instantiate(
            "id" => row.id,
            "school_id" => row.school_id,
            "occurrence_id" => row.occurrence_id,
            "recipient_user_id" => row.recipient_user_id,
            "resolved_cutoff_at" => time_type.cast(row[:due_at])
          )
        end
      end
      probe_result = if probe_rechecks
        { candidates: recheck_rows.first(recheck_cap), has_more: recheck_rows.size > recheck_cap }
      end
      [ expiries, probe_result ]
    end

    # Directly selects pending pre-cutoff signer_review_recheck rows by their
    # marker predicate on every pass (no cross-pass cursor) so newly marked
    # rows are always discovered regardless of cutoff/id order. Contended or
    # skipped rows are excluded only within the current pass so later unlocked
    # rows settle without starvation while remaining strictly bounded.
    def recheck_pass(school_id:, deadline:, remaining:, inline_candidates:, inline_has_more:)
      rechecked = 0
      more = false
      skipped_ids = []
      page_cap = [ PAGE_SIZE, MAX_RECHECK_SETTLEMENTS ].min

      candidates = inline_candidates
      has_more_rows = inline_has_more

      MAX_RECHECK_PAGES.times do |page_index|
        if page_index.positive?
          if exhausted?(deadline, remaining) || rechecked >= MAX_RECHECK_SETTLEMENTS
            more = true
            break
          end

          candidates, has_more_rows = recheck_page(
            school_id:,
            now: @clock.call,
            exclude_ids: skipped_ids,
            limit: page_cap
          )
          break if candidates.empty?
        end

        stopped_early = false
        candidates.each do |candidate|
          if exhausted?(deadline, remaining) || rechecked >= MAX_RECHECK_SETTLEMENTS
            more = true
            stopped_early = true
            break
          end

          outcome = @settlement.recheck_signer_review(candidate)
          if outcome == :locked
            more = true
            skipped_ids << candidate.id
          elsif outcome
            rechecked += 1
          else
            skipped_ids << candidate.id
            more = true if candidate.resolved_cutoff_at && candidate.resolved_cutoff_at <= @clock.call
          end
        end
        break if stopped_early

        if has_more_rows
          if exhausted?(deadline, remaining) || rechecked >= MAX_RECHECK_SETTLEMENTS || page_index == MAX_RECHECK_PAGES - 1
            more = true
            break
          end
        else
          break
        end
      end

      { rechecked:, more: }
    end

    def recheck_page(school_id:, now:, exclude_ids:, limit:)
      exclude_sql = exclude_ids.any? ? "AND id NOT IN (:exclude_ids)" : ""
      binds = { school_id:, now:, limit: limit + 1 }
      binds[:exclude_ids] = exclude_ids if exclude_ids.any?
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        SELECT id, school_id, occurrence_id, recipient_user_id, resolved_cutoff_at
        FROM cohort_email_recipient_deliveries
        WHERE school_id = :school_id
          AND #{RECHECK_PREDICATE_SQL}
          AND resolved_cutoff_at > :now
          #{exclude_sql}
        ORDER BY resolved_cutoff_at ASC, id ASC
        LIMIT :limit
      SQL
      rows = CohortEmailRecipientDelivery.find_by_sql(sql)
      [ rows.first(limit), rows.size > limit ]
    end

    def exhausted?(deadline, remaining)
      @monotonic.call >= deadline || (remaining && remaining.call <= 0)
    end
  end
end
