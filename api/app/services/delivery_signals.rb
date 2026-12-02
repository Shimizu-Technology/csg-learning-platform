# Per-school delivery and job failure counts (W5-SIGNALS #37).
#
# Each failure adds to a shared hourly DeliveryCounter for its school and
# channel. Every failure at or over the channel's threshold asks for a
# SchoolDeliveryAlert, which is deduplicated atomically per school, channel
# and 6-hour bucket (DeliveryAlerts). An outage still failing after the
# bucket turns over therefore alerts again. The alert notifies that school's
# admins and the platform ops list (DeliveryAlertJob). A school's counts never include another
# school's failures. Work that is not per school (most tick tasks) counts as
# the platform, which alerts only the ops list.
#
# Recording never raises and never slows a send for long: it is one upsert
# in its own savepoint, run after the caller's transaction commits or rolls
# back, so a failure that rolls back its own work is still counted and a
# failed write never aborts the caller's transaction.
module DeliverySignals
  WINDOW = 1.hour

  # Failures per hour that raise an alert. Chosen so one bad recipient or a
  # single retried request stays quiet, while a provider outage, a broken
  # sender or a failing task alerts within the hour.
  THRESHOLDS = {
    "email" => 10,          # Resend sends that raised or were rejected
    "push" => 5,            # provider attempts (one per job and provider) that failed
    "message_fanout" => 3,  # message notification or broadcast stages that failed
    "scheduled_task" => 1,  # tick tasks that ended in error
    "github" => 5           # GitHub issue deliveries that failed or were rescheduled
  }.freeze

  CHANNELS = THRESHOLDS.keys.freeze

  class << self
    # school_id nil means the platform (ops only).
    def failure!(school_id, channel, by: 1, detail: nil, now: Time.current)
      channel = channel.to_s
      threshold = THRESHOLDS.fetch(channel)
      DeliveryCounter.after_transaction do
        DeliveryCounter.isolated do
          key = key_for(school_id, channel)
          count = DeliveryCounter.increment!(key, window: WINDOW, now: now, by: by)
          Rails.logger.warn("[DeliverySignal] failure school_id=#{school_id || 'platform'} channel=#{channel} " \
            "count=#{count} threshold=#{threshold}#{" detail=#{detail}" if detail}")
          if count >= threshold
            DeliveryAlerts.raise!(school_id: school_id, kind: "failure:#{channel}", count: count, threshold: threshold,
              window_start: DeliveryCounter.window_start(now, WINDOW), now: now)
          end
        end
      end
    rescue StandardError => error
      log_error(error, school_id, channel)
    end

    # One push failure for each school a failed provider attempt reached.
    # A notification with no school counts for CSG while the flag is off, and
    # for the platform once it is on.
    def push_attempt_failed!(school_ids, provider:, reason:)
      school_ids = [ nil ] if school_ids.empty?
      school_ids.map { |school_id| school_id || (School::CSG_ID unless SchoolContext.enabled?) }.uniq.each do |school_id|
        failure!(school_id, :push, detail: "#{provider} #{reason}")
      end
    end

    # This hour's failures for one school (or the platform): { channel => count }.
    def current(school_id, now: Time.current)
      keys = CHANNELS.index_by { |channel| key_for(school_id, channel) }
      counts = DeliveryCounter.read(keys.keys, window: WINDOW, now: now)
      CHANNELS.index_with { |channel| counts.fetch(key_for(school_id, channel), 0) }
    end

    def key_for(school_id, channel)
      "fail:#{school_id ? "s#{school_id}" : 'platform'}:#{channel}"
    end

    private

    def log_error(error, school_id, channel)
      Rails.logger.error("[DeliverySignal] record_failed school_id=#{school_id || 'platform'} channel=#{channel} error_class=#{error.class.name}")
    end
  end
end
