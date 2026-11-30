# A stored object whose deletion failed. ScheduledTick retries it with
# backoff; a key that is in use again, or already gone, is dropped.
class PendingS3Deletion < ApplicationRecord
  MAX_ATTEMPTS = 12
  FIRST_RETRY = 5.minutes
  DRAIN_LIMIT = 100

  attr_readonly :school_id
  belongs_to :school, optional: true

  validates :key, presence: true, length: { maximum: 1024 }
  validates :reason, presence: true, length: { maximum: 80 }

  scope :due, ->(now = Time.current) { where(next_attempt_at: ..now).where(attempts: ...MAX_ATTEMPTS) }

  # Never raises: callers are already handling a failed cleanup.
  def self.enqueue!(key, reason:, school_id: nil)
    insert({ key: key, reason: reason, school_id: school_id, next_attempt_at: Time.current + FIRST_RETRY }.compact, unique_by: :key)
    Rails.logger.warn("[PendingS3Deletion] enqueued reason=#{reason}")
    true
  rescue StandardError => error
    Rails.logger.error("[PendingS3Deletion] enqueue_failed reason=#{reason} #{error.class}")
    false
  end

  # Queues keys inside the caller's transaction, so they commit with the
  # rows that referenced them. Raises, rolling the caller back, on failure.
  # A key another deletion already queued is kept as it is.
  def self.enqueue_all!(keys, reason:, school_id: nil, now: Time.current)
    rows = keys.compact_blank.uniq.map { |key| { key: key, reason: reason, school_id: school_id, next_attempt_at: now + FIRST_RETRY }.compact }
    insert_all(rows, unique_by: :key) if rows.any?
  end

  # Tries queued keys right away (after their deleting transaction commits)
  # and clears only the ones storage actually deleted. Anything else (storage
  # not configured yet, a failure, a key in use again) stays queued for
  # drain!, which decides once storage is available.
  def self.attempt_now!(keys, school_id: nil)
    keys.compact_blank.uniq.each do |key|
      if S3ObjectCleanup.delete_unreferenced(key, school_id: school_id) == :deleted
        scope = where(key: key)
        scope = scope.where(school_id: school_id) if school_id.present?
        scope.delete_all
      end
    end
  end

  def self.drain!(now: Time.current, metrics: {}, limit: DRAIN_LIMIT, school_id: nil)
    metrics[:deleted] = metrics[:retrying] = 0
    return 0 unless S3Service.configured?

    scope = due(now)
    scope = scope.where(school_id: school_id) if school_id.present?
    scope.order(:next_attempt_at, :id).limit(limit).each do |row|
      owner_school_id = row[:school_id]
      status = S3ObjectCleanup.delete_unreferenced(row.key, school_id: owner_school_id)
      next if status == :skipped
      if status == :failed
        attempts = row.attempts + 1
        row.update!(attempts: attempts, next_attempt_at: now + backoff(attempts), last_error: "delete failed (attempt #{attempts})")
        Rails.logger.error("[PendingS3Deletion] gave_up id=#{row.id} reason=#{row.reason}") if attempts >= MAX_ATTEMPTS
        metrics[:retrying] += 1
      elsif owner_school_id.present? && (status == :rejected ||
          (status == :referenced && (SchoolContext.enabled? || row.reason == "upload_abandon")))
        attempts = row.attempts + 1
        row.update!(attempts: attempts, next_attempt_at: now + backoff(attempts), last_error: status.to_s)
        Rails.logger.error("[PendingS3Deletion] scoped_cleanup_#{status} id=#{row.id} school_id=#{owner_school_id}")
        metrics[:retrying] += 1
      else
        row.destroy!
        metrics[:deleted] += 1
      end
    end
    metrics[:deleted]
  end

  # 10 minutes, 20, 40 … capped at a day.
  def self.backoff(attempts)
    [ FIRST_RETRY * (2**attempts), 1.day ].min
  end
end
