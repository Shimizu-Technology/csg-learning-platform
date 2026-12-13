module CohortEmails
  class MaintenancePass
    PAGE_SIZE = 50
    MAX_PAGES = 4
    MAX_ROWS = PAGE_SIZE * MAX_PAGES
    MAX_SECONDS = 5
    RECHECK_SLICE_SIZE = 200
    MAX_RECHECK_SCAN_ROWS = 2_000
    MAX_RECHECK_SETTLEMENTS = PAGE_SIZE

    def initialize(clock: -> { Time.current }, live_clock: clock, monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @clock, @live_clock, @monotonic = clock, live_clock, monotonic
      @settlement = Settlement.new(clock:, live_clock:)
    end

    # Invoked independently of send eligibility. Each row has a short,
    # ordered transaction that rechecks its expiry under L11.
    def call(school_id:, remaining: nil, recheck_continuation: nil)
      Transport.require_committed_transaction!
      deadline = @monotonic.call + MAX_SECONDS
      seen = []
      expired = 0
      more = false
      expiry_budget_hit = false
      inline_rechecks = []
      inline_more_cursor = nil
      inline_scanned = 0
      last_now = nil
      saved_continuation = normalize_recheck_continuation(recheck_continuation)
      MAX_PAGES.times do |page_index|
        if exhausted?(deadline, remaining)
          more = true
          expiry_budget_hit = true
          break
        end

        last_now = @clock.call
        probe = page_index.zero? && saved_continuation.nil?
        page, probe_result = expiry_page(school_id, last_now, @live_clock.call, seen:, probe_rechecks: probe)
        if probe_result
          inline_rechecks = probe_result[:candidates]
          inline_more_cursor = probe_result[:more_cursor]
          inline_scanned = probe_result[:scanned]
        end
        page.each do |candidate|
          if exhausted?(deadline, remaining)
            return { expired:, rechecked: 0, processed: seen.size, more: true, recheck_continuation: saved_continuation }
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
          expiry_budget_hit = true
        end
      end

      has_pending_rechecks = inline_rechecks.any? || inline_more_cursor.present? || saved_continuation.present?
      if expiry_budget_hit || exhausted?(deadline, remaining)
        more ||= has_pending_rechecks
        return { expired:, rechecked: 0, processed: seen.size, more:, recheck_continuation: saved_continuation }
      end

      unless has_pending_rechecks
        return { expired:, rechecked: 0, processed: seen.size, more:, recheck_continuation: nil }
      end

      recheck_result = recheck_pass(
        school_id:,
        now: last_now || @clock.call,
        deadline:,
        remaining:,
        continuation: saved_continuation,
        inline_candidates: inline_rechecks,
        inline_more_cursor:,
        inline_scanned:
      )
      rechecked = recheck_result[:rechecked]
      more ||= recheck_result[:more]
      {
        expired:,
        rechecked:,
        processed: seen.size + rechecked,
        more:,
        recheck_continuation: recheck_result[:continuation]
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
      if probe_rechecks
        recheck_limit = [ RECHECK_SLICE_SIZE, MAX_RECHECK_SCAN_ROWS ].min
        binds[:recheck_limit] = recheck_limit
        cte_sql = <<~SQL.squish
          WITH recheck_slice AS MATERIALIZED (
            SELECT id, school_id, occurrence_id, recipient_user_id, state, reason_code,
                   scrubbed, resolved_cutoff_at, dispatch_timing
            FROM cohort_email_recipient_deliveries
            WHERE school_id = :school_id
              AND state IN ('planned', 'held', 'retryable_uncertain', 'review_required')
              AND resolved_cutoff_at IS NOT NULL
              AND resolved_cutoff_at > :now
            ORDER BY resolved_cutoff_at ASC, id ASC
            LIMIT :recheck_limit
          ),
          recheck_meta AS (
            SELECT COUNT(*) AS slice_count,
                   (SELECT resolved_cutoff_at FROM recheck_slice ORDER BY resolved_cutoff_at DESC, id DESC LIMIT 1) AS last_cutoff_at,
                   (SELECT id FROM recheck_slice ORDER BY resolved_cutoff_at DESC, id DESC LIMIT 1) AS last_id
            FROM recheck_slice
          )
        SQL
        probe_sql = <<~SQL.squish
          UNION ALL
          (SELECT id, school_id, occurrence_id, recipient_user_id, resolved_cutoff_at AS due_at,
                  1 AS row_kind, 0::bigint AS slice_count
           FROM recheck_slice
           WHERE scrubbed = FALSE
             AND state = 'review_required'
             AND reason_code = 'signer_needs_reassignment'
             AND dispatch_timing ->> 'signer_review_recheck' = 'true'
           ORDER BY resolved_cutoff_at ASC, id ASC)
          UNION ALL
          (SELECT last_id AS id, CAST(:school_id AS bigint) AS school_id, NULL::bigint AS occurrence_id,
                  NULL::bigint AS recipient_user_id, last_cutoff_at AS due_at,
                  2 AS row_kind, slice_count
           FROM recheck_meta
           WHERE slice_count >= :recheck_limit)
        SQL
      else
        cte_sql = ""
        probe_sql = ""
      end
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        #{cte_sql}
        SELECT id, school_id, occurrence_id, recipient_user_id, due_at, row_kind, slice_count
        FROM (
          (SELECT id, school_id, occurrence_id, recipient_user_id, MIN(due_at) AS due_at,
                  0 AS row_kind, 0::bigint AS slice_count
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
      candidates = []
      more_cursor = nil
      scanned = 0
      rows.each do |row|
        case row[:row_kind].to_i
        when 0
          expiries << row
        when 1
          candidates << CohortEmailRecipientDelivery.instantiate(
            "id" => row.id,
            "school_id" => row.school_id,
            "occurrence_id" => row.occurrence_id,
            "recipient_user_id" => row.recipient_user_id,
            "resolved_cutoff_at" => time_type.cast(row[:due_at])
          )
        when 2
          last_cutoff_at = time_type.cast(row[:due_at])
          last_id = row[:id]&.to_i
          scanned = row[:slice_count].to_i
          more_cursor = build_cursor(resolved_cutoff_at: last_cutoff_at, after_id: last_id) if last_cutoff_at && last_id
        end
      end
      probe_result = probe_rechecks ? { candidates:, more_cursor:, scanned: } : nil
      [ expiries, probe_result ]
    end

    # Bounded, indexed discovery of pre-cutoff signer_review_recheck rows.
    # Uses idx_cohort_email_deliveries_cutoff_expiry (school_id, resolved_cutoff_at, id)
    # over non-terminal cutoff states with resolved_cutoff_at > now so terminal child
    # history and time-expired review parents are never traversed, while pending
    # pre-cutoff children under both review_required and completed parents remain
    # discoverable in exact (resolved_cutoff_at, id) keyset order.
    def recheck_pass(school_id:, now:, deadline:, remaining:, continuation:, inline_candidates: [], inline_more_cursor: nil, inline_scanned: 0)
      rechecked = 0
      scanned = inline_scanned
      interrupted = false
      interrupted_cursor = nil
      incoming_retry_from_start = continuation&.fetch("retry_from_start", false) == true
      had_lock = incoming_retry_from_start
      first_locked_cursor = nil

      if inline_candidates.any?
        inline_candidates.each do |candidate|
          if exhausted?(deadline, remaining) || rechecked >= MAX_RECHECK_SETTLEMENTS
            interrupted = true
            interrupted_cursor = build_cursor(
              resolved_cutoff_at: candidate.resolved_cutoff_at,
              after_id: [ candidate.id - 1, 0 ].max,
              retry_from_start: had_lock
            )
            break
          end

          outcome = @settlement.recheck_signer_review(candidate)
          if outcome == :locked
            had_lock = true
            first_locked_cursor ||= build_cursor(
              resolved_cutoff_at: candidate.resolved_cutoff_at,
              after_id: [ candidate.id - 1, 0 ].max
            )
          elsif outcome
            rechecked += 1
          end
        end
      end

      active_cursor = continuation || inline_more_cursor
      if !interrupted && active_cursor
        cursor_cutoff = parse_cursor_time(active_cursor["resolved_cutoff_at"])
        cursor_id = active_cursor["after_id"]

        loop do
          if recheck_budget_exhausted?(deadline, remaining, scanned, rechecked)
            interrupted = true
            interrupted_cursor = if cursor_cutoff
              build_cursor(resolved_cutoff_at: cursor_cutoff, after_id: cursor_id, retry_from_start: had_lock)
            else
              active_cursor
            end
            break
          end

          slice_limit = [ RECHECK_SLICE_SIZE, MAX_RECHECK_SCAN_ROWS - scanned ].min
          candidates, last_cutoff_at, last_id, slice_count = recheck_slice(
            school_id:,
            now:,
            after_cutoff: cursor_cutoff,
            after_id: cursor_id,
            limit: slice_limit
          )
          scanned += slice_count
          break if slice_count.zero?

          candidates.each do |candidate|
            if exhausted?(deadline, remaining) || rechecked >= MAX_RECHECK_SETTLEMENTS
              interrupted = true
              interrupted_cursor = build_cursor(
                resolved_cutoff_at: candidate.resolved_cutoff_at,
                after_id: [ candidate.id - 1, 0 ].max,
                retry_from_start: had_lock
              )
              break
            end

            outcome = @settlement.recheck_signer_review(candidate)
            if outcome == :locked
              had_lock = true
              first_locked_cursor ||= build_cursor(
                resolved_cutoff_at: candidate.resolved_cutoff_at,
                after_id: [ candidate.id - 1, 0 ].max
              )
            elsif outcome
              rechecked += 1
            end
          end
          break if interrupted

          cursor_cutoff = last_cutoff_at
          cursor_id = last_id
          break if slice_count < slice_limit
        end
      end

      if interrupted
        { rechecked:, more: true, continuation: interrupted_cursor }
      elsif incoming_retry_from_start
        # An earlier pass skipped a locked row before this pass's starting cursor;
        # restart from the beginning so earlier skipped rows are revisited before clearing.
        { rechecked:, more: true, continuation: nil }
      elsif had_lock
        # Sweep reached the end after skipping at least one locked row in this pass;
        # retry from the earliest locked cursor in this pass.
        { rechecked:, more: true, continuation: first_locked_cursor }
      else
        { rechecked:, more: false, continuation: nil }
      end
    end

    def recheck_slice(school_id:, now:, after_cutoff:, after_id:, limit:)
      binds = { school_id:, now:, limit: }
      keyset_sql = if after_cutoff && after_id
        binds[:after_cutoff] = after_cutoff
        binds[:after_id] = after_id
        "AND (resolved_cutoff_at, id) > (:after_cutoff, :after_id)"
      else
        ""
      end
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        WITH slice AS MATERIALIZED (
          SELECT id, school_id, occurrence_id, recipient_user_id, state, reason_code,
                 scrubbed, resolved_cutoff_at, dispatch_timing
          FROM cohort_email_recipient_deliveries
          WHERE school_id = :school_id
            AND state IN ('planned', 'held', 'retryable_uncertain', 'review_required')
            AND resolved_cutoff_at IS NOT NULL
            AND resolved_cutoff_at > :now
            #{keyset_sql}
          ORDER BY resolved_cutoff_at ASC, id ASC
          LIMIT :limit
        ),
        meta AS (
          SELECT COUNT(*) AS slice_count,
                 (SELECT resolved_cutoff_at FROM slice ORDER BY resolved_cutoff_at DESC, id DESC LIMIT 1) AS last_cutoff_at,
                 (SELECT id FROM slice ORDER BY resolved_cutoff_at DESC, id DESC LIMIT 1) AS last_id
          FROM slice
        )
        SELECT s.id, s.school_id, s.occurrence_id, s.recipient_user_id, s.resolved_cutoff_at,
               meta.last_cutoff_at, meta.last_id, meta.slice_count
        FROM meta
        LEFT JOIN slice s
          ON s.scrubbed = FALSE
         AND s.state = 'review_required'
         AND s.reason_code = 'signer_needs_reassignment'
         AND s.dispatch_timing ->> 'signer_review_recheck' = 'true'
        ORDER BY s.resolved_cutoff_at ASC NULLS LAST, s.id ASC NULLS LAST
      SQL
      rows = CohortEmailRecipientDelivery.connection.select_rows(sql, "CohortEmailMaintenance RecheckSlice")
      return [ [], after_cutoff, after_id, 0 ] if rows.empty?

      time_type = CohortEmailRecipientDelivery.type_for_attribute(:resolved_cutoff_at)
      last_cutoff_at = time_type.cast(rows.first[5]) || after_cutoff
      last_id = rows.first[6]&.to_i || after_id
      slice_count = rows.first[7].to_i
      candidates = rows.filter_map do |id, row_school_id, row_occurrence_id, recipient_user_id, resolved_cutoff_at, _, _, _|
        next unless id

        CohortEmailRecipientDelivery.instantiate(
          "id" => id.to_i,
          "school_id" => row_school_id.to_i,
          "occurrence_id" => row_occurrence_id.to_i,
          "recipient_user_id" => recipient_user_id&.to_i,
          "resolved_cutoff_at" => time_type.cast(resolved_cutoff_at)
        )
      end
      [ candidates, last_cutoff_at, last_id, slice_count ]
    end

    def normalize_recheck_continuation(raw)
      return nil unless raw.is_a?(Hash)

      data = raw.stringify_keys
      cutoff_time = parse_cursor_time(data["resolved_cutoff_at"])
      return nil unless cutoff_time

      after_id = data["after_id"]
      return nil unless after_id.is_a?(Integer) && after_id >= 0

      build_cursor(
        resolved_cutoff_at: cutoff_time,
        after_id:,
        retry_from_start: data["retry_from_start"] == true
      )
    end

    def build_cursor(resolved_cutoff_at:, after_id:, retry_from_start: false)
      cursor = {
        "resolved_cutoff_at" => resolved_cutoff_at.utc.iso8601(6),
        "after_id" => after_id
      }
      cursor["retry_from_start"] = true if retry_from_start
      cursor
    end

    def parse_cursor_time(value)
      return nil unless value.is_a?(String) && value.present?

      Time.iso8601(value)
    rescue ArgumentError
      nil
    end

    def recheck_budget_exhausted?(deadline, remaining, scanned, rechecked)
      exhausted?(deadline, remaining) || scanned >= MAX_RECHECK_SCAN_ROWS || rechecked >= MAX_RECHECK_SETTLEMENTS
    end

    def exhausted?(deadline, remaining)
      @monotonic.call >= deadline || (remaining && remaining.call <= 0)
    end
  end
end
