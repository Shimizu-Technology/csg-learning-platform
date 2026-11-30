# Brings class items into a cohort: the ready template files of its
# curriculum (on cohort creation and "Import from curriculum"), or the ready
# class items of another cohort ("Copy from another cohort"). Private student
# folders are never copied.
#
# Each item is imported at most once per cohort, enforced by the partial
# unique indexes on source_curriculum_file_id and source_cohort_file_id, so
# a retry, a double click or two staff at once only add what is missing. A
# copy of another cohort's item that came from one of this cohort's own
# templates keeps that template too, so it is never imported twice.
#
# A file's bytes are copied in storage to a fresh key first, outside any
# transaction or row lock. The row is then inserted in a short transaction
# that holds the cohort row FOR SHARE before the insert (Cohort#destroy
# takes it FOR NO KEY UPDATE first, which conflicts with FOR SHARE, so a
# deletion either waits for the import or the import sees the cohort gone;
# see Cohort) and rechecks that the item is still missing. When the insert
# skips or rolls back, the copied object is deleted or queued for retry.
#
# New items marked auto_copy_to_students then go to every active learner
# (CohortFileCopy), once the imports have committed. `skipped` counts items
# the cohort already has; `failed` counts uploads storage couldn't copy (or
# no storage), which a later import retries.
class CohortFileImport
  Result = Struct.new(:files, :skipped, :failed, :auto_copied, keyword_init: true)
  # An upload can't be copied without storage.
  class StorageUnavailable < StandardError; end

  class << self
    def from_curriculum(cohort, actor:, context: nil)
      if context && !(context.owns?(cohort) && context.owns?(cohort.curriculum))
        raise StorageGrant::Denied.new("Cohort or curriculum does not belong to this school", code: "storage_record_unowned")
      end

      files = if cohort.curriculum
        scope = cohort.curriculum.curriculum_files.ready
        scope = context.scope(scope) if context
        scope.order(:folder, :title, :id).to_a
      else
        []
      end
      run(cohort, files, :source_curriculum_file_id, actor: actor, context: context)
    end

    def from_cohort(cohort, source_cohort, actor:, context: nil)
      if context && !(context.owns?(cohort) && context.owns?(source_cohort))
        raise StorageGrant::Denied.new("Source cohort does not belong to this school", code: "storage_record_unowned")
      end
      if SchoolContext.enabled? && cohort.school_id && source_cohort.school_id != cohort.school_id
        raise StorageGrant::Denied.new("Cannot copy files across schools", code: "storage_record_unowned")
      end

      scope = source_cohort.cohort_files.class_files.ready
      scope = context.scope(scope) if context
      sources = scope.order(:folder, :title, :id).to_a
      run(cohort, sources, :source_cohort_file_id, actor: actor, context: context)
    end

    # A new cohort's starting files. Never raises: a cohort is never left
    # uncreated because storage is missing or failing; anything skipped can
    # be brought in later with "Import from curriculum".
    def seed_new_cohort(cohort, actor:, context: nil)
      from_curriculum(cohort, actor: actor, context: context)
    rescue StandardError => error
      Rails.logger.error("[CohortFileImport] seed_failed cohort_id=#{cohort.id} #{error.class}")
      nil
    end

    private

    def run(cohort, sources, link_column, actor:, context: nil)
      existing_scope = context ? context.scope(cohort.cohort_files.class_files) : cohort.cohort_files.class_files
      existing = existing_scope.pluck(:source_curriculum_file_id, :source_cohort_file_id)
      have = { source_curriculum_file_id: existing.map(&:first).compact.to_set, source_cohort_file_id: existing.map(&:last).compact.to_set }
      templates = if cohort.curriculum
        template_scope = context ? context.scope(cohort.curriculum.curriculum_files) : cohort.curriculum.curriculum_files
        template_scope.pluck(:id).to_set
      else
        Set.new
      end
      files = []
      skipped = 0
      failed = 0
      sources.each do |source|
        links = { link_column => source.id }
        template_id = source.try(:source_curriculum_file_id)
        links[:source_curriculum_file_id] = template_id if link_column == :source_cohort_file_id && templates.include?(template_id)
        file = import_one(cohort, source, links, actor, context: context) unless links.any? { |column, id| have.fetch(column).include?(id) }
        file ? files << file : skipped += 1
      rescue StandardError => error
        # One item failing to copy (storage unavailable, source removed mid-import, etc.) never stops the rest; it can be imported again.
        level = error.is_a?(StorageUnavailable) ? :info : :error
        Rails.logger.public_send(level, "[CohortFileImport] item_failed cohort_id=#{cohort.id} #{link_column}=#{source.id} #{error.class}")
        failed += 1
      end
      Result.new(files: files, skipped: skipped, failed: failed, auto_copied: CohortFileCopy.auto_copy_new_items(files, actor: actor, context: context))
    end

    # The new class item, or nil when it was already there or the cohort is
    # gone. Raises StorageUnavailable for an upload without storage.
    def import_one(cohort, source, links, actor, context: nil)
      target_school_id = context&.school_id || (cohort.school_id if SchoolContext.enabled?)
      attributes = links.merge(
        school_id: target_school_id,
        curriculum_id: (cohort.curriculum_id if target_school_id && links[:source_curriculum_file_id].present?),
        kind: source.kind, student_id: nil, uploaded_by_id: actor&.id || source.uploaded_by_id,
        title: source.title, description: source.description, folder: source.folder, visibility: source.visibility,
        auto_copy_to_students: source.auto_copy_to_students? && !source.staff_only?, ready: true
      )
      if source.link?
        insert(cohort, links, attributes.merge(external_url: source.external_url))
      elsif source.doc?
        insert(cohort, links, attributes.merge(doc_content: source.doc_content.to_s, doc_updated_at: Time.current, doc_updated_by_id: actor&.id))
      else
        import_stored_file(cohort, source, links, attributes, actor: actor, context: context, school_id: target_school_id)
      end
    end

    def import_stored_file(cohort, source, links, attributes, actor: nil, context: nil, school_id: nil)
      raise StorageUnavailable unless S3Service.configured?

      if context
        StorageGrant.authorize_read!(context: context, actor: actor, record: source, s3_key: source.s3_key,
          purpose: "cohort_file_import", require_actor: actor.present?)
      end

      token = SecureRandom.uuid
      key = "cohort_files/cohort_#{cohort.id}/shared/#{token}/#{source.filename}"
      attributes = attributes.merge(
        filename: source.filename, content_type: source.content_type, file_size: source.file_size, s3_key: key,
        upload_key: "cohort_file_uploads/cohort_#{cohort.id}/#{token}/#{source.filename}", upload_expires_at: Time.current
      )
      cohort.cohort_files.new(attributes).validate!
      begin
        S3Service.copy_object(source.s3_key, key)
        file = insert(cohort, links, attributes)
        remove_copied_object(key, school_id: school_id) unless file
        file
      rescue StandardError
        remove_copied_object(key, school_id: school_id)
        raise
      end
    end

    def insert(cohort, links, attributes)
      CohortFile.transaction do
        next nil unless Cohort.where(id: cohort.id).lock("FOR SHARE").pick(:id)
        next nil if already_imported?(cohort, links)

        CohortFile.create!(attributes.merge(cohort_id: cohort.id))
      end
    rescue ActiveRecord::RecordNotUnique => error
      # Only "this cohort already has it" is a skip; anything else is a real failure.
      raise unless already_imported?(cohort, links)

      Rails.logger.info("[CohortFileImport] concurrent_import_skipped cohort_id=#{cohort.id} #{error.class}")
      nil
    end

    def already_imported?(cohort, links)
      links.any? { |column, id| CohortFile.exists?(cohort_id: cohort.id, student_id: nil, column => id) }
    end

    def remove_copied_object(key, school_id: nil)
      return unless S3ObjectCleanup.delete_or_enqueue(key, reason: "cohort_file_import_rolled_back", school_id: school_id) == :failed

      Rails.logger.error("[CohortFileImport] import_cleanup_queued_for_retry")
    end
  end
end
