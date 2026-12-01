require "digest"

# Single entry point for school-scoped S3 storage grants, read/signing checks,
# and deletion routing. Shared by Wave 2 slices 3 (content blocks), 5 (files,
# resources, uploads, recordings), and 6 (message attachments).
#
# When SchoolContext.enabled? is false (flag off in production CSG), methods
# preserve existing CSG behavior without writing grants or changing URL shapes
# or TTLs.
#
# When SchoolContext.enabled? is true:
# - issue! binds (school, actor, s3_key, purpose, parent, expires_at, and
#   multipart_upload_id when applicable) in s3_object_grants.
# - verify!, complete_multipart!, consume!, consume_new_lesson_video!,
#   verify_completed_retry!, cancel!, and abort! re-check the grant, actor,
#   parent ownership, expiration, and multipart ID before storage operations.
# - New lesson videos uploaded before a ContentBlock exists use purpose
#   "lesson_video_new" / "lesson_video_new_multipart" bound to the target
#   Lesson (binds lesson + curriculum + school), and re-bind to the created
#   ContentBlock on consume_new_lesson_video! / consume!.
# - Message attachments bind both destination type ("channel" vs "dm") and ID.
# - authorize_read! and presign_read! verify active school membership, school
#   ownership of the record, and the approved CSG key-to-record mapping before
#   signing or streaming bytes (legacy CSG keys remain in place without moving
#   bytes). IMPORTANT: read callers MUST enforce record-level visibility and
#   viewer permissions (enrollment, pause cutoff, staff/student role, published
#   status, channel/DM membership) BEFORE calling authorize_read! or presign_read!.
# - key_allowed_for_school? and deletion_allowed_for_school? gate cleanup and
#   attachment validation so one school can never read, attach, or delete
#   another school's objects.
class StorageGrant
  RECONCILIATION_WINDOW = 24.hours
  EDITOR_ATTACHMENT_WINDOW = 24.hours
  MULTIPART_ATTACHMENT_WINDOW = 1.hour
  MULTIPART_NONCE_KEY = "upload-nonce"
  MD5_HEX_PATTERN = /\A[0-9a-f]{32}\z/i
  MULTIPART_ETAG_PATTERN = /\A[0-9a-f]{32}-([1-9]\d*)\z/i

  class Denied < StandardError
    attr_reader :code, :status

    def initialize(message = "Storage grant denied", code: "storage_grant_denied", status: :forbidden)
      super(message)
      @code = code
      @status = status
    end
  end

  READ_PURPOSES = %w[
    cohort_file_read
    cohort_file_export
    cohort_file_copy
    cohort_file_import
    curriculum_file_read
    curriculum_resource_read
    recording_stream
    content_video_stream
    message_attachment_read
  ].freeze

  PURPOSE_KEY_PATTERNS = {
    "cohort_file_upload" => %r{\Acohort_file_uploads/cohort_(\d+)/[0-9a-f-]{36}/[^/]+\z},
    "cohort_file_version_upload" => %r{\Acohort_file_uploads/cohort_(\d+)/[0-9a-f-]{36}/[^/]+\z},
    "curriculum_file_upload" => %r{\Acurriculum_file_uploads/curriculum_(\d+)/[0-9a-f-]{36}/[^/]+\z},
    "curriculum_resource_upload" => %r{\Acourse_resource_uploads/curriculum_(\d+)/[0-9a-f-]{36}/[^/]+\z},
    "recording_upload" => %r{\Arecordings/cohort_(\d+)/\d{14}_[0-9a-f]{8}_[^/]+\z},
    "recording_multipart_upload" => %r{\Arecordings/cohort_(\d+)/\d{14}_[0-9a-f]{8}_[^/]+\z},
    "content_video_upload" => %r{\Acontent_videos/(?:block_(\d+)/\d{14}_[^/]+|[0-9a-f-]{36}/[^/]+)\z},
    "content_video_multipart_upload" => %r{\Acontent_videos/(?:block_(\d+)/\d{14}_[^/]+|[0-9a-f-]{36}/[^/]+)\z},
    "lesson_video_new" => %r{\Acontent_videos/[0-9a-f-]{36}/[^/]+\z},
    "lesson_video_new_multipart" => %r{\Acontent_videos/[0-9a-f-]{36}/[^/]+\z},
    "message_attachment_upload" => %r{\Amessage_attachments/(channel|dm)_(\d+)/[0-9a-f-]{36}/[^/]+\z}
  }.freeze

  RECORD_KEY_PATTERNS = {
    "CohortFile" => %r{\Acohort_files/cohort_(\d+)/(?:shared|student_\d+)/[0-9a-f-]{36}/[^/]+\z},
    "CohortFileVersion" => %r{\Acohort_files/cohort_(\d+)/(?:shared|student_\d+)/[0-9a-f-]{36}/[^/]+\z},
    "CurriculumFile" => %r{\Acurriculum_files/curriculum_(\d+)/[0-9a-f-]{36}/[^/]+\z},
    "CurriculumResource" => %r{\Acourse_resources/curriculum_(\d+)/[0-9a-f-]{36}/[^/]+\z},
    "Recording" => %r{\Arecordings/cohort_(\d+)/\d{14}_[0-9a-f]{8}_[^/]+\z},
    "ContentBlock" => %r{\Acontent_videos/(?:block_(\d+)/\d{14}_[^/]+|[0-9a-f-]{36}/[^/]+)\z},
    "MessageAttachment" => %r{\Amessage_attachments/(channel|dm)_(\d+)/[0-9a-f-]{36}/[^/]+\z}
  }.freeze

  class << self
    # Issues a durable upload grant bound to school, actor, object key, exact
    # purpose, parent record, expiration, and optional multipart upload ID.
    def issue!(context:, actor:, s3_key:, purpose:, parent:, expires_at:, content_type: nil, max_size: nil, multipart_upload_id: nil, multipart_nonce: nil)
      return nil unless SchoolContext.enabled?

      purpose = purpose.to_s
      validate_context_and_actor!(context, actor)
      validate_parent_ownership!(context, parent)
      validate_key_for_purpose!(s3_key, purpose, parent)

      S3ObjectGrant.create!(
        school_id: context.school_id,
        actor_id: actor.id,
        s3_key: s3_key.to_s,
        purpose: purpose,
        parent_type: parent.class.name,
        parent_id: parent.id,
        multipart_upload_id: multipart_upload_id.presence,
        multipart_nonce: multipart_nonce,
        content_type: content_type.presence,
        max_size: max_size,
        state: "issued",
        expires_at: expires_at
      )
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => error
      raise Denied.new("Storage grant could not be issued: #{error.message}", code: "storage_grant_invalid")
    end

    # Verifies an existing upload grant without changing its state.
    def verify!(context:, actor:, s3_key:, purposes:, parent: nil, multipart_upload_id: :unspecified, allow_states: %w[issued], require_actor: true, check_expiry: true, allow_missing_parent: false, now: Time.current)
      return nil unless SchoolContext.enabled?

      validate_context_and_actor!(context, actor) if require_actor || actor.present?
      raise Denied.new("School context required", code: "school_access_required") unless context

      grant = S3ObjectGrant.find_by(school_id: context.school_id, s3_key: s3_key.to_s)
      verify_grant_record!(grant, context: context, actor: actor, purposes: purposes, parent: parent,
        multipart_upload_id: multipart_upload_id, allow_states: allow_states, require_actor: require_actor,
        check_expiry: check_expiry, allow_missing_parent: allow_missing_parent, now: now)
      grant
    end

    # Serializes multipart completion via short row-locked state transitions
    # with all S3 calls strictly outside DB locks so completion and cancellation
    # cannot race or deadlock on grant/storage locks.
    #
    # - Each attempt claims completion with its own token. Only the holder can
    #   settle or reset it. Competing requests get a conflict during the lease
    #   and can replace the token once the lease expires.
    # - If a prior attempt completed in S3 but failed to persist state="uploaded",
    #   catches Aws::S3::Errors::NoSuchUpload and reconciles via HEAD.
    # - Expired grants within RECONCILIATION_WINDOW (24h) enter a bounded
    #   reconciliation-only path that performs HEAD only and never calls
    #   CompleteMultipartUpload.
    def complete_multipart!(context:, actor:, s3_key:, multipart_upload_id:, parts: nil, purposes: S3ObjectGrant::MULTIPART_PURPOSES, now: nil)
      unless SchoolContext.enabled?
        yield
        return :completed
      end

      validate_context_and_actor!(context, actor)

      claim = S3ObjectGrant.transaction do
        grant = S3ObjectGrant.lock.find_by(school_id: context.school_id, s3_key: s3_key.to_s)
        claimed_at = now || Time.current
        verify_grant_record!(grant, context: context, actor: actor, purposes: purposes,
          multipart_upload_id: multipart_upload_id,
          allow_states: %w[issued completing uploaded completed cancelled aborted],
          require_actor: true, check_expiry: false, now: claimed_at)

        next if grant.uploaded? || grant.completed?
        if grant.cancelled? || grant.aborted?
          raise Denied.new("Storage grant has been cancelled", code: "storage_grant_cancelled", status: :conflict)
        end
        if grant.completion_claim_active?(claimed_at)
          raise Denied.new("Upload completion is already in progress", code: "storage_grant_in_progress", status: :conflict)
        end
        if claimed_at > grant.expires_at + RECONCILIATION_WINDOW
          raise Denied.new("Storage grant has expired", code: "storage_grant_expired")
        end

        grant.update!(state: "completing", completion_attempt_token: SecureRandom.uuid, completion_claimed_at: claimed_at)
        grant
      end

      return :already_uploaded unless claim

      attempt_token = claim.completion_attempt_token
      begin
        dispatched_at = now || Time.current
        result = if claim.expired?(dispatched_at)
          unless dispatched_at <= claim.expires_at + RECONCILIATION_WINDOW &&
              reconcile_completed_multipart?(claim, S3Service.object_metadata(claim.s3_key), parts: parts)
            raise Denied.new("Storage grant has expired", code: "storage_grant_expired")
          end
          :reconciled
        else
          begin
            yield
            :completed
          rescue Aws::S3::Errors::NoSuchUpload
            raise unless reconcile_completed_multipart?(claim, S3Service.object_metadata(claim.s3_key), parts: parts)

            :reconciled
          end
        end

        claim.with_lock do
          unless owns_completion_claim?(claim, attempt_token)
            raise Denied.new("Upload completion claim was lost", code: "storage_grant_in_progress", status: :conflict)
          end
          claim.update!(state: "uploaded", completion_attempt_token: nil, completion_claimed_at: nil,
            attach_until: (now || Time.current) + MULTIPART_ATTACHMENT_WINDOW)
        end
        result
      rescue StandardError
        release_completion_claim!(claim, attempt_token)
        raise
      end
    end

    def complete_editor_upload!(context:, actor:, s3_key:, parent:)
      validate_context_and_actor!(context, actor)
      S3ObjectCleanup.with_key_lock(s3_key) do
        grant = S3ObjectGrant.lock.find_by(school_id: context.school_id, s3_key: s3_key)
        verify_grant_record!(grant, context: context, actor: actor, purposes: S3ObjectGrant::SINGLE_PART_EDITOR_PURPOSES,
          parent: parent, allow_states: %w[issued uploaded], require_actor: true, check_expiry: true, now: Time.current)
        next if grant.uploaded?

        metadata = S3Service.object_metadata(s3_key)
        unless metadata && metadata[:content_type] == grant.content_type && metadata[:content_length].to_i.between?(1, grant.max_size.to_i)
          raise Denied.new("Uploaded video could not be verified. Upload it again.", code: "storage_grant_incomplete")
        end

        grant.update!(state: "uploaded", attach_until: Time.current + EDITOR_ATTACHMENT_WINDOW)
      end
    end

    # Finalizes an upload grant when its DB record is published/attached.
    # Call inside the saving transaction when locking the target record.
    # Enforces multipart completion state ("uploaded") for all multipart
    # purposes and re-binds new-lesson-video grants (Lesson -> ContentBlock).
    def consume!(context:, actor:, s3_key:, purposes:, parent:, allow_states: %w[issued], allow_completed: false, now: Time.current)
      return nil unless SchoolContext.enabled?

      validate_context_and_actor!(context, actor)
      validate_parent_ownership!(context, parent)

      grant = S3ObjectGrant.lock.find_by(school_id: context.school_id, s3_key: s3_key.to_s)
      purpose_list = Array(purposes).map(&:to_s)
      if grant && S3ObjectGrant::MULTIPART_PURPOSES.include?(grant.purpose) && purpose_list.include?(grant.purpose)
        if grant.issued? || grant.completing?
          raise Denied.new("Multipart upload must be completed before attaching", code: "storage_grant_incomplete")
        end
        effective_allow_states = %w[uploaded]
      else
        effective_allow_states = Array(allow_states)
        effective_allow_states |= %w[uploaded] if grant && S3ObjectGrant::SINGLE_PART_EDITOR_PURPOSES.include?(grant.purpose)
      end

      if grant && parent.is_a?(ContentBlock) && S3ObjectGrant::NEW_LESSON_VIDEO_PURPOSES.include?(grant.purpose) && purpose_list.include?(grant.purpose)
        return finalize_new_lesson_video_grant!(grant, context: context, actor: actor, content_block: parent,
          allow_states: effective_allow_states, allow_completed: allow_completed, now: now)
      end

      states = allow_completed ? (effective_allow_states + [ "completed" ]).uniq : effective_allow_states
      verify_grant_record!(grant, context: context, actor: actor, purposes: purposes, parent: parent,
        allow_states: states, require_actor: true, check_expiry: !grant&.completed?, now: now)

      return grant if grant.completed?

      grant.update!(state: "completed", completed_at: now)
      grant
    end

    # Dedicated entry point for slice 3 when attaching a video uploaded before
    # the ContentBlock existed (purpose "lesson_video_new" or
    # "lesson_video_new_multipart"). Verifies Lesson (lesson + curriculum)
    # binding and re-binds the grant to the created ContentBlock.
    def consume_new_lesson_video!(context:, actor:, s3_key:, content_block:, allow_completed: false, now: Time.current)
      return nil unless SchoolContext.enabled?

      validate_context_and_actor!(context, actor)
      unless content_block.is_a?(ContentBlock) && content_block.persisted?
        raise Denied.new("Target content block must be persisted", code: "storage_parent_invalid")
      end
      validate_parent_ownership!(context, content_block)

      grant = S3ObjectGrant.lock.find_by(school_id: context.school_id, s3_key: s3_key.to_s)
      raise Denied.new("Storage grant not found", code: "storage_grant_not_found") unless grant

      if grant.purpose == "lesson_video_new_multipart" && (grant.issued? || grant.completing?)
        raise Denied.new("Multipart upload must be completed before attaching", code: "storage_grant_incomplete")
      end

      allowed_states = grant.purpose == "lesson_video_new_multipart" ? %w[uploaded] : %w[issued uploaded]
      finalize_new_lesson_video_grant!(grant, context: context, actor: actor, content_block: content_block,
        allow_states: allowed_states, allow_completed: allow_completed, now: now)
    end

    # Verifies an idempotent completion retry using the immutable original
    # grant bound to (school, purpose, parent), even if the record's current
    # upload_key was later replaced by a newer version (e.g. CohortFile v2).
    def verify_completed_retry!(context:, actor:, purpose:, parent:, s3_key: nil, now: Time.current)
      return nil unless SchoolContext.enabled?

      validate_context_and_actor!(context, actor)
      validate_parent_ownership!(context, parent)

      grant = S3ObjectGrant.where(
        school_id: context.school_id,
        purpose: purpose.to_s,
        parent_type: parent.class.name,
        parent_id: parent.id
      ).order(:id).first
      grant ||= S3ObjectGrant.find_by(school_id: context.school_id, s3_key: s3_key.to_s) if s3_key.present?

      verify_grant_record!(grant, context: context, actor: actor, purposes: purpose, parent: parent,
        allow_states: %w[completed], require_actor: true, check_expiry: false, now: now)
      grant
    end

    # Row-locked cancellation decision for upload abandon and multipart abort.
    # Authorizes actor/admin, purpose, multipart ID, live parent, and optional
    # DB-only caller block BEFORE mutating. Returns 409 Conflict if completion
    # is in progress or already published. Persists state="cancelled" (never
    # active/referenced) and optional PendingS3Deletion in the SAME transaction,
    # committing before the caller performs any S3 delete/abort outside the lock.
    def cancel!(context:, actor:, s3_key:, purposes: nil, multipart_upload_id: :unspecified, allow_admin: false, allow_missing_parent: false, enqueue_deletion: false, deletion_reason: "upload_abandon", now: nil)
      return nil unless SchoolContext.enabled?

      validate_context_and_actor!(context, actor)
      S3ObjectGrant.transaction do
        grant = S3ObjectGrant.lock.find_by(school_id: context.school_id, s3_key: s3_key.to_s)
        now ||= Time.current
        raise Denied.new("Storage grant not found", code: "storage_grant_not_found") unless grant

        actor_allowed = grant.actor_id == actor.id || (allow_admin && context.admin?)
        raise Denied.new("Storage grant belongs to another user", code: "storage_grant_wrong_actor") unless actor_allowed
        if purposes.present? && !Array(purposes).map(&:to_s).include?(grant.purpose)
          raise Denied.new("Storage grant purpose mismatch", code: "storage_grant_purpose_mismatch")
        end
        if multipart_upload_id != :unspecified && grant.multipart_upload_id != multipart_upload_id.to_s
          raise Denied.new("Multipart upload ID mismatch", code: "storage_grant_multipart_mismatch")
        end
        if !allow_missing_parent && live_parent(grant).nil?
          raise Denied.new("Storage grant target is no longer available", code: "storage_grant_parent_missing")
        end

        if block_given? && !yield(grant)
          raise ActiveRecord::Rollback
        end

        if grant.completed?
          raise Denied.new("Completed storage grant cannot be cancelled", code: "storage_grant_completed", status: :conflict)
        end
        if grant.completion_claim_active?(now)
          raise Denied.new("Upload completion is already in progress", code: "storage_grant_in_progress", status: :conflict)
        end
        if enqueue_deletion && (Recording.exists?(s3_key: grant.s3_key) || ContentBlock.exists?(s3_video_key: grant.s3_key))
          raise Denied.new("S3 key is still referenced by a row", code: "storage_grant_completed", status: :conflict)
        end

        unless grant.cancelled? || grant.aborted?
          grant.update!(state: "cancelled", aborted_at: now, completion_attempt_token: nil, completion_claimed_at: nil)
        end

        if enqueue_deletion
          PendingS3Deletion.enqueue_all!([ grant.s3_key ], reason: deletion_reason, school_id: context.school_id, now: now)
        end

        grant
      end
    end

    # Records successful multipart abort. Object deletion is tracked separately.
    def mark_aborted!(context:, s3_key:, now: Time.current)
      return nil unless SchoolContext.enabled? && context

      S3ObjectGrant.transaction do
        grant = S3ObjectGrant.lock.find_by(school_id: context.school_id, s3_key: s3_key.to_s)
        grant.update!(state: "aborted", aborted_at: grant.aborted_at || now) if grant&.cancelled?
        grant
      end
    end

    # Aborts an uncompleted grant. When allow_admin is true, a school admin may
    # abort/clean up a grant even after the original uploader or parent was removed.
    def abort!(context:, actor:, s3_key:, purposes: nil, multipart_upload_id: :unspecified, allow_admin: false, now: Time.current)
      return nil unless SchoolContext.enabled?

      validate_context_and_actor!(context, actor)
      grant = S3ObjectGrant.lock.find_by(school_id: context.school_id, s3_key: s3_key.to_s)
      raise Denied.new("Storage grant not found", code: "storage_grant_not_found") unless grant

      actor_allowed = grant.actor_id == actor.id || (allow_admin && context.admin?)
      raise Denied.new("Storage grant belongs to another user", code: "storage_grant_wrong_actor") unless actor_allowed
      if purposes.present? && !Array(purposes).map(&:to_s).include?(grant.purpose)
        raise Denied.new("Storage grant purpose mismatch", code: "storage_grant_purpose_mismatch")
      end
      if multipart_upload_id != :unspecified && grant.multipart_upload_id != multipart_upload_id.to_s
        raise Denied.new("Multipart upload ID mismatch", code: "storage_grant_multipart_mismatch")
      end
      if grant.completed? || grant.completing?
        raise Denied.new("Completed or in-progress storage grant cannot be aborted", code: "storage_grant_completed", status: :conflict)
      end

      grant.update!(state: "aborted", aborted_at: grant.aborted_at || now) unless grant.aborted?
      grant
    end

    # Authorizes reading, streaming, copying, or exporting an already-stored object.
    # Validates school ownership, active membership (when actor is present),
    # record-to-key mapping (preserving legacy CSG keys), and zero cross-school sharing.
    #
    # Callers MUST enforce record-level visibility (enrollment, pause cutoff,
    # staff/student permissions, published status, channel/DM membership) BEFORE
    # calling authorize_read! or presign_read!.
    def authorize_read!(context:, record:, s3_key:, purpose:, actor: nil, require_actor: true)
      return true unless SchoolContext.enabled?

      raise Denied.new("Invalid read purpose", code: "storage_grant_purpose_mismatch") unless READ_PURPOSES.include?(purpose.to_s)
      validate_context_and_actor!(context, actor) if require_actor
      raise Denied.new("School context required", code: "school_access_required") unless context
      raise Denied.new("Record is not owned by this school", code: "storage_record_unowned") unless record && context.owns?(record)
      raise Denied.new("Object key does not match record", code: "storage_key_mismatch") unless record_owns_key?(record, s3_key)
      raise Denied.new("Object key is not authorized for this school", code: "storage_key_foreign") unless key_allowed_for_school?(s3_key, school_id: context.school_id, record: record)

      true
    end

    # Authorizes and signs a read/download/stream URL with unchanged URL shape and TTL.
    # Callers MUST enforce record-level visibility before requesting a signature.
    def presign_read!(context:, record:, s3_key:, purpose:, expires_in:, actor: nil, require_actor: true, response_content_disposition: nil, response_content_type: nil)
      authorize_read!(context: context, actor: actor, record: record, s3_key: s3_key, purpose: purpose, require_actor: require_actor)
      options = { expires_in: expires_in }
      options[:response_content_disposition] = response_content_disposition if response_content_disposition
      options[:response_content_type] = response_content_type if response_content_type
      S3Service.generate_presigned_url(s3_key, **options)
    end

    # Authorizes deleting a record's keys inside a school-scoped controller action
    # (e.g. abandoning a pending CurriculumResource before destroying its row).
    def authorize_cleanup!(context:, actor:, s3_key:, record: nil, allow_admin: true)
      return true unless SchoolContext.enabled?

      validate_context_and_actor!(context, actor)
      if record && !context.owns?(record)
        raise Denied.new("Record is not owned by this school", code: "storage_record_unowned")
      end
      unless deletion_allowed_for_school?(s3_key, school_id: context.school_id)
        raise Denied.new("Object cleanup is not allowed for this school", code: "storage_cleanup_denied")
      end
      grant = S3ObjectGrant.find_by(s3_key: s3_key.to_s)
      if grant
        raise Denied.new("Storage grant belongs to another school", code: "storage_grant_foreign") unless grant.school_id == context.school_id
        unless grant.actor_id == actor.id || (allow_admin && context.admin?)
          raise Denied.new("Storage grant belongs to another user", code: "storage_grant_wrong_actor")
        end
      end

      true
    end

    # Resolves the live parent record of a grant and verifies it is still owned
    # by the grant's school. Returns nil if the parent was deleted.
    def live_parent(grant)
      return nil unless grant

      case grant.parent_type
      when *S3ObjectGrant::PARENT_TYPES
        klass = grant.parent_type.constantize
        if klass.column_names.include?("school_id")
          klass.find_by(id: grant.parent_id, school_id: grant.school_id)
        else
          klass.find_by(id: grant.parent_id)
        end
      end
    end

    # Approved key-to-record ownership mapping. Existing CSG keys stay in place
    # without moving bytes; every key is verified against its record, lineage,
    # grant table, and cross-school isolation.
    def key_allowed_for_school?(key, school_id:, record: nil)
      key = key.to_s
      return false if key.blank? || school_id.blank?

      grant = S3ObjectGrant.find_by(s3_key: key)
      return false if grant && grant.school_id != school_id
      return false if foreign_school_reference?(key, school_id)

      if record
        pattern = RECORD_KEY_PATTERNS[record.class.name]
        return false unless pattern
        match = pattern.match(key)
        return false unless match
        return false unless key_matches_record_lineage?(record, match, school_id: school_id, grant: grant)
      else
        return false unless key_parent_matches_school?(key, school_id: school_id, grant: grant)
      end

      true
    end

    # Deletion routing gate used by S3ObjectCleanup and PendingS3Deletion.
    # Prevents a school's cleanup from deleting another school's key, while still
    # allowing cleanup after the owning record or user has been deleted.
    def deletion_allowed_for_school?(key, school_id:)
      key = key.to_s
      return false if key.blank?
      return true if school_id.blank?

      grant = S3ObjectGrant.find_by(s3_key: key)
      return false if grant && grant.school_id != school_id
      return false if foreign_school_reference?(key, school_id)

      encoded_owner_school = encoded_parent_school_id(key)
      return false if encoded_owner_school && encoded_owner_school != school_id

      true
    end

    private

    def owns_completion_claim?(grant, attempt_token)
      grant.completing? && grant.completion_attempt_token == attempt_token
    end

    def release_completion_claim!(claim, attempt_token)
      S3ObjectGrant.transaction do
        grant = S3ObjectGrant.lock.find_by(id: claim.id)
        if grant && owns_completion_claim?(grant, attempt_token)
          grant.update!(state: "issued", completion_attempt_token: nil, completion_claimed_at: nil)
        end
      end
    end

    # Match server-written multipart metadata as well as the declared size,
    # MIME type and multipart ETag. ETag and size alone do not identify an upload.
    def reconcile_completed_multipart?(grant, metadata, parts: nil)
      return false unless grant.multipart_nonce.present? &&
        metadata&.dig(:metadata, MULTIPART_NONCE_KEY) == grant.multipart_nonce
      return false unless grant.max_size.present? && grant.max_size.to_i.positive?
      return false unless metadata[:content_length].to_i == grant.max_size.to_i

      return false unless grant.content_type.present? && metadata[:content_type].present?
      actual_mime = metadata[:content_type].to_s.split(";").first.to_s.strip.downcase
      expected_mime = grant.content_type.to_s.split(";").first.to_s.strip.downcase
      return false unless actual_mime.present? && actual_mime == expected_mime

      actual_etag = metadata[:etag].to_s.delete('"').strip
      return false if actual_etag.blank?

      sorted_parts = Array(parts).sort_by { |part| (part[:part_number] || part["part_number"]).to_i }
      if sorted_parts.any?
        part_etags = sorted_parts.map { |part| (part[:etag] || part["etag"]).to_s.delete('"').strip }
        if part_etags.all? { |etag| etag.match?(MD5_HEX_PATTERN) }
          expected_etag = "#{Digest::MD5.hexdigest(part_etags.map { |etag| [ etag ].pack('H*') }.join)}-#{part_etags.size}"
          return actual_etag.casecmp?(expected_etag)
        end

        return actual_etag.match?(/\A[0-9a-f]{32}-#{sorted_parts.size}\z/i)
      end

      actual_etag.match?(MULTIPART_ETAG_PATTERN)
    end

    def finalize_new_lesson_video_grant!(grant, context:, actor:, content_block:, allow_states:, allow_completed:, now:)
      raise Denied.new("Storage grant not found", code: "storage_grant_not_found") unless grant
      raise Denied.new("Storage grant belongs to another school", code: "storage_grant_foreign") unless grant.school_id == context.school_id
      raise Denied.new("Storage grant belongs to another user", code: "storage_grant_wrong_actor") unless grant.actor_id == actor.id
      unless S3ObjectGrant::NEW_LESSON_VIDEO_PURPOSES.include?(grant.purpose)
        raise Denied.new("Storage grant purpose mismatch", code: "storage_grant_purpose_mismatch")
      end

      states = allow_completed ? (Array(allow_states) + [ "completed" ]).uniq : Array(allow_states)
      unless states.include?(grant.state)
        raise Denied.new("Storage grant is no longer usable", code: "storage_grant_stale")
      end
      if !grant.completed? && grant.attachment_expired?(now)
        raise Denied.new("Storage grant has expired", code: "storage_grant_expired")
      end

      lesson = content_block.lesson
      unless lesson && context.owns?(lesson) && lesson.curriculum_id == content_block.curriculum_id
        raise Denied.new("Target content block lesson does not belong to this school", code: "storage_parent_foreign")
      end

      case grant.parent_type
      when "Lesson"
        live_lesson = Lesson.find_by(id: grant.parent_id, school_id: context.school_id)
        raise Denied.new("Storage grant target is no longer available", code: "storage_grant_parent_missing") unless live_lesson
        unless live_lesson.id == content_block.lesson_id && live_lesson.curriculum_id == content_block.curriculum_id
          raise Denied.new("Storage grant target mismatch", code: "storage_grant_parent_mismatch")
        end
      when "ContentBlock"
        unless grant.parent_id == content_block.id
          raise Denied.new("Storage grant target mismatch", code: "storage_grant_parent_mismatch")
        end
      else
        raise Denied.new("Storage grant target mismatch", code: "storage_grant_parent_mismatch")
      end

      return grant if grant.completed?

      S3ObjectGrant.where(id: grant.id).update_all(
        parent_type: "ContentBlock",
        parent_id: content_block.id,
        state: "completed",
        completed_at: now,
        updated_at: now
      )
      grant.reload
    end

    def validate_context_and_actor!(context, actor)
      raise Denied.new("School context required", code: "school_access_required") unless context
      raise Denied.new("Actor does not match school context", code: "storage_grant_wrong_actor") unless context.for_user?(actor)

      active = context.memberships.active.joins(:user).merge(User.not_archived)
        .exists?(id: context.membership_id, user_id: actor.id)
      raise Denied.new("School membership is no longer active", code: "school_access_required") unless active
    end

    def validate_parent_ownership!(context, parent)
      raise Denied.new("Target does not belong to this school", code: "storage_parent_foreign") unless context.owns?(parent)
    end

    def validate_key_for_purpose!(s3_key, purpose, parent)
      pattern = PURPOSE_KEY_PATTERNS[purpose]
      raise Denied.new("Unsupported storage grant purpose", code: "storage_grant_purpose_mismatch") unless pattern

      match = pattern.match(s3_key.to_s)
      raise Denied.new("Object key does not match purpose", code: "storage_key_invalid") unless match

      case purpose
      when "message_attachment_upload"
        dest_kind = match[1]
        dest_id = match[2].to_i
        valid = (dest_kind == "channel" && parent.is_a?(Channel) && dest_id == parent.id) ||
                (dest_kind == "dm" && parent.is_a?(DirectConversation) && dest_id == parent.id)
        raise Denied.new("Object key does not match target parent", code: "storage_key_parent_mismatch") unless valid
        return
      when "lesson_video_new", "lesson_video_new_multipart"
        unless parent.is_a?(Lesson)
          raise Denied.new("New lesson video grant must bind a Lesson", code: "storage_key_parent_mismatch")
        end
        return
      when "content_video_upload", "content_video_multipart_upload"
        unless parent.is_a?(ContentBlock)
          raise Denied.new("Content video grant must bind a ContentBlock", code: "storage_key_parent_mismatch")
        end
      end

      encoded_id = match[1]&.to_i
      expected_id = case purpose
      when "cohort_file_upload"
        parent.is_a?(CohortFile) ? parent.cohort_id : parent.id
      when "cohort_file_version_upload"
        parent.is_a?(CohortFileVersion) ? parent.cohort_file.cohort_id : parent.cohort_id
      when "curriculum_file_upload"
        parent.is_a?(CurriculumFile) ? parent.curriculum_id : parent.id
      when "curriculum_resource_upload"
        parent.is_a?(CurriculumResource) ? parent.curriculum_id : parent.id
      when "recording_upload", "recording_multipart_upload"
        parent.id
      when "content_video_upload", "content_video_multipart_upload"
        parent.id
      end

      return if encoded_id.nil? || expected_id.nil? || encoded_id == expected_id

      raise Denied.new("Object key does not match target parent", code: "storage_key_parent_mismatch")
    end

    def verify_grant_record!(grant, context:, actor:, purposes:, parent: nil, multipart_upload_id: :unspecified, allow_states:, require_actor:, check_expiry:, allow_missing_parent: false, now:)
      raise Denied.new("Storage grant not found", code: "storage_grant_not_found") unless grant
      raise Denied.new("Storage grant belongs to another school", code: "storage_grant_foreign") unless grant.school_id == context.school_id
      if require_actor && grant.actor_id != actor&.id
        raise Denied.new("Storage grant belongs to another user", code: "storage_grant_wrong_actor")
      end
      unless Array(purposes).map(&:to_s).include?(grant.purpose)
        raise Denied.new("Storage grant purpose mismatch", code: "storage_grant_purpose_mismatch")
      end
      if parent && !grant.matches_parent?(parent)
        raise Denied.new("Storage grant target mismatch", code: "storage_grant_parent_mismatch")
      end
      if multipart_upload_id != :unspecified && grant.multipart_upload_id != multipart_upload_id.to_s
        raise Denied.new("Multipart upload ID mismatch", code: "storage_grant_multipart_mismatch")
      end
      unless Array(allow_states).include?(grant.state)
        raise Denied.new("Storage grant is no longer usable", code: "storage_grant_stale")
      end
      if check_expiry && grant.attachment_expired?(now)
        raise Denied.new("Storage grant has expired", code: "storage_grant_expired")
      end
      if !allow_missing_parent && live_parent(grant).nil?
        raise Denied.new("Storage grant target is no longer available", code: "storage_grant_parent_missing")
      end
    end

    def record_owns_key?(record, s3_key)
      key = s3_key.to_s
      return false if key.blank?

      case record
      when ContentBlock
        record.s3_video_key == key || record.video_versions.any? { |item| item["s3_video_key"] == key }
      else
        record.respond_to?(:s3_key) && record.s3_key == key
      end
    end

    def key_matches_record_lineage?(record, match, school_id:, grant:)
      encoded_id = match[1]&.to_i
      case record
      when CohortFile
        encoded_id == record.cohort_id && record.cohort&.school_id == school_id
      when CohortFileVersion
        encoded_id == record.cohort_file&.cohort_id && record.cohort_file&.school_id == school_id
      when Recording
        encoded_id == record.cohort_id && record.cohort&.school_id == school_id
      when CurriculumFile, CurriculumResource
        return false unless record.curriculum&.school_id == school_id
        return true if encoded_id == record.curriculum_id

        # CurriculumCopyForCohort shares the object key with the copied source curriculum in the same school.
        source_curriculum = Curriculum.find_by(id: encoded_id)
        return source_curriculum.school_id == school_id if source_curriculum

        # If the source curriculum was later deleted, allow only when the grant belongs to this school or legacy CSG.
        grant ? grant.school_id == school_id : school_id == School::CSG_ID
      when ContentBlock
        if match[1].nil?
          return false unless grant ? grant.school_id == school_id : school_id == School::CSG_ID
          return true unless grant && grant.parent_type == "ContentBlock"
          return true if grant.parent_id == record.id

          source_block = ContentBlock.find_by(id: grant.parent_id)
          return source_block ? source_block.school_id == school_id : grant.school_id == school_id
        end
        return true if encoded_id == record.id

        source_block = ContentBlock.find_by(id: encoded_id)
        return source_block.school_id == school_id if source_block

        grant ? grant.school_id == school_id : school_id == School::CSG_ID
      when MessageAttachment
        dest_kind = match[1]
        dest_id = match[2].to_i
        message = record.message
        return false unless message

        dest_matches = (dest_kind == "channel" && message.channel_id == dest_id) ||
                       (dest_kind == "dm" && message.direct_conversation_id == dest_id)
        return false unless dest_matches

        if grant
          expected_parent_type = dest_kind == "channel" ? "Channel" : "DirectConversation"
          return grant.school_id == school_id && grant.parent_type == expected_parent_type && grant.parent_id == dest_id
        end

        true
      else
        false
      end
    end

    def key_parent_matches_school?(key, school_id:, grant:)
      return grant.school_id == school_id if grant

      encoded_school = encoded_parent_school_id(key)
      return encoded_school == school_id if encoded_school

      # Generic UUID content_videos keys with no grant row belong only to legacy CSG.
      school_id == School::CSG_ID
    end

    def encoded_parent_school_id(key)
      if (m = %r{\A(?:recordings|cohort_files|cohort_file_uploads)/cohort_(\d+)/}.match(key))
        Cohort.where(id: m[1].to_i).pick(:school_id)
      elsif (m = %r{\A(?:curriculum_files|curriculum_file_uploads|course_resources|course_resource_uploads)/curriculum_(\d+)/}.match(key))
        Curriculum.where(id: m[1].to_i).pick(:school_id)
      elsif (m = %r{\Amessage_attachments/(channel|dm)_(\d+)/}.match(key))
        destination = m[1] == "channel" ? Channel : DirectConversation
        destination.where(id: m[2].to_i).pick(:school_id)
      elsif (m = %r{\Acontent_videos/block_(\d+)/}.match(key))
        ContentBlock.where(id: m[1].to_i).pick(:school_id)
      end
    end

    # Verifies no record belonging to a DIFFERENT school references this key.
    def foreign_school_reference?(key, school_id)
      Recording.where(s3_key: key).where.not(school_id: [ nil, school_id ]).exists? ||
        CohortFile.where(s3_key: key).or(CohortFile.where(upload_key: key)).where.not(school_id: [ nil, school_id ]).exists? ||
        CohortFileVersion.where(s3_key: key).or(CohortFileVersion.where(upload_key: key)).where.not(school_id: [ nil, school_id ]).exists? ||
        CurriculumFile.where(s3_key: key).or(CurriculumFile.where(upload_key: key)).where.not(school_id: [ nil, school_id ]).exists? ||
        CurriculumResource.where(s3_key: key).or(CurriculumResource.where(upload_key: key)).where.not(school_id: [ nil, school_id ]).exists? ||
        ContentBlock.where(s3_video_key: key).where.not(school_id: [ nil, school_id ]).exists? ||
        ContentBlock.where("metadata @> ?::jsonb", { video_versions: [ { s3_video_key: key } ] }.to_json)
          .where.not(school_id: [ nil, school_id ]).exists?
    end
  end
end
