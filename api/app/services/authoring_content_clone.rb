# Content only. No learner table is read or written. Bulk inserts intentionally
# skip module's alumni enrollment callback and reuse existing media references.
# Caller owns the transaction and curriculum locks (before the tree locks).
class AuthoringContentClone
  attr_reader :module_map, :lesson_map

  def initialize(source:, name:, module_id: nil, destination: nil, position: nil, context: SchoolContext.current, verified_video_keys: [])
    @source, @name, @module_id, @destination, @position = source, name, module_id, destination, position
    @scoped = SchoolContext.enabled?
    @context = context if @scoped
    @verified_video_keys = verified_video_keys
    @maps = {}
  end

  def self.incomplete_tree_ownership?(source:, module_ids:, lesson_ids:, block_ids:)
    school_id = source.school_id
    curriculum_id = source.id
    mismatch = "school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?"
    CurriculumModule.where(id: module_ids).where(mismatch, school_id, curriculum_id).exists? ||
      Lesson.where(id: lesson_ids).where(mismatch, school_id, curriculum_id).exists? ||
      ContentBlock.where(id: block_ids).where(mismatch, school_id, curriculum_id).exists? ||
      KnowledgeCheck.where(content_block_id: block_ids).where(mismatch, school_id, curriculum_id).exists? ||
      ExerciseCheckPolicy.where(content_block_id: block_ids).where(mismatch, school_id, curriculum_id).exists? ||
      ObjectiveAlignment.where(lesson_id: lesson_ids).where(mismatch, school_id, curriculum_id).exists?
  end

  def call
    if @scoped
      raise SchoolContext::Denied unless @context&.owns?(@source) && (@destination.nil? || @context.owns?(@destination))

      raw_mods = @module_id ? @source.modules.where(id: @module_id) : @source.modules
      raw_module_ids = raw_mods.order(:id).lock("FOR SHARE").pluck(:id)
      raw_lesson_ids = Lesson.where(module_id: raw_module_ids).order(:id).lock("FOR SHARE").pluck(:id)
      raw_block_ids = ContentBlock.where(lesson_id: raw_lesson_ids).order(:id).lock("FOR SHARE").pluck(:id)
      verify_complete_source_ownership!(
        module_ids: raw_module_ids,
        lesson_ids: raw_lesson_ids,
        block_ids: raw_block_ids,
        cross_curriculum: @destination.nil? || @destination.id != @source.id
      )
      S3ObjectCleanup.authorize_video_copy!(ContentBlock.where(id: raw_block_ids), context: @context, verified_keys: @verified_video_keys)
      module_ids = raw_module_ids
      lesson_ids = raw_lesson_ids
      block_ids = raw_block_ids
    else
      mods = @source.modules
      mods = mods.where(id: @module_id) if @module_id
      module_ids = mods.order(:id).lock("FOR SHARE").pluck(:id)
      lesson_ids = Lesson.where(module_id: module_ids).order(:id).lock("FOR SHARE").pluck(:id)
      block_ids = ContentBlock.where(lesson_id: lesson_ids).order(:id).lock("FOR SHARE").pluck(:id)
    end
    destination = @destination || Curriculum.create!(@source.attributes.except("id", "created_at", "updated_at", "course_package_key").merge("name" => @name, "status" => "draft"))
    school_id = destination.school_id
    curriculum_key = school_id ? destination.id : nil
    # Cross-curriculum modules bring their rubric/objective definitions too.
    # Same-curriculum modules safely share those curriculum-level definitions.
    if destination.id != @source.id
      objectives = scope_for(LearningObjective).where(curriculum_id: @source.id)
      rubrics = scope_for(Rubric).where(curriculum_id: @source.id)
      reused = { LearningObjective => {}, Rubric => {} }
      if @module_id
        rubric_ids = scope_for(ContentBlock).where(id: block_ids).where.not(rubric_id: nil).distinct.pluck(:rubric_id)
        objective_ids = scope_for(RubricCriterion).where(rubric_id: rubric_ids).where.not(learning_objective_id: nil).pluck(:learning_objective_id) +
          scope_for(KnowledgeCheck).where(content_block_id: block_ids).where.not(learning_objective_id: nil).pluck(:learning_objective_id) +
          scope_for(ObjectiveAlignment).where(lesson_id: lesson_ids).pluck(:learning_objective_id)
        objectives = objectives.where(id: objective_ids.uniq)
        rubrics = rubrics.where(id: rubric_ids)
        reused = reused_definitions(destination, objective_ids, rubric_ids)
      end
      copy(LearningObjective, objectives, reuse: reused.fetch(LearningObjective)) do |r|
        r["curriculum_id"] = destination.id
        r["school_id"] = school_id
        r["code"] = "#{r['code']}.COPY-#{r['id']}" if @module_id
      end
      @new_rubric_ids = rubrics.pluck(:id) - reused.fetch(Rubric).keys
      copy(Rubric, rubrics, reuse: reused.fetch(Rubric)) do |r|
        r["curriculum_id"] = destination.id
        r["school_id"] = school_id
      end
      copy(RubricCriterion, scope_for(RubricCriterion).where(rubric_id: @new_rubric_ids)) do |r|
        remap(r, "rubric_id", Rubric)
        remap(r, "learning_objective_id", LearningObjective)
        r["school_id"] = school_id
        r["curriculum_id"] = curriculum_key
      end
    end
    @module_map = copy(CurriculumModule, scope_for(CurriculumModule).where(id: module_ids)) do |r|
      r["curriculum_id"] = destination.id
      r["school_id"] = school_id
      r["course_package_key"] = nil
      if @module_id
        r["name"] = @name
        r["position"] = @position
      end
    end
    @lesson_map = copy(Lesson, scope_for(Lesson).where(id: lesson_ids)) do |r|
      remap(r, "module_id", CurriculumModule)
      r["school_id"] = school_id
      r["curriculum_id"] = curriculum_key
      # A module inserted in an active curriculum must not expose its lessons.
      r["archived_at"] = Time.current if @module_id
    end
    allocate(ContentBlock, block_ids)
    copy(ContentBlock, scope_for(ContentBlock).where(id: block_ids)) do |r|
      remap(r, "lesson_id", Lesson)
      remap(r, "rubric_id", Rubric)
      r["school_id"] = school_id
      r["curriculum_id"] = curriculum_key
      r["body"] = LessonVideoMarkers.remap(r["body"], @maps.fetch(ContentBlock))
      %w[body solution].each { |key| r[key] = rewrite_links(r[key]) }
      # A whole-course copy keeps its final project and course review work;
      # a copied module is never its destination course's marked block.
      r["study_helper_final_project"] = false if @module_id
      r["course_review_work"] = false if @module_id
    end
    Lesson.ensure_required_teaching_content!(scope_for(Lesson).where(id: @lesson_map.values))
    copy(KnowledgeCheck, scope_for(KnowledgeCheck).where(content_block_id: block_ids)) do |r|
      remap(r, "content_block_id", ContentBlock)
      remap(r, "learning_objective_id", LearningObjective)
      r["school_id"] = school_id
      r["curriculum_id"] = curriculum_key
    end
    copy(ExerciseCheckPolicy, scope_for(ExerciseCheckPolicy).where(content_block_id: block_ids)) do |r|
      remap(r, "content_block_id", ContentBlock)
      r["school_id"] = school_id
      r["curriculum_id"] = curriculum_key
    end
    copy(ObjectiveAlignment, scope_for(ObjectiveAlignment).where(lesson_id: lesson_ids)) do |r|
      remap(r, "lesson_id", Lesson)
      remap(r, "content_block_id", ContentBlock)
      remap(r, "learning_objective_id", LearningObjective)
      r["school_id"] = school_id
      r["curriculum_id"] = curriculum_key
    end
    unless @module_id
      copy(CurriculumResource, CurriculumResource.where(curriculum_id: @source.id, ready: true)) do |r|
        r["curriculum_id"] = destination.id
        r["school_id"] = school_id if r.key?("school_id")
        r["upload_key"] = "course_resource_uploads/curriculum_#{destination.id}/#{SecureRandom.uuid}/#{r['filename']}"
      end
    end
    @destination_id = destination.id
    @module_id ? scope_for(CurriculumModule).find(@module_map.fetch(@module_id)) : destination
  end

  # Kept with the retry receipt so repeated module copies reuse definitions
  # even if a copied module is later removed. No learner references are stored.
  def definition_map
    return {} unless @module_id && @destination_id != @source.id

    { "curriculum_id" => @destination_id, "objectives" => (@maps[LearningObjective] || {}).stringify_keys,
      "rubrics" => (@maps[Rubric] || {}).stringify_keys }
  end

  private

  def scope_for(relation)
    return relation unless @scoped

    @context ? @context.scope(relation) : relation.none
  end

  def verify_complete_source_ownership!(module_ids:, lesson_ids:, block_ids:, cross_curriculum:)
    school_id = @source.school_id
    curriculum_id = @source.id
    incomplete = self.class.incomplete_tree_ownership?(source: @source, module_ids: module_ids, lesson_ids: lesson_ids, block_ids: block_ids)

    if !incomplete && cross_curriculum
      if @module_id
        rubric_ids = ContentBlock.where(id: block_ids).where.not(rubric_id: nil).distinct.pluck(:rubric_id)
        objective_ids = (
          RubricCriterion.where(rubric_id: rubric_ids).where.not(learning_objective_id: nil).pluck(:learning_objective_id) +
          KnowledgeCheck.where(content_block_id: block_ids).where.not(learning_objective_id: nil).pluck(:learning_objective_id) +
          ObjectiveAlignment.where(lesson_id: lesson_ids).pluck(:learning_objective_id)
        ).uniq
        incomplete =
          Rubric.where(id: rubric_ids).where("school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", school_id, curriculum_id).exists? ||
          RubricCriterion.where(rubric_id: rubric_ids).where("school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", school_id, curriculum_id).exists? ||
          LearningObjective.where(id: objective_ids).where("school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", school_id, curriculum_id).exists?
      else
        rubric_ids = Rubric.where(curriculum_id: curriculum_id).pluck(:id)
        incomplete =
          LearningObjective.where(curriculum_id: curriculum_id).where("school_id IS DISTINCT FROM ?", school_id).exists? ||
          Rubric.where(curriculum_id: curriculum_id).where("school_id IS DISTINCT FROM ?", school_id).exists? ||
          RubricCriterion.where(rubric_id: rubric_ids).where("school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", school_id, curriculum_id).exists?
      end
    end

    return unless incomplete

    raise AuthoringCloneService::Invalid, "Source curriculum ownership is incomplete and cannot be cloned until backfill finishes"
  end

  def reused_definitions(destination, objective_ids, rubric_ids)
    receipts = scope_for(AuthoringClone).where(record_type: "CurriculumModule")
      .where("definition_map @> ?", { curriculum_id: destination.id }.to_json).order(:id).pluck(:definition_map)
    wanted = { LearningObjective => [ "objectives", objective_ids ], Rubric => [ "rubrics", rubric_ids ] }
    wanted.to_h do |model, (key, ids)|
      candidates = receipts.each_with_object({}) do |receipt, result|
        receipt.fetch(key, {}).each { |old, copied| result[old.to_i] ||= copied if ids.include?(old.to_i) }
      end
      valid = scope_for(model).where(curriculum_id: destination.id, id: candidates.values).pluck(:id).to_set
      [ model, candidates.select { |_, copied| valid.include?(copied) } ]
    end
  end

  def allocate(model, ids)
    return @maps[model] = {} if ids.empty?

    connection = model.connection
    sequence = connection.select_value("SELECT pg_get_serial_sequence(#{connection.quote(model.table_name)}, 'id')")
    values = connection.select_values("SELECT nextval(#{connection.quote(sequence)}) FROM generate_series(1, #{ids.size.to_i})").map(&:to_i)
    @maps[model] = ids.sort.zip(values).to_h
  end

  def copy(model, scope, reuse: {})
    records = scope.reorder(:id).lock("FOR SHARE").to_a.reject { |record| reuse.key?(record.id) }
    map = (@maps[model] || allocate(model, records.map(&:id))).merge(reuse)
    @maps[model] = map
    rows = records.map do |record|
      row = record.attributes.merge("id" => map.fetch(record.id), "created_at" => Time.current, "updated_at" => Time.current)
      yield row
      row
    end
    rows.each_slice(500) { |batch| model.insert_all!(batch) }
    map
  end

  def remap(row, column, model)
    row[column] = (@maps[model] || {}).fetch(row[column], row[column])
  end

  def rewrite_links(text)
    return text if text.blank?

    text.gsub(%r{/(lessons|modules)/(\d+)(#block-(\d+))?}) do
      kind, id, anchor, block_id = Regexp.last_match.captures
      map = @maps[kind == "lessons" ? Lesson : CurriculumModule]
      next Regexp.last_match(0) unless map.key?(id.to_i)

      suffix = anchor && "#block-#{@maps.fetch(ContentBlock).fetch(block_id.to_i, block_id)}"
      "/#{kind}/#{map.fetch(id.to_i)}#{suffix}"
    end
  end
end
