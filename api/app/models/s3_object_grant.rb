# Durable, school-bound storage grant for S3 uploads.
#
# Issued before signing an upload POST or multipart upload and re-checked on
# part signing, completion, attachment, abort, and orphan cleanup. Ownership
# and target binding are immutable after creation so a grant cannot be moved
# across schools, actors, purposes, or parent records.
class S3ObjectGrant < ApplicationRecord
  PURPOSES = %w[
    cohort_file_upload
    cohort_file_version_upload
    curriculum_file_upload
    curriculum_resource_upload
    recording_upload
    recording_multipart_upload
    content_video_upload
    content_video_multipart_upload
    lesson_video_new
    lesson_video_new_multipart
    message_attachment_upload
  ].freeze

  SINGLE_PART_EDITOR_PURPOSES = %w[content_video_upload lesson_video_new].freeze

  MULTIPART_PURPOSES = %w[
    recording_multipart_upload
    content_video_multipart_upload
    lesson_video_new_multipart
  ].freeze

  VIDEO_UPLOAD_PURPOSES = (%w[recording_upload content_video_upload lesson_video_new] + MULTIPART_PURPOSES).freeze
  COMPLETION_CLAIM_LEASE = 15.minutes

  NEW_LESSON_VIDEO_PURPOSES = %w[
    lesson_video_new
    lesson_video_new_multipart
  ].freeze

  STATES = %w[issued completing uploaded completed cancelled aborted].freeze

  PARENT_TYPES = %w[
    Cohort
    CohortFile
    CohortFileVersion
    Curriculum
    CurriculumFile
    CurriculumResource
    Lesson
    ContentBlock
    Channel
    DirectConversation
  ].freeze

  belongs_to :school
  belongs_to :actor, class_name: "User"

  attr_readonly :school_id, :actor_id, :s3_key, :purpose, :parent_type, :parent_id, :multipart_upload_id, :multipart_nonce

  validates :s3_key, presence: true, length: { maximum: 1024 }, uniqueness: true
  validates :purpose, inclusion: { in: PURPOSES }
  validates :state, inclusion: { in: STATES }
  validates :parent_type, inclusion: { in: PARENT_TYPES }
  validates :parent_id, numericality: { only_integer: true, greater_than: 0 }
  validates :expires_at, presence: true
  validate :multipart_binding_matches_purpose

  # Cancelled and aborted grants are never active, so S3ObjectCleanup treats them
  # as unreferenced and PendingS3Deletion.drain! can delete their objects.
  # A completion claim protects the key while its lease is live.
  scope :active, ->(now = Time.current) {
    where(state: %w[issued uploaded]).where("expires_at > ?", now)
      .or(where(state: "uploaded").where("attach_until > ?", now))
      .or(where(state: "completing").where("completion_claimed_at > ?", now - COMPLETION_CLAIM_LEASE))
  }

  # Cron can run the new code before the web service applies the schema.
  def self.abort_file_uploads!(keys, now: Time.current)
    return if keys.empty? || !table_exists?
    return unless (%w[s3_key state aborted_at updated_at] - column_names).empty?

    where(s3_key: keys, state: %w[issued uploaded cancelled])
      .update_all(state: "aborted", aborted_at: now, updated_at: now)
  end

  def self.sweep_expired_editor_uploads!(now: Time.current, metrics: {})
    return unless SchoolContext.enabled?

    # Leave a grace period for requests that started before the upload policy expired.
    cutoff = now - 1.hour
    expired = where(purpose: SINGLE_PART_EDITOR_PURPOSES + %w[message_attachment_upload], state: %w[issued uploaded cancelled aborted])
      .where(expires_at: ..cutoff).where("attach_until IS NULL OR attach_until <= ?", cutoff)
    metrics[:editor_grants_processed] = metrics[:editor_keys_queued] = 0
    expired.order(:expires_at, :id).limit(100).each do |candidate|
      queued = S3ObjectCleanup.with_key_lock(candidate.s3_key) do
        grant = lock.find_by(id: candidate.id)
        next unless grant && !grant.completed? && grant.attachment_expired?(cutoff)

        result = PendingS3Deletion.enqueue_all!([ grant.s3_key ], reason: "expired_editor_upload", school_id: grant.school_id, now: now)
        grant.destroy!
        result.rows.size
      end
      next unless queued

      metrics[:editor_grants_processed] += 1
      metrics[:editor_keys_queued] += queued
    end
    metrics[:editor_grant_backlog] = expired.count
  end

  def issued? = state == "issued"
  def completing? = state == "completing"
  def uploaded? = state == "uploaded"
  def completed? = state == "completed"
  def cancelled? = state == "cancelled"
  def aborted? = state == "aborted"
  def expired?(now = Time.current) = expires_at <= now

  def completion_claim_active?(now)
    completing? && completion_claimed_at && completion_claimed_at > now - COMPLETION_CLAIM_LEASE
  end

  def attachment_expired?(now)
    expired?(now) && !(uploaded? && attach_until && attach_until > now)
  end

  def matches_parent?(parent)
    return false unless parent&.persisted?

    parent_type == parent.class.name && parent_id == parent.id
  end

  private

  def multipart_binding_matches_purpose
    if MULTIPART_PURPOSES.include?(purpose)
      errors.add(:multipart_upload_id, "must be present for multipart grants") if multipart_upload_id.blank?
    elsif multipart_upload_id.present?
      errors.add(:multipart_upload_id, "must be blank for non-multipart grants")
    end
  end
end
