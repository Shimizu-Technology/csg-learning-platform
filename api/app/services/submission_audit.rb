# Suggestions only: never updates content or learner progress.
class SubmissionAudit
  TERMS = /\b(submi(?:t|ts|tted|tting|ssions?)|deploy(?:ed|ing|ment)?|screenshots?|create an? (?:new |github )?repo(?:sitory)?|upload(?:ed|s|ing)?|turn (?:it )?in|(?:paste|share|send) (?:us )?your (?:repo )?(?:link|url))\b/i

  def self.prose(block)
    text = "#{block.title} #{block.body}".gsub(/```.*?(?:```|\z)|~~~.*?(?:~~~|\z)/m, " ").gsub(/`[^`\n]*`/, " ")
    CGI.unescapeHTML(Rails::HTML5::FullSanitizer.new.sanitize(text))
  end

  PUSH = /\bpush(?:ed|es|ing)?\s+(?:your\s+(?:changes|commits?|code|work)\b|(?:(?:your|to|the)\s+){0,2}(?:git(?:hub)?|repo(?:sitory)?)\b)/i

  def self.asks_for_work?(block)
    text = prose(block)
    text.match?(TERMS) || text.match?(PUSH)
  end

  def self.digest(block)
    Digest::SHA256.hexdigest([ block.title, block.body, block.block_type, block.submission_type, block.lesson.requires_submission ].to_json)
  end

  def self.suggested_type(block)
    return unless block.student_work_block?
    return if block.checkpoint? && block.knowledge_check.present?

    text = prose(block)
    return "repo_and_live_url_submission" if text.match?(/\bdeploy(?:ed|ing|ment)?\b/i)
    return "repo_url_submission" if text.match?(/\b(repo(?:sitory)?|github|push(?:ed|es|ing)?)\b/i)

    "text_submission"
  end

  def self.cohort_submissions(block, school:, context: SchoolContext.current)
    cohorts = block.lesson.curriculum_module.curriculum.cohorts
    cohorts = cohorts.select { |cohort| context&.owns?(cohort) } if SchoolContext.enabled?
    cohorts.map do |cohort|
      config = cohort.settings.dig("module_github_config", block.lesson.module_id.to_s) || {}
      type = block.effective_submission_type(requires_github: config["requires_github"] || false, feature_cohort: cohort, school: school)
      { id: cohort.id, name: cohort.name, submission_type: type }
    end
  end

  def self.candidate?(block, school:, context: SchoolContext.current)
    return false if SchoolContext.enabled? && !(context&.owns?(block) && context.owns?(block.lesson) && context.owns?(block.lesson.curriculum_module.curriculum))
    return false unless block.lesson.archived_at.nil? && block.lesson.published? && block.lesson.curriculum_module.curriculum.active?
    return false unless block.submission_type.nil? || block.submission_type_manual_complete?
    return false if block.checkpoint? && block.knowledge_check.present?
    return false unless asks_for_work?(block)

    cohorts = cohort_submissions(block, school: school, context: context)
    cohorts.empty? ? block.effective_submission_type == "manual_complete" : cohorts.any? { |row| row[:submission_type] == "manual_complete" }
  end

  def self.candidates(context: SchoolContext.current)
    scoped = SchoolContext.enabled?
    return [] if scoped && !context

    # Do not lazily create school settings on a read-only audit request.
    school = scoped ? FeatureSwitches.for_setting(SchoolSetting.for_context(context)) : FeatureSwitches.school(read_only: true)
    relation = scoped ? context.scope(ContentBlock) : ContentBlock.all
    relation = relation.joins(lesson: :curriculum_module)
      .joins("INNER JOIN curricula ON curricula.id = modules.curriculum_id")
      .where(submission_type: [ nil, :manual_complete ], lessons: { archived_at: nil, published: true }, curricula: { status: Curriculum.statuses.fetch("active") })
    if scoped
      relation = relation.where(lessons: { school_id: context.school_id }, modules: { school_id: context.school_id }, curricula: { school_id: context.school_id })
    end
    relation
      .includes(:submission_audit_review, :knowledge_check, lesson: { curriculum_module: { curriculum: :cohorts } })
      .order("modules.curriculum_id", "modules.position", "lessons.release_day", "lessons.position", "content_blocks.position", "content_blocks.id")
      .filter_map do |block|
        review = block.submission_audit_review
        review = nil if scoped && review && !context.owns?(review)
        next unless candidate?(block, school: school, context: context) && review&.content_digest != digest(block)

        cohorts = cohort_submissions(block, school: school, context: context)
        missing = cohorts.empty? ? block.effective_submission_type == "manual_complete" : cohorts.any? { |row| row[:submission_type] == "manual_complete" }
        [ block, cohorts ] if missing
      end
  end

  def self.blocks(context: SchoolContext.current)
    candidates(context: context).map(&:first)
  end

  def self.rows(context: SchoolContext.current)
    scoped = SchoolContext.enabled?
    candidates = self.candidates(context: context)
    impacts = LessonCompletionImpact.for_lessons(candidates.map { |block, _| block.lesson })
    progress_scope = scoped ? (context ? context.scope(Progress) : Progress.none) : Progress.all
    counts = progress_scope.completed.where(content_block_id: candidates.map { |block, _| block.id }).group(:content_block_id).distinct.count(:user_id)
    candidates.map do |block, cohorts|
      lesson = block.lesson
      mod = lesson.curriculum_module
      { id: block.id, title: block.title, body: block.body, lesson_id: lesson.id, lesson_title: lesson.title,
        module_id: mod.id, module_name: mod.name, curriculum_id: mod.curriculum.id, curriculum_name: mod.curriculum.name,
        completed_learners: counts.fetch(block.id, 0), suggested_type: suggested_type(block), content_digest: digest(block), cohort_submissions: cohorts, completion_impact: impacts.fetch(lesson.id) }
    end
  end
end
