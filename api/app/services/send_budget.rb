# Per-school daily send budgets and the spam hold (W5-SEND-BUDGET #38).
#
# Every email, push and announcement a school sends is counted in a shared
# daily DeliveryCounter. A school listed in ACTIVE_SCHOOL_SLUGS is enforced:
# going over a budget, or tripping the complaint or bounce rate, records a
# SchoolSendHold that pauses all three channels until a school admin releases
# it. Every other school (all of production while the flag is off, CSG
# included) runs in shadow mode: it is counted and a would-be hold is logged,
# but nothing is ever refused.
#
# Paused sends are dropped, not queued: a learner does not get yesterday's
# reminders in a burst after a release.
module SendBudget
  WINDOW = 1.day

  # Daily limits, each at least 5-10x CSG's heaviest plausible day from the
  # current send patterns (see docs/DEPLOYMENT.md, "Delivery signals and send
  # holds"). SCHOOL_SEND_BUDGETS overrides them per school slug, for example
  # {"csg":{"email":8000}}.
  DEFAULT_LIMITS = {
    "email" => 5_000,
    "push" => 50_000,
    "announcements" => 100
  }.freeze

  HOLD_REASONS = {
    "email" => "email_budget",
    "push" => "push_budget",
    "announcements" => "announcement_budget"
  }.freeze

  CHANNELS = DEFAULT_LIMITS.keys.freeze

  # Complaint and bounce rates over the trailing week of accepted mail. Both
  # need a minimum volume and a minimum number of events, so a handful of
  # typos in a small school never pauses it. Gmail asks senders to stay
  # below a 0.3% spam rate; Resend reviews accounts above a 4% bounce rate.
  REPUTATION_WINDOW = 7.days
  REPUTATION_MIN_SENT = 50
  COMPLAINT_MIN = 3
  COMPLAINT_RATE = 0.003
  BOUNCE_MIN = 10
  BOUNCE_RATE = 0.04

  Decision = Data.define(:status, :school_id, :channel, :count, :limit, :hold) do
    def allowed? = status == :allowed

    def message = hold&.staff_message || "Sending is paused for this school."
  end

  class << self
    # Decides whether `by` sends may go out, and counts them.
    #
    # The decision is one read (the school's slug, its active hold and
    # today's count) in its own savepoint, so it takes no row lock and a
    # failure never aborts the caller's transaction; it fails open. The
    # increment is written once the caller's transaction ends
    # (DeliveryCounter.after_transaction): `charge_on: :commit` charges only
    # work that committed (a posted update); `:any` also charges a send whose
    # transaction rolled back after it went out (email, push).
    #
    # Two sends can both read the last free slot and both go out. The
    # increment returns the new total, so the step that takes the school over
    # its budget trips the hold right then: a burst can overshoot by its own
    # size, but never stays unheld.
    def consume(school_id, channel, by: 1, now: Time.current, charge_on: :any)
      channel = channel.to_s
      school_id ||= School::CSG_ID
      key = key_for(school_id, channel)
      window_start = DeliveryCounter.window_start(now, WINDOW)
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { school_id: school_id, key: key, window_start: window_start } ])
        SELECT (SELECT slug FROM schools WHERE id = :school_id), hold.id, hold.reason,
          (SELECT count FROM delivery_counters WHERE key = :key AND window_start = :window_start)
        FROM (SELECT 1) AS one
        LEFT JOIN LATERAL (
          SELECT id, reason FROM school_send_holds WHERE school_id = :school_id AND released_at IS NULL LIMIT 1
        ) AS hold ON TRUE
      SQL
      slug, hold_id, hold_reason, current = DeliveryCounter.write(sql, "SendBudget Check").first
      current = current.to_i
      limit = limit_for(slug, channel)
      enforced = enforced_slug?(slug)
      reason = HOLD_REASONS.fetch(channel)
      detail = ->(count) { { "channel" => channel, "count" => count, "limit" => limit, "window_start" => window_start.iso8601 } }

      if enforced && hold_id
        return decision(:held, school_id, channel, current, limit, SchoolSendHold.new(id: hold_id, school_id: school_id, reason: hold_reason))
      elsif enforced && current + by > limit
        DeliveryCounter.after_transaction { trip!(school_id, reason, detail.call(current + by), now: now) }
        return decision(:held, school_id, channel, current, limit, SchoolSendHold.new(school_id: school_id, reason: reason))
      end

      DeliveryCounter.after_transaction(on: charge_on) do
        total = DeliveryCounter.increment!(key, window: WINDOW, now: now, by: by)
        if total > limit && enforced
          trip!(school_id, reason, detail.call(total), now: now)
        elsif total > limit && total - by <= limit
          Rails.logger.warn("[SendBudget] would_hold school_id=#{school_id} channel=#{channel} count=#{total} limit=#{limit}")
        end
      end
      decision(:allowed, school_id, channel, current + by, limit)
    rescue ActiveRecord::ActiveRecordError => error
      # Counting must never stop a send: fail open and say so in the logs.
      Rails.logger.error("[SendBudget] check_failed school_id=#{school_id} channel=#{channel} error_class=#{error.class.name}")
      decision(:allowed, school_id, channel, 0, nil)
    end

    # Test mail uses the same counter as live mail. Locking it across the
    # check and increment prevents concurrent tests from taking the last slot.
    # Enforce the limit and existing holds even when live mail is in shadow mode.
    def consume_test_email(school, now: Time.current)
      key = key_for(school.id, "email")
      limit = limit_for(school.slug, "email")

      DeliveryCounter.isolated do
        next :held if SchoolSendHold.active_for(school.id)

        current = DeliveryCounter.increment!(key, window: WINDOW, now: now, by: 0)
        next :held if SchoolSendHold.active_for(school.id)
        next :exhausted if current >= limit

        DeliveryCounter.increment!(key, window: WINDOW, now: now)
        :allowed
      end
    end

    # Records the school's hold (if it has none) and alerts once per hold.
    def trip!(school_id, reason, detail, now: Time.current)
      DeliveryCounter.isolated do
        hold = SchoolSendHold.trip!(school_id, reason, detail)
        if hold
          Rails.logger.warn("[SendBudget] hold_tripped school_id=#{school_id} reason=#{reason} detail=#{detail.to_json}")
          DeliveryAlerts.raise!(school_id: school_id, kind: "hold:#{reason}", count: detail.fetch("count", 0).to_i,
            threshold: detail.fetch("limit", 0).to_i, window_start: now, dedupe_key: "hold:#{hold.id}", now: now)
          hold
        else
          SchoolSendHold.active_for(school_id)
        end
      end
    end

    # Called when a bounce or complaint arrives for one of the school's sends.
    def evaluate_mail_reputation(school_id, now: Time.current)
      DeliveryCounter.isolated { evaluate_mail_reputation_now(school_id, now) }
    end

    def evaluate_mail_reputation_now(school_id, now)
      stats = mail_reputation(school_id, now: now)
      reason = if stats[:sent] >= REPUTATION_MIN_SENT && stats[:complaints] >= COMPLAINT_MIN && stats[:complaints] >= stats[:sent] * COMPLAINT_RATE
        "complaint_rate"
      elsif stats[:sent] >= REPUTATION_MIN_SENT && stats[:bounces] >= BOUNCE_MIN && stats[:bounces] >= stats[:sent] * BOUNCE_RATE
        "bounce_rate"
      end
      return stats.merge(reason: nil) unless reason

      detail = stats.transform_keys(&:to_s).merge("window_days" => REPUTATION_WINDOW.in_days.to_i)
      if enforced_school_id?(school_id)
        trip!(school_id, reason, detail.merge("count" => stats[reason == "complaint_rate" ? :complaints : :bounces]), now: now)
      else
        Rails.logger.warn("[SendBudget] would_hold school_id=#{school_id} reason=#{reason} detail=#{detail.to_json}")
      end
      stats.merge(reason: reason)
    end
    private :evaluate_mail_reputation_now

    RECONCILE_BATCH = 500

    # Evaluates stored bounce and complaint events not yet checked: their
    # accepted send was recorded after the webhook (PendingSchoolMailAcceptance),
    # or the webhook's check failed. Each school is evaluated once per run.
    # Events past the rate window, or with no send of ours (the Resend account
    # is shared), are marked checked once they can no longer count.
    def reconcile_reputation_events!(now: Time.current, metrics: {})
      pending = ResendMailEvent.where(reputation_checked_at: nil)
      rows = pending.joins("INNER JOIN school_mail_deliveries ON school_mail_deliveries.provider_id = resend_mail_events.provider_id")
        .order("resend_mail_events.created_at").limit(RECONCILE_BATCH).pluck("resend_mail_events.id", "school_mail_deliveries.school_id")
      checked = []
      rows.group_by(&:last).each do |school_id, events|
        evaluate_mail_reputation(school_id, now: now)
        checked.concat(events.map(&:first))
      rescue ActiveRecord::ActiveRecordError => error
        Rails.logger.error("[SendBudget] reputation_reconcile_failed school_id=#{school_id} error_class=#{error.class.name}")
      end
      ResendMailEvent.where(id: checked).update_all(reputation_checked_at: now) if checked.any?
      expired = pending.where(created_at: ...(now - REPUTATION_WINDOW)).limit(RECONCILE_BATCH).pluck(:id)
      ResendMailEvent.where(id: expired).update_all(reputation_checked_at: now) if expired.any?
      metrics[:reputation_checked] = checked.size
      metrics[:reputation_expired] = expired.size
      metrics
    end

    def mail_reputation(school_id, now: Time.current)
      since = [ now - REPUTATION_WINDOW, SchoolSendHold.last_reputation_release_at(school_id) ].compact.max
      sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, { school_id: school_id, since: since } ])
        SELECT COUNT(*),
          COUNT(*) FILTER (WHERE EXISTS (
            SELECT 1 FROM resend_mail_events e WHERE e.provider_id = d.provider_id
              AND e.recipient_digest = d.recipient_digest AND e.kind = 'email.complained')),
          COUNT(*) FILTER (WHERE EXISTS (
            SELECT 1 FROM resend_mail_events e WHERE e.provider_id = d.provider_id
              AND e.recipient_digest = d.recipient_digest AND e.kind = 'email.bounced' AND e.suppress))
        FROM school_mail_deliveries d
        WHERE d.school_id = :school_id AND d.created_at >= :since
      SQL
      sent, complaints, bounces = ApplicationRecord.with_connection { |connection| connection.select_rows(sql).first }.map(&:to_i)
      { sent: sent, complaints: complaints, bounces: bounces }
    end

    # Today's counts for one school: { channel => count }.
    def usage(school_id, now: Time.current)
      keys = CHANNELS.index_by { |channel| key_for(school_id, channel) }
      counts = DeliveryCounter.read(keys.keys, window: WINDOW, now: now)
      CHANNELS.index_with { |channel| counts.fetch(key_for(school_id, channel), 0) }
    end

    def limit_for(slug, channel)
      entry = overrides[slug.to_s]
      override = entry[channel] if entry.is_a?(Hash)
      override.is_a?(Integer) && override.positive? ? override : DEFAULT_LIMITS.fetch(channel)
    end

    def enforced_school_id?(school_id)
      slugs = SchoolContext.active_slugs
      slugs.any? && School.where(id: school_id, slug: slugs).exists?
    end

    def enforced_slug?(slug)
      slug.present? && SchoolContext.active_slugs.include?(slug)
    end

    def key_for(school_id, channel)
      "send:s#{school_id}:#{channel}"
    end

    private

    def decision(status, school_id, channel, count, limit, hold = nil)
      Rails.logger.warn("[SendBudget] refused school_id=#{school_id} channel=#{channel} reason=#{hold&.reason}") if status == :held
      Decision.new(status: status, school_id: school_id, channel: channel, count: count, limit: limit, hold: hold)
    end

    def overrides
      raw = ENV["SCHOOL_SEND_BUDGETS"].to_s
      return {} if raw.blank?

      parsed = JSON.parse(raw)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError
      Rails.logger.error("[SendBudget] SCHOOL_SEND_BUDGETS is not valid JSON; using defaults")
      {}
    end
  end
end
