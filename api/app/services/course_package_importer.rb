require "digest"

# Import reusable teaching material only. Enrollment, access, payments and media
# remain separate staff actions. Package keys never identify legacy curricula.
class CoursePackageImporter
  class InvalidPackage < StandardError; end
  MAX_BYTES = 2.megabytes
  IDENTIFIER = /\A[a-z0-9][a-z0-9-]{0,79}\z/
  TEXT_LIMIT = 100_000
  MEDIA_BLOCK_TYPES = %w[video recording].freeze
  EXERCISE_BLOCK_TYPES = %w[exercise code_challenge].freeze
  ALLOWED_VIDEO_BLOCK_KEYS = %w[video_segments].freeze
  VIDEO_SEGMENT_KEYS = %w[label start_seconds end_seconds required].freeze
  VIDEO_SEGMENT_METADATA_KEYS = %w[
    video_segments
    video_segments_version
    video_segments_review_method
    video_segments_reviewed_at
  ].freeze
  SNAPSHOT_VERSION_PREFIX = "v2:".freeze
  MEDIA_BODY_URI_PATTERN = CoursePackageMediaValidation::MEDIA_BODY_URI_PATTERN
  MEDIA_BODY_S3_KEY_PATTERN = CoursePackageMediaValidation::MEDIA_BODY_S3_KEY_PATTERN

  def initialize(package, school: nil, context: SchoolContext.current)
    @package = package
    @school_id = resolve_school_id(school: school, context: context)
    validate!
    @raw_digest = Digest::SHA256.hexdigest(JSON.generate(@package))
    @digest = Digest::SHA256.hexdigest(JSON.generate(canonical_package(@package)))
  end

  def preview
    require_school_if_scoped!
    existing = package_curriculum(curriculum_scope)
    unchanged = matching_digest?(existing)
    validate_revision!(existing) if existing && !unchanged
    {
      key: @package.fetch("key"), revision: @package.fetch("revision"), title: @package.fetch("title"),
      modules: @package.fetch("modules").size,
      lessons: @package.fetch("modules").sum { |mod| mod.fetch("lessons").size },
      blocks: @package.fetch("modules").sum { |mod| mod.fetch("lessons").sum { |lesson| lesson.fetch("blocks").size } },
      existing_curriculum_id: existing&.id, unchanged: unchanged,
      status: existing&.status || "draft", assigned: existing ? existing_cohorts(existing).exists? : false,
      **where_used(existing),
      skipped_study_helper_changes: existing && !unchanged ? skipped_study_helper_changes(existing) : [],
      skipped_final_project_mark: existing && !unchanged ? skipped_final_project_mark(existing) : nil
    }
  end

  def call
    require_school_if_scoped!
    Curriculum.transaction do
      curriculum = package_curriculum(curriculum_scope.lock)
      if curriculum
        return { curriculum_id: curriculum.id, unchanged: true } if matching_digest?(curriculum)
        validate_revision!(curriculum)
      else
        curriculum = Curriculum.create!(name: @package.fetch("title"), status: :draft, course_package_key: @package.fetch("key"), school_id: @school_id)
      end
      staff_section_block_ids = if curriculum.course_package_digest.present?
        lock_imported_content!(curriculum)
        verify_imported_content!(curriculum)
      else
        []
      end
      curriculum.update!(name: @package.fetch("title"), description: @package["description"], total_weeks: @package.fetch("total_weeks"), course_package_revision: @package.fetch("revision"), course_package_digest: @digest)
      existing_modules = curriculum.modules.index_by(&:course_package_key)
      missing_modules = existing_modules.keys.compact - @package.fetch("modules").map { |mod| mod.fetch("key") }
      raise InvalidPackage, "Package cannot remove existing modules" if missing_modules.any?
      @package.fetch("modules").each_with_index do |data, position|
        mod = existing_modules[data.fetch("key")] || curriculum.modules.build
        mod.update!(name: data.fetch("title"), description: data["description"], course_package_key: data.fetch("key"), module_type: data.fetch("module_type", "workshop"), position: position, total_days: data.fetch("total_days"), day_offset: 0, schedule_days: data.fetch("schedule_days"))
        import_lessons(mod, data.fetch("lessons"))
      end
      curriculum.update!(course_package_content_snapshot: curriculum_snapshot(curriculum, staff_section_block_ids: staff_section_block_ids))
      { curriculum_id: curriculum.id, unchanged: false }
    end
  rescue ActiveRecord::RecordInvalid => error
    raise InvalidPackage, error.record.errors.full_messages.join(", ")
  rescue ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure, ActiveRecord::LockWaitTimeout
    raise InvalidPackage, "Content changed concurrently; preview the package again"
  rescue ActiveRecord::RecordNotUnique
    raise InvalidPackage, "This package was imported concurrently; preview it again"
  end

  private

  def resolve_school_id(school:, context:)
    unless SchoolContext.enabled?
      if school.present?
        id = school.is_a?(School) ? school.id : Integer(school.to_s, 10)
        unless id == School::CSG_ID
          raise InvalidPackage, "Non-CSG course package imports require multi-school activation (ACTIVE_SCHOOL_SLUGS)"
        end
      end
      return nil
    end

    return school.id if school.is_a?(School)
    return Integer(school.to_s, 10) if school.present?

    context&.school_id
  end

  def require_school_if_scoped!
    return unless SchoolContext.enabled? && @school_id.nil?

    raise InvalidPackage, "An explicit school context is required to import a course package"
  end

  # One curriculum per package key. Flag off, a NULL-school draft and a CSG
  # draft can share a key (separate partial unique indexes); refuse rather
  # than update whichever row an unordered lookup returns.
  def package_curriculum(scope)
    matches = scope.where(course_package_key: @package.fetch("key")).order(:id).limit(2).to_a
    if matches.size > 1
      raise InvalidPackage, "Curricula #{matches.map(&:id).join(' and ')} both use package key " \
        "#{@package.fetch('key')}; resolve the duplicate before importing"
    end

    matches.first
  end

  # Flag off, a package curriculum is legacy CSG whether or not the OK B
  # stamp has set its school_id yet (LegacyCsgOwned::LEGACY_SCHOOL_IDS).
  def curriculum_scope
    @school_id ? Curriculum.where(school_id: @school_id) : Curriculum.where(school_id: LegacyCsgOwned::LEGACY_SCHOOL_IDS)
  end

  def existing_cohorts(curriculum)
    @school_id ? curriculum.cohorts.where(school_id: @school_id) : curriculum.cohorts
  end

  # The curriculum this package already updates and the cohorts and offerings
  # using it (L-3.2 "imported package → curriculum and cohorts"), so an admin
  # sees what a re-import reaches before it runs. Importing is admin-only, so
  # every cohort is named. One query, whatever the number of cohorts.
  def where_used(existing)
    return { curriculum: nil, cohorts: [] } unless existing

    cohorts = existing_cohorts(existing).order(:start_date, :id).to_a
    {
      curriculum: { id: existing.id, name: existing.name, revision: existing.course_package_revision },
      cohorts: cohorts.map do |cohort|
        { id: cohort.id, name: cohort.name, status: cohort.effective_status, course_delivery: cohort.course_delivery,
          on_sale: cohort.self_paced? && cohort.public_checkout_enabled? }
      end
    }
  end

  def import_lessons(mod, lessons)
    existing = mod.all_lessons.includes(:content_blocks).index_by { |lesson| lesson.content_blocks.first&.metadata&.fetch("package_lesson_key", nil) }
    raise InvalidPackage, "Package cannot remove existing lessons" if (existing.keys.compact - lessons.map { |lesson| lesson.fetch("key") }).any?
    lessons.each_with_index do |data, position|
      lesson = existing[data.fetch("key")] || mod.lessons.build
      lesson.with_teaching_content_changes do
        lesson.update!(title: data.fetch("title"), lesson_type: data.fetch("lesson_type"), position: position, release_day: data.fetch("release_day"), required: data.fetch("required"), requires_submission: data.fetch("blocks").any? { |block| block.fetch("submission_type", "manual_complete") != "manual_complete" })
        blocks = lesson.content_blocks.index_by { |block| block.metadata["package_block_key"] }
        blocks_changed = false
        raise InvalidPackage, "Package cannot remove existing blocks" if (blocks.keys.compact - data.fetch("blocks").map { |block| block.fetch("key") }).any?
        data.fetch("blocks").each_with_index do |block, block_position|
          record = blocks[block.fetch("key")] || lesson.content_blocks.build
          metadata = (record.metadata || {}).merge(
            "package_lesson_key" => data.fetch("key"),
            "package_block_key" => block.fetch("key"),
            "course_package_key" => @package.fetch("key")
          )
          record.assign_attributes(block_type: block.fetch("block_type"), position: block_position, title: block["title"], body: block["body"], solution: block["solution"], filename: block["filename"], submission_type: block.fetch("submission_type", "manual_complete"), metadata: metadata)
          if block.key?("study_helper") && study_helper_setting_update_for(record, block["study_helper"]) == :apply
            record.study_helper_setting = block["study_helper"]
          end
          # Set-only: an import never clears the mark, and never adds a second
          # one when the owner has already marked another block in this course.
          if block["study_helper_final_project"] == true && !record.study_helper_final_project &&
              !ContentBlock.study_helper_final_project_in(mod.curriculum_id).where.not(id: record.id).exists?
            record.study_helper_final_project = true
          end
          if block.key?("video_segments")
            normalized_segments = normalize_package_video_segments(block["video_segments"])
            if normalized_segments.empty?
              record.metadata = record.metadata.except(*VIDEO_SEGMENT_METADATA_KEYS)
            elsif record.new_record? ||
                record.metadata["video_segments"] != normalized_segments ||
                record.metadata["video_segments_version"] != VideoSegmentSet::CURRENT_VERSION
              record.author_video_sections(normalized_segments)
            end
          end
          record.rubric = import_rubric(record.rubric, block["rubric"], mod.curriculum)
          blocks_changed = true if record.new_record? || record.changed?
          record.save!
        end
        # Advance the lesson version so an open block editor sees the import.
        lesson.touch if blocks_changed && !lesson.saved_change_to_updated_at?
      end
    end
  end

  def validate_revision!(curriculum)
    raise InvalidPackage, "Use a new revision for changed content" if curriculum.course_package_revision == @package.fetch("revision")
    raise InvalidPackage, "Assigned or active curricula must be revised through the content editor" if !curriculum.draft? || existing_cohorts(curriculum).exists?
    verify_imported_content!(curriculum)
  end

  def import_rubric(existing, data, curriculum)
    raise InvalidPackage, "Package cannot remove an existing rubric" if existing && !data
    return unless data

    rubric = existing || curriculum.rubrics.build
    rubric.assign_attributes(title: data.fetch("title"), description: data["description"], active: true)
    rubric.rubric_criteria.destroy_all if rubric.persisted?
    data.fetch("criteria").each_with_index do |criterion, position|
      rubric.rubric_criteria.build(title: criterion.fetch("title"), description: criterion.fetch("description"), position: position)
    end
    rubric.save!
    rubric
  end

  def lock_imported_content!(curriculum)
    curriculum.rubrics.reorder(:id).lock.each { |rubric| rubric.rubric_criteria.reorder(:id).lock.load }
    curriculum.modules.reorder(:id).lock.each do |mod|
      mod.all_lessons.reorder(:id).lock.each do |lesson|
        lesson.content_blocks.reorder(:id).lock.load
      end
    end
  end

  def verify_imported_content!(curriculum)
    snapshot = curriculum.course_package_content_snapshot
    staff_section_block_ids = if snapshot.present? && snapshot.start_with?(SNAPSHOT_VERSION_PREFIX)
      parsed = parse_v2_snapshot(snapshot)
      unless parsed && parsed[:digest] == compute_curriculum_fingerprint(curriculum, include_video_segments: true)
        raise InvalidPackage, "Draft was edited after import; use the content editor to preserve those changes"
      end
      parsed[:staff_section_block_ids]
    else
      unless snapshot == legacy_curriculum_fingerprint(curriculum)
        raise InvalidPackage, "Draft was edited after import; use the content editor to preserve those changes"
      end
      curriculum_block_ids_with_sections(curriculum)
    end
    verify_staff_sections_not_overwritten!(curriculum, staff_section_block_ids)
    verify_section_credit_preserved!(curriculum)
    staff_section_block_ids
  end

  def curriculum_snapshot(curriculum, staff_section_block_ids: [])
    payload = {
      "digest" => compute_curriculum_fingerprint(curriculum, include_video_segments: true),
      "staff_section_block_ids" => active_staff_section_block_ids(curriculum, staff_section_block_ids)
    }
    "#{SNAPSHOT_VERSION_PREFIX}#{JSON.generate(payload)}"
  end

  def parse_v2_snapshot(snapshot)
    body = snapshot.delete_prefix(SNAPSHOT_VERSION_PREFIX)
    if body.start_with?("{")
      parsed = JSON.parse(body)
      return nil unless parsed.is_a?(Hash) && parsed["digest"].is_a?(String)
      return nil unless parsed["staff_section_block_ids"].is_a?(Array) &&
        parsed["staff_section_block_ids"].all? { |id| id.is_a?(Integer) }

      { digest: parsed["digest"], staff_section_block_ids: parsed["staff_section_block_ids"] }
    else
      { digest: body, staff_section_block_ids: [] }
    end
  rescue JSON::ParserError
    nil
  end

  def active_staff_section_block_ids(curriculum, candidate_ids)
    candidates = Array(candidate_ids).map(&:to_i).uniq
    return [] if candidates.empty?

    curriculum_block_ids_with_sections(curriculum) & candidates
  end

  def curriculum_block_ids_with_sections(curriculum)
    curriculum.modules.reload.includes(all_lessons: :content_blocks).flat_map do |mod|
      mod.all_lessons.flat_map do |lesson|
        lesson.content_blocks.filter_map { |block| block.id if existing_video_segments?(block) }
      end
    end.sort
  end

  def legacy_curriculum_fingerprint(curriculum)
    compute_curriculum_fingerprint(curriculum, include_video_segments: false)
  end

  def compute_curriculum_fingerprint(curriculum, include_video_segments:)
    package_metadata_keys = %w[package_lesson_key package_block_key course_package_key]
    package_metadata_keys += [ "video_segments" ] if include_video_segments

    data = {
      curriculum: curriculum.attributes.slice("name", "description", "total_weeks"),
      rubrics: curriculum.rubrics.reload.order(:id).includes(:rubric_criteria).map do |rubric|
        { rubric: rubric.attributes.slice("id", "title", "description", "active"), criteria: rubric.rubric_criteria.order(:id).map { |criterion| criterion.attributes.slice("id", "title", "description", "position", "learning_objective_id") } }
      end,
      modules: curriculum.modules.reload.includes(all_lessons: :content_blocks).map do |mod|
        {
          module: mod.attributes.slice("id", "course_package_key", "name", "description", "position", "total_days", "day_offset", "schedule_days", "module_type"),
          lessons: mod.all_lessons.order(:id).map do |lesson|
            {
              lesson: lesson.attributes.slice("id", "title", "lesson_type", "position", "release_day", "required", "requires_submission", "archived_at"),
              blocks: lesson.content_blocks.order(:id).map do |block|
                block.attributes.slice("id", "block_type", "position", "title", "body", "solution", "filename", "submission_type", "submission_config", "rubric_id").merge("package_keys" => block.metadata.slice(*package_metadata_keys))
              end
            }
          end
        }
      end
    }
    Digest::SHA256.hexdigest(JSON.generate(data))
  end

  def each_existing_block_revision(curriculum)
    existing_modules = curriculum.modules.reload.includes(all_lessons: :content_blocks).index_by(&:course_package_key)
    @package.fetch("modules").each do |mod_data|
      mod = existing_modules[mod_data.fetch("key")]
      next unless mod

      existing_lessons = mod.all_lessons.index_by { |lesson| lesson.content_blocks.first&.metadata&.fetch("package_lesson_key", nil) }
      mod_data.fetch("lessons").each do |lesson_data|
        lesson = existing_lessons[lesson_data.fetch("key")]
        next unless lesson

        existing_blocks = lesson.content_blocks.index_by { |block| block.metadata["package_block_key"] }
        lesson_data.fetch("blocks").each do |block_data|
          record = existing_blocks[block_data.fetch("key")]
          next unless record

          yield lesson_data, block_data, record
        end
      end
    end
  end

  def verify_staff_sections_not_overwritten!(curriculum, staff_section_block_ids)
    return if staff_section_block_ids.empty?

    protected_ids = staff_section_block_ids.to_set
    each_existing_block_revision(curriculum) do |lesson_data, block_data, record|
      next unless protected_ids.include?(record.id) && existing_video_segments?(record)
      next unless block_data.key?("video_segments") || !MEDIA_BLOCK_TYPES.include?(block_data.fetch("block_type"))

      raise InvalidPackage, "Draft has staff-authored recording sections in lesson '#{lesson_data.fetch('key')}' block '#{block_data.fetch('key')}'; omit video_segments or use the content editor to preserve those changes"
    end
  end

  def verify_section_credit_preserved!(curriculum)
    each_existing_block_revision(curriculum) do |lesson_data, block_data, record|
      existing_ranges = section_range_keys(record.metadata.to_h["video_segments"])
      next if existing_ranges.empty?

      incoming_ranges = if !MEDIA_BLOCK_TYPES.include?(block_data.fetch("block_type"))
        []
      elsif block_data.key?("video_segments")
        section_range_keys(normalize_package_video_segments(block_data["video_segments"]))
      else
        existing_ranges
      end

      removed_ranges = existing_ranges - incoming_ranges
      next if removed_ranges.empty?

      credited = credited_section_ranges(record.id)
      protected_removed = (removed_ranges & credited).sort
      next if protected_removed.empty?

      raise InvalidPackage, "Cannot remove or change recording section range(s) with saved learner credit (#{protected_removed.join(', ')}) in lesson '#{lesson_data.fetch('key')}' block '#{block_data.fetch('key')}'"
    end
  end

  def existing_video_segments?(record)
    segments = record.metadata.to_h["video_segments"]
    segments.is_a?(Array) && segments.any?
  end

  def section_range_keys(raw_segments)
    return [] unless raw_segments.is_a?(Array) && raw_segments.any?

    VideoSegmentSet.normalize(raw_segments).map do |segment|
      "#{segment.fetch('start_seconds')}:#{segment.fetch('end_seconds')}"
    end.uniq
  rescue ArgumentError, TypeError
    []
  end

  def credited_section_ranges(block_id)
    Progress.where(content_block_id: block_id)
      .where("completed_video_sections <> '{}'::jsonb")
      .pluck(:completed_video_sections)
      .flat_map { |by_source| by_source.is_a?(Hash) ? by_source.values : [] }
      .flat_map { |keys| keys.is_a?(Array) ? keys : [] }
      .select { |key| key.is_a?(String) }
      .uniq
  end

  def validate!
    fail_with("Package must be an object") unless @package.is_a?(Hash)
    fail_with("Package exceeds 2 MB") if JSON.generate(@package).bytesize > MAX_BYTES
    fail_with("Unsupported schema version") unless @package["schema_version"] == 1
    identifier!(@package["key"])
    text!(@package["revision"], 80, required: true)
    text!(@package["title"], 160, required: true)
    text!(@package["description"], TEXT_LIMIT)
    integer!(@package["total_weeks"], 1..52)
    list!(@package["modules"], 1..20)
    unique_keys!(@package["modules"])
    lesson_count = 0
    final_project_blocks = 0
    @package["modules"].each do |mod|
      object!(mod)
      identifier!(mod["key"])
      text!(mod["title"], 160, required: true)
      text!(mod["description"], TEXT_LIMIT)
      integer!(mod["total_days"], 1..365)
      fail_with("Invalid module schedule") unless CurriculumModule::SCHEDULE_PATTERNS.key?(mod["schedule_days"])
      fail_with("Invalid module type") unless CurriculumModule.module_types.key?(mod.fetch("module_type", "workshop"))
      list!(mod["lessons"], 1..250)
      unique_keys!(mod["lessons"])
      lesson_count += mod["lessons"].size
      mod["lessons"].each do |lesson|
        object!(lesson)
        identifier!(lesson["key"])
        text!(lesson["title"], 160, required: true)
        fail_with("Invalid lesson type") unless Lesson.lesson_types.key?(lesson["lesson_type"])
        integer!(lesson["release_day"], 0...mod["total_days"])
        fail_with("Release day is outside the schedule") unless CurriculumModule::SCHEDULE_PATTERNS.fetch(mod["schedule_days"]).include?(lesson["release_day"] % 7)
        fail_with("required must be true or false") unless [ true, false ].include?(lesson["required"])
        list!(lesson["blocks"], 1..20)
        unique_keys!(lesson["blocks"])
        lesson["blocks"].each do |block|
          object!(block)
          identifier!(block["key"])
          fail_with("Invalid block type") unless ContentBlock.block_types.key?(block["block_type"])
          fail_with("Invalid submission type") unless %w[manual_complete text_submission repo_url_submission repo_and_live_url_submission].include?(block.fetch("submission_type", "manual_complete"))
          %w[body solution].each { |field| text!(block[field], TEXT_LIMIT) }
          text!(block["title"], 160)
          text!(block["filename"], 160)
          validate_rubric!(block["rubric"]) if block.key?("rubric")
          validate_study_helper!(block["study_helper"], block_type: block["block_type"], lesson_key: lesson["key"], block_key: block["key"]) if block.key?("study_helper")
          if block.key?("study_helper_final_project")
            validate_study_helper_final_project!(block["study_helper_final_project"], block_type: block["block_type"], lesson_key: lesson["key"], block_key: block["key"])
            final_project_blocks += 1
          end
          fail_with("Media must be attached through the normal upload flow") if block.keys.any? { |key| key.match?(/video|s3|media_url/i) && !ALLOWED_VIDEO_BLOCK_KEYS.include?(key) }
          validate_video_segments!(block["video_segments"], block_type: block["block_type"], lesson_key: lesson["key"], block_key: block["key"]) if block.key?("video_segments")
          if MEDIA_BLOCK_TYPES.include?(block["block_type"]) && media_reference_in_body?(block["body"])
            fail_with("Media must be attached through the normal upload flow")
          end
        end
      end
    end
    fail_with("Too many lessons") if lesson_count > 250
    fail_with("Only one block can set study_helper_final_project") if final_project_blocks > 1
  end

  def matching_digest?(curriculum)
    digest = curriculum&.course_package_digest
    digest.present? && (digest == @digest || digest == @raw_digest)
  end

  def canonical_package(package)
    canonical_modules = package.fetch("modules").map do |mod|
      canonical_mod = mod["module_type"] == "workshop" ? mod.reject { |key, _| key == "module_type" } : mod
      canonical_lessons = canonical_mod.fetch("lessons").map do |lesson|
        canonical_blocks = lesson.fetch("blocks").map do |block|
          if block.key?("video_segments")
            block.merge("video_segments" => normalize_package_video_segments(block["video_segments"]))
          else
            block
          end
        end
        lesson.merge("blocks" => canonical_blocks)
      end
      canonical_mod.merge("lessons" => canonical_lessons)
    end
    package.merge("modules" => canonical_modules)
  end

  def media_reference_in_body?(body)
    CoursePackageMediaValidation.media_reference?(body)
  end

  def validate_study_helper!(setting, block_type:, lesson_key:, block_key:)
    context = "lesson '#{lesson_key}' block '#{block_key}'"
    unless EXERCISE_BLOCK_TYPES.include?(block_type)
      fail_with("Study helper setting is only allowed on exercise or code_challenge blocks (#{context})")
    end
    unless setting.is_a?(String) && ContentBlock.study_helper_settings.key?(setting)
      fail_with("Study helper setting must be one of #{ContentBlock.study_helper_settings.keys.join(', ')} (#{context})")
    end
  end

  def validate_study_helper_final_project!(value, block_type:, lesson_key:, block_key:)
    context = "lesson '#{lesson_key}' block '#{block_key}'"
    unless EXERCISE_BLOCK_TYPES.include?(block_type)
      fail_with("study_helper_final_project is only allowed on exercise or code_challenge blocks (#{context})")
    end
    unless value == true
      fail_with("study_helper_final_project can only be true; a package can't clear the mark (#{context})")
    end
  end

  # The package's final-project block, when the course already marks a
  # different block. The import keeps the owner's mark and skips the package's.
  def skipped_final_project_mark(curriculum)
    lesson_data, block_data = @package.fetch("modules").flat_map { |mod| mod.fetch("lessons") }
      .flat_map { |lesson| lesson.fetch("blocks").map { |block| [ lesson, block ] } }
      .find { |_lesson, block| block["study_helper_final_project"] == true }
    return unless block_data

    record = nil
    each_existing_block_revision(curriculum) { |_lesson, data, existing| record = existing if data.equal?(block_data) }
    current = ContentBlock.study_helper_final_project_in(curriculum.id).where.not(id: record&.id).includes(:lesson).order(:id).first
    return unless current

    {
      lesson_key: lesson_data.fetch("key"),
      lesson_title: lesson_data.fetch("title"),
      block_key: block_data.fetch("key"),
      block_title: block_data["title"].presence || record&.title.presence || block_data.fetch("key"),
      marked_lesson_id: current.lesson_id,
      marked_lesson_title: current.lesson.title,
      marked_block_title: current.display_title(fallback: "Untitled block")
    }
  end

  def study_helper_setting_update_for(record, requested)
    current = record.study_helper_setting || "not_set"
    return :unchanged if requested == current
    return :apply if current == "not_set" || requested == "no_ai_help"

    :skip
  end

  def skipped_study_helper_changes(curriculum)
    skipped = []
    each_existing_block_revision(curriculum) do |lesson_data, block_data, record|
      next unless block_data.key?("study_helper")

      requested = block_data["study_helper"]
      next unless study_helper_setting_update_for(record, requested) == :skip

      skipped << {
        lesson_key: lesson_data.fetch("key"),
        lesson_title: lesson_data.fetch("title"),
        block_key: block_data.fetch("key"),
        block_title: block_data["title"].presence || record.title.presence || block_data.fetch("key"),
        current: record.study_helper_setting,
        requested: requested
      }
    end
    skipped
  end

  def validate_video_segments!(segments, block_type:, lesson_key:, block_key:)
    context = "lesson '#{lesson_key}' block '#{block_key}'"
    unless MEDIA_BLOCK_TYPES.include?(block_type)
      fail_with("Recording sections are only allowed on video or recording blocks (#{context})")
    end
    unless segments.is_a?(Array)
      fail_with("Recording sections must be a list of sections with a start and end (#{context})")
    end

    segments.each_with_index do |segment, index|
      unless segment.is_a?(Hash)
        fail_with("Recording section #{index + 1} must be an object (#{context})")
      end
      unknown = segment.keys.map(&:to_s) - VIDEO_SEGMENT_KEYS
      if unknown.any?
        if unknown.any? { |key| key.match?(/video|s3|media_url/i) }
          fail_with("Media must be attached through the normal upload flow")
        end
        fail_with("Recording section #{index + 1} has unknown key(s): #{unknown.sort.join(', ')} (#{context})")
      end
      if segment.key?("label") && !segment["label"].is_a?(String)
        fail_with("Recording section #{index + 1} label must be a string (#{context})")
      end
      if (label_error = CoursePackageMediaValidation.section_label_error(segment["label"], section_number: index + 1))
        fail_with("#{label_error} (#{context})")
      end
      if segment.key?("required") && ![ true, false ].include?(segment["required"])
        fail_with("Recording section #{index + 1} required must be true or false (#{context})")
      end
      %w[start_seconds end_seconds].each do |field|
        unless segment[field].is_a?(Integer)
          fail_with("Recording section #{index + 1} #{field.delete_suffix('_seconds')} must be a non-negative whole number of seconds (#{context})")
        end
      end
    end

    normalize_package_video_segments(segments)
  rescue ArgumentError => error
    fail_with("#{error.message} (#{context})")
  end

  # Validate in original order so error messages report source section numbers,
  # then apply deterministic source-order tie-breaking for equal start_seconds
  # without altering VideoSegmentSet's shared lesson-editor sort.
  def normalize_package_video_segments(segments)
    VideoSegmentSet.normalize_for_authoring(segments)
    stably_ordered = segments.each_with_index.sort_by { |segment, index| [ segment.fetch("start_seconds"), index ] }.map(&:first)
    VideoSegmentSet.normalize_for_authoring(stably_ordered)
  end

  def validate_rubric!(rubric)
    object!(rubric)
    text!(rubric["title"], 160, required: true)
    text!(rubric["description"], TEXT_LIMIT)
    list!(rubric["criteria"], 1..12)
    rubric["criteria"].each do |criterion|
      object!(criterion)
      text!(criterion["title"], 160, required: true)
      text!(criterion["description"], 1_500, required: true)
    end
  end

  def fail_with(message)
    raise InvalidPackage, message
  end

  def object!(value)
    fail_with("Expected an object") unless value.is_a?(Hash)
  end

  def list!(value, range)
    fail_with("Invalid list size") unless value.is_a?(Array) && range.cover?(value.size)
  end

  def identifier!(value)
    fail_with("Invalid package key") unless value.is_a?(String) && IDENTIFIER.match?(value)
  end

  def text!(value, maximum, required: false)
    return if value.nil? && !required
    fail_with("Invalid or oversized text field") unless value.is_a?(String) && value.length <= maximum && (!required || value.strip.present?)
  end

  def integer!(value, range)
    fail_with("Invalid integer field") unless value.is_a?(Integer) && range.cover?(value)
  end

  def unique_keys!(values)
    values.each { |value| object!(value) }
    keys = values.map { |value| value["key"] }
    fail_with("Duplicate package keys") if keys.uniq.size != keys.size
  end
end
