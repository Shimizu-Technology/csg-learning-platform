module CohortEmails
  class MaintenancePass
    PAGE_SIZE = 50
    MAX_PAGES = 4
    MAX_ROWS = PAGE_SIZE * MAX_PAGES
    MAX_SECONDS = 5
    RECHECK_OCCURRENCE_BATCH = 50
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
      has_review_occurrences = false
      last_now = nil
      saved_continuation = normalize_recheck_continuation(recheck_continuation)
      MAX_PAGES.times do |page_index|
        if exhausted?(deadline, remaining)
          more = true
          expiry_budget_hit = true
          break
        end

        last_now = @clock.call
        page, found_review = expiry_page(school_id, last_now, @live_clock.call, seen:, probe_rechecks: page_index.zero?)
        has_review_occurrences ||= found_review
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

      if expiry_budget_hit || exhausted?(deadline, remaining)
        more ||= has_review_occurrences || saved_continuation.present?
        return { expired:, rechecked: 0, processed: seen.size, more:, recheck_continuation: saved_continuation }
      end

      unless has_review_occurrences
        return { expired:, rechecked: 0, processed: seen.size, more:, recheck_continuation: nil }
      end

      recheck_result = recheck_pass(
        school_id:,
        now: last_now || @clock.call,
        deadline:,
        remaining:,
        continuation: saved_continuation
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
      probe_sql = if probe_rechecks
        <<~SQL.squish
          UNION ALL
          (SELECT NULL::bigint AS id, CAST(:school_id AS bigint) AS school_id, id AS occurrence_id,
                  NULL::bigint AS recipient_user_id, scheduled_at AS due_at,
                  TRUE AS is_recheck_probe
           FROM cohort_email_occurrences
           WHERE school_id = :school_id AND state = 'review_required'
           ORDER BY scheduled_at ASC NULLS LAST, id ASC
           LIMIT 1)
        SQL
      else
        ""
      end
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        SELECT id, school_id, occurrence_id, recipient_user_id, due_at, is_recheck_probe
        FROM (
          (SELECT id, school_id, occurrence_id, recipient_user_id, MIN(due_at) AS due_at,
                  FALSE AS is_recheck_probe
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
        ORDER BY is_recheck_probe ASC, due_at ASC NULLS LAST, id ASC
      SQL
      rows = CohortEmailRecipientDelivery.find_by_sql(sql)
      bool = ActiveModel::Type::Boolean.new
      has_review_occurrences = false
      expiries = rows.reject do |row|
        if bool.cast(row[:is_recheck_probe])
          has_review_occurrences = true
          true
        else
          false
        end
      end
      [ expiries, has_review_occurrences ]
    end

    # Bounded, indexed discovery of pre-cutoff signer_review_recheck rows.
    # Uses idx_cohort_email_occurrences_active_scan (school_id, state, scheduled_at, id)
    # so steady state (zero review_required occurrences) touches zero deliveries,
    # and bounds per-query delivery reads with a materialized keyset slice over
    # idx_cohort_email_deliveries_occ_user plus an interruptible continuation cursor.
    def recheck_pass(school_id:, now:, deadline:, remaining:, continuation:)
      rechecked = 0
      scanned = 0
      interrupted_cursor = nil
      incoming_retry_from_start = continuation&.fetch("retry_from_start", false) == true
      had_lock = incoming_retry_from_start
      first_locked_cursor = nil
      occ_cursor = continuation

      if continuation && continuation["after_user_id"].is_a?(Integer)
        occ_id = continuation["occurrence_id"]
        if CohortEmailOccurrence.where(school_id:, id: occ_id, state: "review_required").exists?
          status, next_after, scanned, rechecked, locked_cursor = scan_occurrence_rechecks(
            school_id:, occurrence_id: occ_id, scheduled_at: continuation["scheduled_at"],
            after_user_id: continuation["after_user_id"], now:, deadline:, remaining:,
            scanned:, rechecked:
          )
          if locked_cursor
            had_lock = true
            first_locked_cursor ||= locked_cursor
          end
          if status == :interrupted
            interrupted_cursor = build_cursor(
              occurrence_id: occ_id,
              scheduled_at: continuation["scheduled_at"],
              after_user_id: next_after,
              retry_from_start: had_lock
            )
          end
        end
      end

      unless interrupted_cursor
        loop do
          occurrences = review_required_occurrences(school_id, after: occ_cursor, limit: RECHECK_OCCURRENCE_BATCH)
          break if occurrences.empty?

          occurrences.each do |occ_id, occ_scheduled_at|
            scheduled_at_iso = occ_scheduled_at&.utc&.iso8601(6)
            if recheck_budget_exhausted?(deadline, remaining, scanned, rechecked)
              interrupted_cursor = build_cursor(
                occurrence_id: occ_id,
                scheduled_at: scheduled_at_iso,
                after_user_id: 0,
                retry_from_start: had_lock
              )
              break
            end

            status, next_after, scanned, rechecked, locked_cursor = scan_occurrence_rechecks(
              school_id:, occurrence_id: occ_id, scheduled_at: scheduled_at_iso,
              after_user_id: 0, now:, deadline:, remaining:,
              scanned:, rechecked:
            )
            if locked_cursor
              had_lock = true
              first_locked_cursor ||= locked_cursor
            end
            if status == :interrupted
              interrupted_cursor = build_cursor(
                occurrence_id: occ_id,
                scheduled_at: scheduled_at_iso,
                after_user_id: next_after,
                retry_from_start: had_lock
              )
              break
            end

            occ_cursor = build_cursor(occurrence_id: occ_id, scheduled_at: scheduled_at_iso, after_user_id: nil)
          end

          break if interrupted_cursor || occurrences.size < RECHECK_OCCURRENCE_BATCH
        end
      end

      if interrupted_cursor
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

    def scan_occurrence_rechecks(school_id:, occurrence_id:, scheduled_at:, after_user_id:, now:, deadline:, remaining:, scanned:, rechecked:)
      cursor_user_id = after_user_id
      locked_cursor = nil
      loop do
        if recheck_budget_exhausted?(deadline, remaining, scanned, rechecked)
          return [ :interrupted, cursor_user_id, scanned, rechecked, locked_cursor ]
        end

        candidates, last_user_id, slice_count = recheck_slice(
          school_id:, occurrence_id:, after_user_id: cursor_user_id, now:, limit: RECHECK_SLICE_SIZE
        )
        scanned += slice_count
        break if slice_count.zero?

        candidates.each do |candidate|
          if exhausted?(deadline, remaining) || rechecked >= MAX_RECHECK_SETTLEMENTS
            rewind_user_id = [ candidate.recipient_user_id.to_i - 1, 0 ].max
            return [ :interrupted, rewind_user_id, scanned, rechecked, locked_cursor ]
          end

          outcome = @settlement.recheck_signer_review(candidate)
          if outcome == :locked
            locked_cursor ||= build_cursor(
              occurrence_id:,
              scheduled_at:,
              after_user_id: [ candidate.recipient_user_id.to_i - 1, 0 ].max
            )
          elsif outcome
            rechecked += 1
          end
        end

        cursor_user_id = last_user_id
        break if slice_count < RECHECK_SLICE_SIZE
      end
      [ :done, nil, scanned, rechecked, locked_cursor ]
    end

    def review_required_occurrences(school_id, after:, limit:)
      if after.nil?
        sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { school_id:, limit: } ])
          SELECT id, scheduled_at
          FROM cohort_email_occurrences
          WHERE school_id = :school_id
            AND state = 'review_required'
          ORDER BY scheduled_at ASC NULLS LAST, id ASC
          LIMIT :limit
        SQL
        return parse_occurrence_rows(CohortEmailOccurrence.connection.select_rows(sql, "CohortEmailMaintenance RecheckOccurrences"))
      end

      after_id = after.fetch("occurrence_id")
      after_scheduled_at = parse_cursor_time(after["scheduled_at"])
      if after_scheduled_at
        sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { school_id:, after_scheduled_at:, after_id:, limit: } ])
          SELECT id, scheduled_at
          FROM cohort_email_occurrences
          WHERE school_id = :school_id
            AND state = 'review_required'
            AND scheduled_at IS NOT NULL
            AND (scheduled_at, id) > (:after_scheduled_at, :after_id)
          ORDER BY scheduled_at ASC, id ASC
          LIMIT :limit
        SQL
        rows = parse_occurrence_rows(CohortEmailOccurrence.connection.select_rows(sql, "CohortEmailMaintenance RecheckOccurrences"))
        return rows if rows.size >= limit

        tail_sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { school_id:, limit: limit - rows.size } ])
          SELECT id, scheduled_at
          FROM cohort_email_occurrences
          WHERE school_id = :school_id
            AND state = 'review_required'
            AND scheduled_at IS NULL
          ORDER BY id ASC
          LIMIT :limit
        SQL
        rows + parse_occurrence_rows(CohortEmailOccurrence.connection.select_rows(tail_sql, "CohortEmailMaintenance RecheckNullOccurrences"))
      else
        sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { school_id:, after_id:, limit: } ])
          SELECT id, scheduled_at
          FROM cohort_email_occurrences
          WHERE school_id = :school_id
            AND state = 'review_required'
            AND scheduled_at IS NULL
            AND id > :after_id
          ORDER BY id ASC
          LIMIT :limit
        SQL
        parse_occurrence_rows(CohortEmailOccurrence.connection.select_rows(sql, "CohortEmailMaintenance RecheckNullOccurrences"))
      end
    end

    def parse_occurrence_rows(rows)
      time_type = CohortEmailOccurrence.type_for_attribute(:scheduled_at)
      rows.map { |id, scheduled_at| [ id.to_i, time_type.cast(scheduled_at) ] }
    end

    def recheck_slice(school_id:, occurrence_id:, after_user_id:, now:, limit:)
      binds = { school_id:, occurrence_id:, after_user_id:, now:, limit: }
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, binds ])
        WITH slice AS MATERIALIZED (
          SELECT id, school_id, occurrence_id, recipient_user_id, state, reason_code,
                 scrubbed, resolved_cutoff_at, dispatch_timing
          FROM cohort_email_recipient_deliveries
          WHERE school_id = :school_id
            AND occurrence_id = :occurrence_id
            AND recipient_user_id IS NOT NULL
            AND recipient_user_id > :after_user_id
          ORDER BY school_id ASC, occurrence_id ASC, recipient_user_id ASC
          LIMIT :limit
        ),
        meta AS (
          SELECT MAX(recipient_user_id) AS last_user_id, COUNT(*) AS slice_count FROM slice
        )
        SELECT s.id, s.school_id, s.occurrence_id, s.recipient_user_id,
               meta.last_user_id, meta.slice_count
        FROM meta
        LEFT JOIN slice s
          ON s.scrubbed = FALSE
         AND s.state = 'review_required'
         AND s.resolved_cutoff_at IS NOT NULL
         AND s.resolved_cutoff_at > :now
         AND s.dispatch_timing ->> 'signer_review_recheck' = 'true'
        ORDER BY s.recipient_user_id ASC NULLS LAST
      SQL
      rows = CohortEmailRecipientDelivery.connection.select_rows(sql, "CohortEmailMaintenance RecheckSlice")
      return [ [], after_user_id, 0 ] if rows.empty?

      last_user_id = rows.first[4]&.to_i || after_user_id
      slice_count = rows.first[5].to_i
      candidates = rows.filter_map do |id, row_school_id, row_occurrence_id, recipient_user_id, _, _|
        next unless id

        CohortEmailRecipientDelivery.instantiate(
          "id" => id.to_i,
          "school_id" => row_school_id.to_i,
          "occurrence_id" => row_occurrence_id.to_i,
          "recipient_user_id" => recipient_user_id.to_i
        )
      end
      [ candidates, last_user_id, slice_count ]
    end

    def normalize_recheck_continuation(raw)
      return nil unless raw.is_a?(Hash)

      data = raw.stringify_keys
      occ_id = data["occurrence_id"]
      return nil unless PhaseBindingValidator.id?(occ_id)

      scheduled_at = data["scheduled_at"]
      if scheduled_at.present?
        return nil unless scheduled_at.is_a?(String) && parse_cursor_time(scheduled_at)
      else
        scheduled_at = nil
      end
      after_user_id = data["after_user_id"]
      unless after_user_id.nil? || (after_user_id.is_a?(Integer) && after_user_id >= 0)
        return nil
      end

      build_cursor(
        occurrence_id: occ_id,
        scheduled_at:,
        after_user_id:,
        retry_from_start: data["retry_from_start"] == true
      )
    end

    def build_cursor(occurrence_id:, scheduled_at:, after_user_id:, retry_from_start: false)
      cursor = {
        "occurrence_id" => occurrence_id,
        "scheduled_at" => scheduled_at,
        "after_user_id" => after_user_id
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
