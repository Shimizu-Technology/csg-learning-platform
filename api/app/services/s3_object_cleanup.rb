class S3ObjectCleanup
  MANAGED_KEY_PATTERNS = [
    %r{\Arecordings/cohort_\d+/\d{14}_[0-9a-f]{8}_[^/]+\z},
    %r{\Acontent_videos/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[^/]+\z},
    %r{\Acontent_videos/block_\d+/\d{14}_[^/]+\z},
    %r{\Acohort_files/cohort_\d+/(?:shared|student_\d+)/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[^/]+\z},
    %r{\Acohort_file_uploads/cohort_\d+/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[^/]+\z},
    %r{\Acurriculum_files/curriculum_\d+/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[^/]+\z},
    %r{\Acurriculum_file_uploads/curriculum_\d+/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[^/]+\z}
  ].freeze

  class << self
    def delete_if_unreferenced(key, school_id: nil, ignore_grant_id: nil)
      delete_unreferenced(key, school_id: school_id, ignore_grant_id: ignore_grant_id).in?(%i[deleted skipped])
    end

    # :deleted, :skipped (blank key or no storage configured), :referenced
    # (still in use), :rejected (not a managed key or school mismatch) or :failed.
    def delete_unreferenced(key, school_id: nil, ignore_grant_id: nil)
      return :skipped if key.blank?
      unless managed_key?(key) || school_message_attachment_key?(key, school_id)
        Rails.logger.warn("[S3ObjectCleanup] Rejected unmanaged object key: #{key}")
        return :rejected
      end
      if SchoolContext.enabled? && key.start_with?("recordings/") && school_id.blank?
        Rails.logger.warn("[S3ObjectCleanup] Rejected recording deletion without a school")
        return :rejected
      end
      return :skipped unless S3Service.configured?

      with_key_lock(key) do
        if school_id.present? && !StorageGrant.deletion_allowed_for_school?(key, school_id: school_id)
          Rails.logger.warn("[S3ObjectCleanup] Rejected cross-school delete for school_id=#{school_id}")
          next :rejected
        end
        next :referenced if referenced?(key, ignore_grant_id: ignore_grant_id)

        S3Service.delete_object(key) ? :deleted : :failed
      end
    rescue StandardError => error
      Rails.logger.error("[S3ObjectCleanup] Failed to delete #{key}: #{error.class}: #{error.message}")
      :failed
    end

    # Deletes an unreferenced object now, or queues a durable retry when
    # storage fails or is not configured yet. Returns the delete_unreferenced status.
    def delete_or_enqueue(key, reason:, school_id: nil)
      status = delete_unreferenced(key, school_id: school_id)
      PendingS3Deletion.enqueue!(key, reason: reason, school_id: school_id) if status == :failed || (status == :skipped && key.present?)
      status
    end

    # Checks a new attachment key in storage before the caller takes any row
    # locks, inside the transaction that will save the reference. The key's
    # advisory lock is held from here until that transaction commits, so a
    # concurrent delete_if_unreferenced either finished before this check or
    # waits and then sees the new reference. Returns nil when the key can be
    # attached, or the problem ("was not found in storage").
    def verify_attachment(key, context: nil, record: nil)
      key = key.to_s
      return nil if key.blank?
      return "is not a managed video object" unless managed_key?(key)
      school_id = context&.school_id || record&.try(:school_id)
      if SchoolContext.enabled? && school_id.present? && !StorageGrant.key_allowed_for_school?(key, school_id: school_id, record: record)
        return "does not belong to this school"
      end
      return nil unless S3Service.configured?
      raise ArgumentError, "verify_attachment must run inside the saving transaction" unless ApplicationRecord.connection.transaction_open?

      with_key_lock(key) do
        S3Service.object_exists?(key) ? nil : "was not found in storage"
      end
    rescue ArgumentError
      raise
    rescue StandardError => error
      Rails.logger.error("[S3ObjectCleanup] Failed to verify #{key}: #{error.class}: #{error.message}")
      "could not be verified in storage"
    end

    # verified_key: the same key already passed verify_attachment earlier in
    # this transaction, so storage isn't asked again (cheap re-check only).
    def validate_attachment(record, attribute, verified_key: nil, context: nil)
      key = record.public_send(attribute).to_s
      return if key.blank?

      unless managed_key?(key)
        record.errors.add(attribute, "is not a managed video object")
        return
      end
      school_id = context&.school_id || record.try(:school_id)
      if SchoolContext.enabled? && school_id.present? && !StorageGrant.key_allowed_for_school?(key, school_id: school_id, record: record)
        record.errors.add(attribute, "does not belong to this school")
        return
      end
      return unless S3Service.configured?
      return if verified_key.present? && verified_key.to_s == key && ApplicationRecord.connection.transaction_open?

      with_key_lock(key) do
        record.errors.add(attribute, "was not found in storage") unless S3Service.object_exists?(key)
      end
    rescue StandardError => error
      Rails.logger.error("[S3ObjectCleanup] Failed to validate #{key}: #{error.class}: #{error.message}")
      record.errors.add(attribute, "could not be verified in storage")
    end

    def managed_key?(key)
      MANAGED_KEY_PATTERNS.any? { |pattern| pattern.match?(key.to_s) }
    end

    # Only server-loaded, locked source references can be shared. The callers
    # enforce curriculum visibility and destination write access before copying.
    def authorize_video_copy!(blocks, context:, verified_keys: nil)
      blocks.each do |block|
        video_keys(block).each do |key|
          unless (!verified_keys || verified_keys.include?(key)) && managed_key?(key) && context.owns?(block) &&
              StorageGrant.key_allowed_for_school?(key, school_id: context.school_id, record: block)
            raise StorageGrant::Denied.new("A hosted video is unavailable to copy in this school. Replace the video and try again.",
              code: "video_copy_unavailable")
          end
        end
      end
    end

    def video_keys(block)
      ([ block.s3_video_key ] + block.video_version_keys).compact_blank
    end

    def with_key_lock(key)
      ApplicationRecord.transaction do
        connection = ApplicationRecord.connection
        quoted_key = connection.quote(key.to_s)
        # Attachment validation and deletion share this transaction-scoped
        # lock. Whichever arrives second must re-check storage/references after
        # the first transaction commits, so a new row cannot race an S3 delete.
        connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{quoted_key}, 0))")
        yield
      end
    end

    private

    def school_message_attachment_key?(key, school_id)
      school_id.present? && StorageGrant::RECORD_KEY_PATTERNS.fetch("MessageAttachment").match?(key)
    end

    def referenced?(key, ignore_grant_id: nil)
      active_grant_referenced = if SchoolContext.enabled?
        active_grants = S3ObjectGrant.active.where(s3_key: key)
        active_grants = active_grants.where.not(id: ignore_grant_id) if ignore_grant_id
        active_grants.exists?
      else
        false
      end

      Recording.exists?(s3_key: key) || ContentBlock.exists?(s3_video_key: key) ||
        CohortFile.exists?(s3_key: key) || CohortFile.exists?(upload_key: key) ||
        CohortFileVersion.exists?(s3_key: key) || CohortFileVersion.exists?(upload_key: key) ||
        CurriculumFile.exists?(s3_key: key) || CurriculumFile.exists?(upload_key: key) ||
        CurriculumResource.exists?(s3_key: key) || CurriculumResource.exists?(upload_key: key) ||
        MessageAttachment.exists?(s3_key: key) ||
        active_grant_referenced ||
        ContentBlock.where("metadata @> ?::jsonb", { video_versions: [ { s3_video_key: key } ] }.to_json).exists?
    end
  end
end
