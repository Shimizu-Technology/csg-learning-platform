class DbBackupFreshness
  ALERT_CHECKPOINT = "db_backup_freshness/alert"
  DEFAULT_PREFIX = "db-backups/neon-production/"
  ALERT_COOLDOWN = 6.hours

  def self.preview
    { would_check_backup: ENV["DB_BACKUP_BUCKET"].present? }
  end

  def initialize(client: nil)
    @client = client
  end

  def call(now:, metrics:)
    bucket = ENV["DB_BACKUP_BUCKET"].presence
    return unless bucket

    max_age = Integer(ENV["DB_BACKUP_MAX_AGE_HOURS"].presence || "26", 10)
    raise ArgumentError, "DB_BACKUP_MAX_AGE_HOURS must be positive" unless max_age.positive?

    metrics[:claimed] += 1
    newest = latest_backup(bucket, now.utc.to_date)
    return if newest && newest >= now - max_age.hours

    # The tick's global lock serializes the persistent alert checkpoint.
    checkpoint = ScheduledTaskRun.find_or_initialize_by(name: ALERT_CHECKPOINT)
    return if checkpoint.last_attempted_at && checkpoint.last_attempted_at > now - ALERT_COOLDOWN

    text = if newest
      "The newest backup in the checked UTC date folders is from #{newest.utc.iso8601}. Maximum age is #{max_age} hours."
    else
      "No backups were found in today's or yesterday's UTC date folders."
    end
    outcome = OpsAlerts.deliver(subject: "CSG DB backup is stale", text: text)
    checkpoint.update!(last_attempted_at: now, last_result: { delivery: outcome })
    metrics[:sent] += 1 if outcome == :sent
    metrics[:failed] += 1 if outcome == :failed
  end

  private

  def latest_backup(bucket, date)
    prefix = ENV["DB_BACKUP_PREFIX"].presence || DEFAULT_PREFIX
    client = @client || S3Service.s3_client
    [ date, date.prev_day ].filter_map do |day|
      response = client.list_objects_v2(bucket: bucket, prefix: "#{prefix.delete_suffix("/")}/#{day.strftime("%Y/%m/%d")}/")
      response.each_page.filter_map { |page| page.contents.map(&:last_modified).max }.max
    end.max
  end
end
