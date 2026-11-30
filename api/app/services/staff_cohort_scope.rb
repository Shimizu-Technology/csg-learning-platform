# Which cohorts on a curriculum a staff member may see by name and in counts
# (L-3.2 privacy rule).
#
# - Admins see every cohort.
# - Instructors see the cohorts they teach. Other cohorts sharing the
#   curriculum are only a number (`other_count`), never named, and their
#   learners' work is never counted.
#
# `enrollment_ids` is nil when nothing is hidden (admins, and instructors who
# teach every cohort on the curriculum), so callers count everything as before
# (including legacy rows without an enrollment). Otherwise it is a subquery of
# the visible cohorts' enrollments to filter work by.
#
# At most two queries per curriculum, none repeated: memoized per instance.
class StaffCohortScope
  # `taught_cohort_ids` lets a caller that has just reloaded the viewer's
  # assignments (under a row lock, say) pass them in instead of a new query.
  def initialize(viewer, taught_cohort_ids: nil, context: SchoolContext.current)
    @viewer = viewer
    @scoped = SchoolContext.enabled?
    @context = context if @scoped && context&.for_user?(viewer)
    @by_curriculum = {}
    instructor = @scoped ? @context&.instructor? : viewer&.instructor? && !viewer.archived?
    @taught_cohort_ids = taught_cohort_ids.to_a if taught_cohort_ids && instructor
  end

  def admin?
    return @context&.admin? == true if @scoped

    @viewer&.admin? && !@viewer.archived?
  end

  # A relation for staff workspaces spanning more than one curriculum.
  # The same taught ids as split/visible?, loaded once for the whole payload.
  def visible_cohorts
    admin? ? cohorts : cohorts.where(id: taught_cohort_ids)
  end

  # Cohort ids on the curriculum, split into [visible, hidden].
  def split(curriculum_id)
    @by_curriculum[curriculum_id] ||= begin
      all = cohorts.where(curriculum_id: curriculum_id).order(:start_date, :id).pluck(:id)
      visible = admin? ? all : all & taught_cohort_ids
      [ visible, all - visible ]
    end
  end

  def visible_ids(curriculum_id) = split(curriculum_id).first
  def other_count(curriculum_id) = split(curriculum_id).last.size
  def visible?(cohort_id)
    return visible_cohorts.exists?(id: cohort_id) if @scoped

    admin? || taught_cohort_ids.include?(cohort_id)
  end

  # Enrollment filter for counting work on this curriculum, or nil for "count everything".
  def enrollment_ids(curriculum_id)
    return nil if !@scoped && other_count(curriculum_id).zero?

    enrollments = @scoped ? Enrollment.for_school(context: @context) : Enrollment.all
    enrollments.where(cohort_id: visible_ids(curriculum_id)).select(:id)
  end

  private

  def cohorts
    return Cohort.all unless @scoped

    @context ? @context.cohorts : Cohort.none
  end

  def taught_cohort_ids
    if @scoped
      return @taught_cohort_ids ||= @context&.instructor? ? @context.assignments_for(@viewer).pluck(:cohort_id) : []
    end

    @taught_cohort_ids ||= @viewer&.instructor? && !@viewer.archived? ? @viewer.cohort_instructor_assignments.pluck(:cohort_id) : []
  end
end
