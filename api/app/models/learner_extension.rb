# Extensions live outside plans: choosing a new pace never erases a grant.
class LearnerExtension < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :enrollment, curriculum: true

  belongs_to :enrollment
  belongs_to :lesson, optional: true
  belongs_to :curriculum_module, foreign_key: :module_id, optional: true
  belongs_to :granted_by, class_name: "User"

  validates :reason, :submissions_close_at, :granted_at, presence: true
  validates :scope, inclusion: { in: %w[final lesson module] }
  validates :reason, length: { maximum: 4000 }
  validate :target_in_enrollment
  validate :target_immutable
  validate :deadline_does_not_shorten_window
  validate :final_deadline_is_school_end_of_day
  validate :granter_must_belong_to_school, if: -> { SchoolContext.enabled? && granted_by_id.present? && (will_save_change_to_granted_by_id? || will_save_change_to_granted_at?) }

  # Lesson deletion nullifies the FK while preserving this row and its history.
  # Such a grant has no effective target and must not opt learners into UI.
  # Check the FK only: consumers batch grants without loading every target.
  def effective?
    persisted? && removed_at.nil? && (scope != "lesson" || lesson_id.present?) && (scope != "module" || module_id.present?)
  end

  def target_immutable
    return unless persisted?
    errors.add(:scope, "cannot change the target of an existing grant") if %w[scope lesson_id module_id week_number].any? { |key| will_save_change_to_attribute?(key) }
  end

  def record_change!(actor:, removing: false)
    self.granted_by = actor
    self.granted_at = Time.current
    self.removed_at = removing ? Time.current : nil
    self.revisions = revisions + [ attributes.slice("scope", "lesson_id", "module_id", "week_number", "submissions_close_at", "reason", "granted_by_id", "granted_at", "removed_at").merge("granted_by_name" => actor.full_name) ]
    save!
    move_plan!(actor, removing) if scope == "final" && (removing || saved_change_to_submissions_close_at?)
  end

  def staff_json
    attributes.slice("id", "scope", "lesson_id", "module_id", "week_number", "submissions_close_at", "reason", "granted_by_id", "granted_at", "removed_at", "revisions").merge("granted_by_name" => granted_by.full_name)
  end

  private

  def move_plan!(actor, removing)
    plan = enrollment.learning_plan
    return unless plan&.active? && plan.learner_pace? && plan.target_date
    if removing
      LearnerPace.new(enrollment).regenerate!(actor: actor, reconcile_paused: true)
      return
    end

    target = enrollment.learner_extensions.reload.select(&:effective?).select { |item| item.scope == "final" }.map { |item| LearningCalendar.today(at: item.submissions_close_at, school_id: enrollment.school_id) }.max
    shift = (target - plan.target_date).to_i
    return unless shift.positive?

    plan.milestones = plan.milestones.map do |milestone|
      date = Date.iso8601(milestone.fetch("due_on"))
      date >= LearningCalendar.today(school_id: enrollment.school_id) ? milestone.merge("due_on" => (date + shift).iso8601) : milestone
    end
    plan.target_date = target
    plan.save!
    plan.revisions.create!(author: actor, snapshot: plan.snapshot)
  end

  # Firm final grants are calendar dates, represented as school-local end of day.
  # Lesson and module grants may use an exact cutoff time.
  def final_deadline_is_school_end_of_day
    return unless scope == "final" && submissions_close_at && !removed_at

    return if persisted? && !will_save_change_to_submissions_close_at?

    zone = LearningCalendar.time_zone(school_id: enrollment.school_id)
    local = submissions_close_at.in_time_zone(zone)
    errors.add(:submissions_close_at, "must be end of day (23:59:59) in #{zone} for a final-date grant") unless [ local.hour, local.min, local.sec ] == [ 23, 59, 59 ]
  end

  def deadline_does_not_shorten_window
    return unless enrollment && submissions_close_at && !removed_at
    return if persisted? && !will_save_change_to_submissions_close_at?

    context = SubmissionWindowContext.new(enrollment)
    covered = case scope
    when "final" then [ context.final_lesson ].compact
    when "lesson"
      [ SchoolContext.enabled? ? context.lessons.find { |item| item.id == lesson_id } : lesson ].compact
    when "module" then context.lessons.select { |item| item.module_id == module_id && SubmissionWindowStatus.week_number_for_release_day(item.release_day) == week_number }
    else []
    end
    bounded = covered.filter_map { |item| context.close_at(item, except_id: id) }
    previous = submissions_close_at_in_database if persisted?
    # A module grant can extend its final project while soft lessons remain
    # open. A grant with no finite window cannot add time and is refused.
    if bounded.empty? || bounded.any? { |baseline| submissions_close_at <= baseline } || (previous && submissions_close_at < previous)
      errors.add(:submissions_close_at, "must extend the learner's existing deadline; open windows cannot be extended")
    end
  end

  def target_in_enrollment
    return if removed_at

    case scope
    when "final"
      errors.add(:scope, "cannot have a lesson or module") if lesson_id || module_id || week_number
      errors.add(:scope, "requires personal pace") unless enrollment&.cohort&.personal_pace?
    when "lesson"
      resolved_lesson = resolved_assigned_lesson
      errors.add(:lesson, "must be assigned to this learner") unless resolved_lesson
      errors.add(:scope, "cannot have a module or week") if module_id || week_number
    when "module"
      if SchoolContext.enabled?
        resolved_module = resolved_assigned_module
        assigned = resolved_module.present?
      else
        assigned = enrollment&.module_assignments&.any? { |item| item.module_id == module_id }
        resolved_module = curriculum_module if week_number
      end
      errors.add(:curriculum_module, "must be assigned to this learner") unless assigned
      errors.add(:week_number, "must be within the module") unless week_number && resolved_module && week_number.between?(1, resolved_module.week_count)
      errors.add(:scope, "cannot have a lesson") if lesson_id
    end
  end

  def resolved_assigned_lesson
    return nil unless enrollment && lesson_id
    return nil unless SchoolContext.enabled? || lesson

    assigned = AssignedLearningContent.new(enrollment)
    candidate = assigned.modules.flat_map { |mod| assigned.lessons_for(mod) }.find { |item| item.id == lesson_id }
    return nil unless candidate
    if SchoolContext.enabled?
      return nil unless candidate.school_id == enrollment.school_id && candidate.curriculum_id == enrollment.curriculum_id
    end
    candidate
  end

  def resolved_assigned_module
    return nil unless enrollment && module_id

    assigned_modules = enrollment.module_assignments.where(school_id: enrollment.school_id, curriculum_id: enrollment.curriculum_id)
    CurriculumModule.where(school_id: enrollment.school_id, curriculum_id: enrollment.curriculum_id, id: assigned_modules.select(:module_id))
      .find_by(id: module_id)
  end

  def granter_must_belong_to_school
    resolved_school_id = school_id || enrollment&.school_id
    return if SupportStaffAccess.staff_in_school?(granted_by, school_id: resolved_school_id)

    errors.add(:granted_by, "must be active staff in this school")
  end
end
