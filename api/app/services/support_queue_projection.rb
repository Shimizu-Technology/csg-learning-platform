class SupportQueueProjection
  RECENT_RESOLVED_LIMIT = 20

  # `lesson_id` / `module_id` narrow the help-request lists and help counts to
  # requests asked from that lesson (or its exercises), or from any lesson in
  # that module, still inside `cohort_ids`. A malformed id matches nothing.
  # The rest of the page (students, follow-up plans) is unchanged.
  def initialize(now: Time.current, cohort_ids: nil, lesson_id: nil, module_id: nil, student_id: nil, context: SchoolContext.current)
    @now = now
    @cohort_ids = cohort_ids
    @student_id = student_id.present? ? (positive_id(student_id) || 0) : nil
    @lesson_filter = lesson_id.present? ? (positive_id(lesson_id) || 0) : nil
    @module_filter = module_id.present? ? (positive_id(module_id) || 0) : nil
    @scoped = SchoolContext.enabled?
    @context = context if @scoped
  end

  def call
    active_requests = scoped(help_request_scope.active_queue).includes(:cohort, :student, :owner, replies: :author).queue_order.to_a
    resolved = scoped(help_request_scope.status_resolved).includes(:cohort, :student, :owner, replies: :author).order(resolved_at: :desc).limit(RECENT_RESOLVED_LIMIT).to_a
    blocks = LearningDestination.help_request_blocks(active_requests + resolved)
    student_enrollment_scope = if @student_id
      enrollment_scope.where(user_id: @student_id)
    elsif @scoped
      enrollment_scope.active
    end
    attention = AttentionProjection.new(now: @now, cohort_ids: @cohort_ids, enrollment_scope: student_enrollment_scope, context: @context).call
    students = attention[:students]
    intervention_scope = base_intervention_scope.active
    intervention_scope = intervention_scope.joins(:enrollment).where(enrollments: { cohort_id: @cohort_ids }) if @cohort_ids
    intervention_scope = intervention_scope.joins(:enrollment).where(enrollments: { user_id: @student_id }) if @student_id
    active_interventions = intervention_scope.includes(enrollment: [ :user, :cohort ], owner: [], created_by: [], recovery_plan: []).recent_first.to_a
    due_interventions = active_interventions.count { |intervention| intervention.next_follow_up_at.present? && intervention.next_follow_up_at <= @now }
    recovery_scope = base_recovery_plan_scope.status_active
    recovery_scope = recovery_scope.joins(:enrollment).where(enrollments: { cohort_id: @cohort_ids }) if @cohort_ids
    recovery_scope = recovery_scope.joins(:enrollment).where(enrollments: { user_id: @student_id }) if @student_id
    active_recovery_plans = recovery_scope.includes(enrollment: [ :user, :cohort ], owner: [], created_by: []).to_a
    # Each plan reports whether its owner can still teach the cohort (owner_valid).
    owned_records = active_interventions + active_recovery_plans
    if @scoped
      owner_eligibility = SupportStaffAccess.preload_cohort_owner_eligibility(owned_records)
    else
      User.preload_assigned_cohort_ids(owned_records.map(&:owner))
    end

    {
      generated_at: @now,
      summary: {
        open_help_count: active_requests.count(&:status_open?),
        acknowledged_help_count: active_requests.count(&:status_acknowledged?),
        urgent_help_count: active_requests.count(&:urgency_urgent?),
        **attention[:summary],
        active_intervention_count: active_interventions.size,
        due_follow_up_count: due_interventions,
        active_recovery_plan_count: active_recovery_plans.size,
        due_recovery_check_in_count: active_recovery_plans.count { |plan| plan.next_check_in_at <= @now }
      },
      help_filter: help_filter_json,
      help_requests: active_requests.map { |request| HelpRequestSerializer.as_json(request, include_student: true, blocks: blocks) },
      recently_resolved: resolved.map { |request| HelpRequestSerializer.as_json(request, include_student: true, blocks: blocks) },
      students: students,
      interventions: active_interventions.map { |intervention| InterventionSerializer.as_json(intervention, owner_valid: @scoped ? owner_eligibility.fetch(intervention, false) : intervention.owner_valid?) },
      recovery_plans: active_recovery_plans.map { |plan| RecoveryPlanSerializer.as_json(plan, owner_valid: @scoped ? owner_eligibility.fetch(plan, false) : plan.owner_valid?) }
    }
  end

  private

  def help_request_scope = @scoped ? (@context ? @context.scope(HelpRequest) : HelpRequest.none) : HelpRequest.all
  def base_intervention_scope = @scoped ? (@context ? @context.scope(Intervention) : Intervention.none) : Intervention.all
  def base_recovery_plan_scope = @scoped ? (@context ? @context.scope(RecoveryPlan) : RecoveryPlan.none) : RecoveryPlan.all
  def enrollment_scope = @scoped ? Enrollment.for_school(context: @context) : Enrollment.all
  def cohort_scope = @scoped ? (@context ? @context.cohorts : Cohort.none) : Cohort.all
  def lesson_scope = @scoped ? (@context ? @context.scope(Lesson) : Lesson.none) : Lesson.all
  def module_scope = @scoped ? (@context ? @context.scope(CurriculumModule) : CurriculumModule.none) : CurriculumModule.all
  def content_block_scope = @scoped ? (@context ? @context.scope(ContentBlock) : ContentBlock.none) : ContentBlock.all

  def scoped(relation)
    relation = relation.where(cohort_id: @cohort_ids) if @cohort_ids
    relation = relation.where(student_id: @student_id) if @student_id
    lesson_ids = filter_lesson_ids
    return relation unless lesson_ids

    blocks = content_block_scope.where(lesson_id: lesson_ids).select(:id)
    relation.where(context_type: :lesson, context_id: lesson_ids).or(relation.where(context_type: :exercise, context_id: blocks))
  end

  # The lessons the help filter covers, as a subquery, or nil without a filter.
  def filter_lesson_ids
    return lesson_scope.where(id: @lesson_filter).select(:id) if @lesson_filter
    return lesson_scope.where(module_id: @module_filter).select(:id) if @module_filter

    nil
  end

  # The filter's name for the page's chip, only for content on a curriculum one
  # of the scoped cohorts uses; anything else gets no name (it matches nothing
  # the viewer can see either).
  def help_filter_json
    return nil unless @lesson_filter || @module_filter

    curricula = @cohort_ids ? cohort_scope.where(id: @cohort_ids).select(:curriculum_id) : cohort_scope.select(:curriculum_id)
    if @lesson_filter
      lesson = lesson_scope.joins(:curriculum_module).where(modules: { curriculum_id: curricula }).find_by(id: @lesson_filter)
      { type: "lesson", id: @lesson_filter, name: lesson&.title }
    else
      mod = module_scope.where(curriculum_id: curricula).find_by(id: @module_filter)
      { type: "module", id: @module_filter, name: mod&.name }
    end
  end

  def positive_id(value)
    number = Integer(value.to_s, 10, exception: false)
    number if number&.positive?
  end
end
