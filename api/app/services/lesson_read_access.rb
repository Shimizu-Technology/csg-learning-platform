# Can a learner open a lesson? The one rule behind GET /api/v1/lessons/:id,
# shared with anything else that would show a learner a lesson's title or link
# (message sources, L-1.8). Staff can always read lessons.
#
# The learner needs a readable enrollment in a cohort on the lesson's
# curriculum (the given cohort when `cohort_id` is set, otherwise their active
# one), the lesson's module or the lesson itself assigned to that enrollment,
# and the lesson released for them.
#
# `check` takes a loaded lesson. `lookup` takes a lesson id and decides from
# only the columns the rule reads, so a record page can refuse a lesson before
# loading anything it would show (see `lookup`).
class LessonReadAccess
  Result = Data.define(:enrollment, :error) do
    def allowed? = error.nil?
  end

  NOT_ACCESSIBLE = "Cannot access this lesson".freeze
  NOT_UNLOCKED = "Lesson is not unlocked yet".freeze

  # How an allowed enrollment loads for a page that goes on to build from it.
  ENROLLMENT_INCLUDES = [ :module_assignments, { cohort: [ :cohort_module_schedules, :cohort_module_submission_windows ] } ].freeze

  # The columns the rule reads, per table. Titles, names, descriptions and
  # steps are not among them.
  LOOKUP_COLUMNS = {
    lesson: %w[id module_id archived_at published release_day created_at school_id curriculum_id],
    module: %w[id curriculum_id day_offset schedule_days school_id],
    enrollment: %w[id user_id cohort_id status paused_at read_cutoff_at paused_lesson_ids paused_library_cutoff_at starts_on first_opened_at school_id curriculum_id],
    cohort: %w[id course_delivery start_date cohort_type learner_pace_weeks school_id curriculum_id],
    module_assignment: %w[id enrollment_id module_id unlocked unlock_date_override availability_changed_at created_at updated_at school_id curriculum_id],
    lesson_assignment: %w[id enrollment_id lesson_id unlocked unlock_date_override availability_changed_at created_at updated_at school_id curriculum_id],
    schedule: %w[id cohort_id module_id start_date school_id curriculum_id]
  }.freeze

  def self.check(user, lesson, cohort_id: nil, context: SchoolContext.current)
    new(user, lesson, cohort_id: cohort_id, context: context).check
  end

  def self.allowed?(user, lesson, cohort_id: nil, context: SchoolContext.current)
    check(user, lesson, cohort_id: cohort_id, context: context).allowed?
  end

  # `check` for several loaded lessons at once, keyed by lesson id. Same rule,
  # but the learner's readable enrollment loads once per curriculum (with all
  # of its lesson assignments) instead of once per lesson, so a list of
  # lesson links costs a fixed number of queries.
  def self.check_many(user, lessons, cohort_id: nil, context: SchoolContext.current)
    lessons = lessons.uniq
    ActiveRecord::Associations::Preloader.new(records: lessons, associations: :curriculum_module).call
    enrollments = {}
    school_zones = {}
    release_dates_by_cohort = {}
    lessons.to_h { |lesson| [ lesson.id, new(user, lesson, cohort_id: cohort_id, context: context, school_zones: school_zones).check(enrollments: enrollments, release_dates_by_cohort: release_dates_by_cohort) ] }
  end

  # `check` for one loaded lesson and several users, each with their own
  # school context (`contexts`: user id => SchoolContext, all for one school),
  # keyed by user id. The learners' readable enrollments load in one query
  # instead of one per user, so a message broadcast costs the same however
  # many people it reaches. The broadcast can supply its preloaded school.
  def self.check_users(users, lesson, cohort_id: nil, contexts: {}, school: nil)
    school_zones = school ? { school.id => school.time_zone } : {}
    checks = users.to_h { |user| [ user.id, new(user, lesson, cohort_id: cohort_id, context: contexts[user.id], school_zones: school_zones) ] }
    results = checks.transform_values(&:precheck)
    pending = checks.reject { |user_id, _check| results[user_id] }
    return results if pending.empty?

    curriculum_id = lesson.curriculum_module&.curriculum_id
    relation = pending.each_value.first.send(:readable_enrollments, user_ids: pending.keys)
    loaded = CohortLearningDateLookup.join_lesson_release(relation, lesson).select("enrollments.*")
      .includes(*ENROLLMENT_INCLUDES, :lesson_assignments).group_by(&:user_id)
    # Every learner's assignment for this lesson's module shares the one module.
    loaded.each_value.flat_map { |enrollments| enrollments.flat_map(&:module_assignments) }
      .select { |assignment| assignment.module_id == lesson.module_id }
      .each { |assignment| assignment.association(:curriculum_module).target = lesson.curriculum_module }
    pending.each do |user_id, check|
      enrollment = loaded[user_id]&.first
      release_dates_by_cohort = enrollment ? { enrollment.cohort_id => CohortLearningDateLookup.single_lesson_release(lesson, enrollment[:effective_release_date]) } : {}
      results[user_id] = check.check(enrollments: { curriculum_id => enrollment }, release_dates_by_cohort: release_dates_by_cohort)
    end
    results
  end

  # `check_many` for lessons grouped by cohort (cohort id => lessons, a page
  # of message cards spanning several cohorts), keyed [lesson id, cohort id].
  # The learner's enrollments in all those cohorts load in one query instead
  # of one per cohort. Staff and refusals that need no enrollment take none.
  def self.check_cohorts(user, lessons_by_cohort, context: SchoolContext.current)
    school_zones = {}
    checks = lessons_by_cohort.flat_map do |cohort_id, lessons|
      lessons.uniq.map { |lesson| [ [ lesson.id, cohort_id ], new(user, lesson, cohort_id: cohort_id, context: context, school_zones: school_zones) ] }
    end.to_h
    ActiveRecord::Associations::Preloader.new(records: lessons_by_cohort.values.flatten.uniq, associations: :curriculum_module).call
    results = checks.transform_values(&:precheck)
    pending = checks.reject { |key, _check| results[key] }
    return results if pending.empty?

    cohort_ids = pending.keys.map(&:last).uniq
    loaded = pending.each_value.first.send(:cohort_enrollments, cohort_ids)
      .includes(*ENROLLMENT_INCLUDES, :lesson_assignments).group_by(&:cohort_id).transform_values(&:first)
    release_dates_by_cohort = CohortLearningDateLookup.releases_for_cohorts(loaded.values.map(&:cohort))
    pending.each do |(lesson_id, cohort_id), check|
      enrollment = loaded[cohort_id]
      curriculum_id = check.send(:curriculum_id)
      cached = enrollment&.cohort&.curriculum_id == curriculum_id ? enrollment : nil
      results[[ lesson_id, cohort_id ]] = check.check(enrollments: { curriculum_id => cached }, release_dates_by_cohort: release_dates_by_cohort)
    end
    results
  end

  # A learner's access to lesson `lesson_id`, or nil when there is no such
  # lesson (or it has no module). Same rule as `check`, with at most two
  # content queries that read only LOOKUP_COLUMNS: one for the lesson and its module,
  # one for the learner's enrollment with its cohort, this module's schedule
  # and both assignments. A lesson the learner may not open therefore costs
  # one content query more than a missing one and never loads what a page would show.
  #
  # The records in the result are partial and read-only: reload what you show
  # (ENROLLMENT_INCLUDES for the enrollment). For learners only; staff can
  # read every lesson.
  def self.lookup(user, lesson_id, cohort_id: nil, context: SchoolContext.current)
    scoped = SchoolContext.enabled?
    if scoped
      raise ArgumentError, "lookup is for learners" if context&.for_user?(user) && context.staff?
      return nil unless context&.for_user?(user)
    else
      raise ArgumentError, "lookup is for learners" if user&.staff?
    end

    lesson = Lookup.lesson(lesson_id, context: scoped ? context : nil)
    return nil unless lesson

    new(user, lesson, cohort_id: cohort_id, context: context).lookup
  end

  # The rule itself, for a caller that already holds the learner's enrollment
  # and assignments (LearnerProgress): the module is open to them or the lesson
  # is assigned on its own, and the lesson is released for them on `on`.
  def self.readable?(enrollment, lesson, assignment, lesson_assignment, on: nil, zone: nil, release_dates: nil)
    return false if lesson.archived? || lesson.draft?

    unless on
      zone ||= LearningCalendar.time_zone(school_id: enrollment[:school_id])
      on = Time.current.in_time_zone(zone).to_date
    end
    release_dates ||= CohortLearningDateLookup.releases_for_cohort(enrollment.cohort)
    return false unless reachable?(enrollment, lesson, assignment, lesson_assignment, on: on, release_dates: release_dates)

    enrollment.lesson_available_for_read?(lesson, assignment, lesson_assignment, on: on, zone: zone, release_dates: release_dates)
  end

  def self.reachable?(enrollment, lesson, assignment, lesson_assignment, on:, release_dates:)
    return true if lesson_assignment || enrollment.module_reachable_for_read?(assignment, on: on)
    return false unless assignment && assignment.unlock_date_override.nil?

    # A published earlier date can survive a later edit to the nominal start.
    effective = CohortLearningDateLookup.release_date(enrollment.cohort, lesson, dates: release_dates)
    effective.present? && on >= effective
  end

  def initialize(user, lesson, cohort_id: nil, context: SchoolContext.current, school_zones: {})
    @user = user
    @lesson = lesson
    @cohort_id = cohort_id
    @school_zones = school_zones
    @scoped = SchoolContext.enabled?
    @context = context if @scoped && context&.for_user?(user)
  end

  # `enrollments` is check_many's per-curriculum cache; leave it nil for one lesson.
  def check(enrollments: nil, release_dates_by_cohort: nil)
    early = precheck
    return early if early
    return check_with_cached_enrollment(enrollments, release_dates_by_cohort) if enrollments

    enrollment = readable_enrollments.includes(*ENROLLMENT_INCLUDES).first
    return denied unless enrollment

    assignment = enrollment.teaching_assignment_scope(ModuleAssignment, context: @context).find_by(module_id: @lesson.module_id)
    lesson_assignment = enrollment.teaching_assignment_scope(LessonAssignment, context: @context).find_by(lesson_id: @lesson.id)
    decide(enrollment, assignment, lesson_assignment)
  end

  # The result `check` reaches without the learner's enrollment, or nil when
  # it needs one.
  def precheck
    return Result.new(enrollment: nil, error: NOT_ACCESSIBLE) unless @user && @lesson
    if @scoped
      return denied unless @context && owned_lesson?
      return Result.new(enrollment: nil, error: nil) if @context.staff?
    elsif @user.staff?
      return Result.new(enrollment: nil, error: nil)
    end
    denied if @lesson.archived? || @lesson.draft?
  end

  def lookup
    return Result.new(enrollment: nil, error: NOT_ACCESSIBLE) unless @user
    return denied if @scoped && (!@context || !owned_lesson?)
    return denied if @lesson.archived? || @lesson.draft?

    enrollment, assignment, lesson_assignment, release_dates = Lookup.enrollment(readable_enrollments, @lesson, context: @context)
    return denied unless enrollment

    decide(enrollment, assignment, lesson_assignment, release_dates: release_dates)
  end

  private

  def owned_lesson?
    mod = @lesson.curriculum_module
    @context.owns?(@lesson) && @context.owns?(mod) && @lesson.curriculum_id == mod.curriculum_id
  end

  # Assignments are unique per enrollment and module or lesson, so finding
  # them in the loaded lists matches the find_by calls in `check`.
  def check_with_cached_enrollment(enrollments, release_dates_by_cohort)
    curriculum_id = @lesson.curriculum_module&.curriculum_id
    enrollment = enrollments.fetch(curriculum_id) do
      enrollments[curriculum_id] = readable_enrollments.includes(*ENROLLMENT_INCLUDES, :lesson_assignments).first
    end
    return denied unless enrollment

    assignment = enrollment.checked_teaching_assignments(enrollment.module_assignments, context: @context)
      .detect { |record| record.module_id == @lesson.module_id }
    lesson_assignment = enrollment.checked_teaching_assignments(enrollment.lesson_assignments, context: @context)
      .detect { |record| record.lesson_id == @lesson.id }
    release_dates = release_dates_by_cohort.fetch(enrollment.cohort_id) do |id|
      release_dates_by_cohort[id] = CohortLearningDateLookup.releases_for_cohort(enrollment.cohort)
    end
    decide(enrollment, assignment, lesson_assignment, release_dates: release_dates)
  end

  def decide(enrollment, assignment, lesson_assignment, release_dates: nil)
    school_id = enrollment[:school_id]
    zone = @school_zones[school_id] ||= LearningCalendar.time_zone(school_id: school_id)
    today = Time.current.in_time_zone(zone).to_date
    release_dates ||= CohortLearningDateLookup.releases_for_cohort(enrollment.cohort)
    return denied(enrollment) unless self.class.reachable?(enrollment, @lesson, assignment, lesson_assignment, on: today, release_dates: release_dates)
    return Result.new(enrollment: enrollment, error: nil) if self.class.readable?(enrollment, @lesson, assignment, lesson_assignment, on: today, zone: zone, release_dates: release_dates)

    Result.new(enrollment: enrollment, error: NOT_UNLOCKED)
  end

  def denied(enrollment = nil)
    Result.new(enrollment: enrollment, error: NOT_ACCESSIBLE)
  end

  def curriculum_id = @lesson.curriculum_module&.curriculum_id

  # readable_enrollments with `cohort_id` set, for several cohorts at once
  # (check_cohorts), before the curriculum filter: newest first in each cohort.
  def cohort_enrollments(cohort_ids)
    enrollments = @scoped ? @context.enrollments_for(@user).joins(:cohort).where(cohorts: { school_id: @context.school_id }) : @user.enrollments
    enrollments.with_read_access.where(cohort_id: cohort_ids).order(enrolled_at: :desc, id: :desc)
  end

  # Newest first; the caller takes the first. `user_ids` widens it to several
  # learners in this check's school (check_users).
  def readable_enrollments(user_ids: nil)
    curriculum_id = @lesson.curriculum_module&.curriculum_id
    enrollments = if @scoped
      (user_ids ? Enrollment.for_school(context: @context).where(user_id: user_ids) : @context.enrollments_for(@user))
        .joins(:cohort)
        .where(cohorts: { school_id: @context.school_id, curriculum_id: curriculum_id })
    else
      (user_ids ? Enrollment.where(user_id: user_ids) : @user.enrollments)
        .joins(:cohort)
        .where(cohorts: { curriculum_id: curriculum_id })
    end
    enrollments = if @cohort_id.present?
      enrollments.with_read_access.where(cohort_id: @cohort_id)
    else
      enrollments.active
    end
    enrollments.order(enrolled_at: :desc, id: :desc)
  end

  # Builds the partial, read-only records `lookup` decides on, each from one
  # joined row, with their associations already set so the model rules
  # (Lesson#available?, ModuleAssignment#accessible?,
  # Enrollment#lesson_available_for_read?) run without another query.
  # strict_loading turns any association the rules start to need into an
  # error instead of a silent extra query.
  module Lookup
    module_function

    def lesson(lesson_id, context: nil)
      relation = Lesson.joins(:curriculum_module).where(id: lesson_id)
      if context
        relation = relation
          .where(school_id: context.school_id, modules: { school_id: context.school_id })
          .where("lessons.curriculum_id = modules.curriculum_id")
      end
      rows = row(relation, lesson: "lessons", module: "modules")
      return nil unless rows

      mod = build(CurriculumModule, rows[:module])
      lesson = build(Lesson, rows[:lesson])
      lesson.association(:curriculum_module).target = mod
      lesson
    end

    def enrollment(relation, lesson, context: nil)
      if context
        curriculum_id = lesson.curriculum_module.curriculum_id
        relation = relation
          .joins(Enrollment.sanitize_sql_array([
            "LEFT JOIN module_assignments ON module_assignments.enrollment_id = enrollments.id AND module_assignments.module_id = ? AND module_assignments.school_id = ? AND module_assignments.curriculum_id = ?",
            lesson.module_id, context.school_id, curriculum_id
          ]))
          .joins(Enrollment.sanitize_sql_array([
            "LEFT JOIN lesson_assignments ON lesson_assignments.enrollment_id = enrollments.id AND lesson_assignments.lesson_id = ? AND lesson_assignments.school_id = ? AND lesson_assignments.curriculum_id = ?",
            lesson.id, context.school_id, curriculum_id
          ]))
          .joins(Enrollment.sanitize_sql_array([
            "LEFT JOIN cohort_module_schedules ON cohort_module_schedules.cohort_id = cohorts.id AND cohort_module_schedules.module_id = ? AND cohort_module_schedules.school_id = ? AND cohort_module_schedules.curriculum_id = ?",
            lesson.module_id, context.school_id, curriculum_id
          ]))
      else
        relation = relation
          .joins(Enrollment.sanitize_sql_array([ "LEFT JOIN module_assignments ON module_assignments.enrollment_id = enrollments.id AND module_assignments.module_id = ?", lesson.module_id ]))
          .joins(Enrollment.sanitize_sql_array([ "LEFT JOIN lesson_assignments ON lesson_assignments.enrollment_id = enrollments.id AND lesson_assignments.lesson_id = ?", lesson.id ]))
          .joins(Enrollment.sanitize_sql_array([ "LEFT JOIN cohort_module_schedules ON cohort_module_schedules.cohort_id = cohorts.id AND cohort_module_schedules.module_id = ?", lesson.module_id ]))
      end
      relation = CohortLearningDateLookup.join_lesson_release(relation, lesson)
      rows = row(relation, enrollment: "enrollments", cohort: "cohorts", module_assignment: "module_assignments", lesson_assignment: "lesson_assignments", schedule: "cohort_module_schedules")
      return nil unless rows

      mod = lesson.curriculum_module
      cohort = build(Cohort, rows[:cohort])
      enrollment = build(Enrollment, rows[:enrollment])
      enrollment.association(:cohort).target = cohort
      schedule = rows[:schedule]["id"] && build(CohortModuleSchedule, rows[:schedule])
      cohort.association(:cohort_module_schedules).target = schedule ? [ schedule ] : []

      assignment = rows[:module_assignment]["id"] && build(ModuleAssignment, rows[:module_assignment])
      assignment&.association(:enrollment)&.target = enrollment
      assignment&.association(:curriculum_module)&.target = mod
      lesson_assignment = rows[:lesson_assignment]["id"] && build(LessonAssignment, rows[:lesson_assignment])
      lesson_assignment&.association(:enrollment)&.target = enrollment
      lesson_assignment&.association(:lesson)&.target = lesson
      release_dates = CohortLearningDateLookup.single_lesson_release(lesson, rows[:effective_release_date])
      [ enrollment, assignment, lesson_assignment, release_dates ]
    end

    # One row of `relation` with LOOKUP_COLUMNS for each table, split by table.
    def row(relation, tables)
      columns = tables.flat_map do |key, table|
        LOOKUP_COLUMNS.fetch(key).map { |column| "#{table}.#{column} AS #{key}__#{column}" }
      end
      raw = relation.connection.select_one(relation.select(columns).limit(1).arel, "LessonReadAccess")
      return nil unless raw

      tables.keys.index_with { |key| raw.select { |name, _| name.start_with?("#{key}__") }.transform_keys { |name| name.delete_prefix("#{key}__") } }
        .merge(effective_release_date: raw["effective_release_date"])
    end

    def build(model, attributes)
      model.instantiate(attributes).tap do |record|
        record.readonly!
        record.strict_loading!
      end
    end
  end
  private_constant :Lookup
end
