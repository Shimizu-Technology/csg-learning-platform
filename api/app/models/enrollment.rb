class Enrollment < ApplicationRecord
  include TeachingSpineOwnership
  teaching_spine_parent :cohort

  has_many :learner_extensions, dependent: :destroy
  has_many :learner_nudges, dependent: :destroy
  has_many :github_repository_bindings, dependent: :destroy
  has_many :github_issue_deliveries, dependent: :destroy
  has_many :submission_grade_suggestions, dependent: :destroy
  class StaleLearningWrite < StandardError
    attr_reader :code

    def initialize(message = nil, code: "learning_state_reset")
      super(message)
      @code = code
    end
  end

  CONTENT_MOVED_MESSAGE = "Your course moved to its own copy while this was saving. Reload, then save again.".freeze

  enum :status, { active: 0, paused: 1, dropped: 2, completed: 3 }
  scope :unexpired, ->(at: Time.current) { where("enrollments.access_expires_at IS NULL OR enrollments.access_expires_at > ?", at) }
  scope :active, ->(at: Time.current) { where(status: statuses.fetch("active")).unexpired(at: at) }
  # Completed program enrollments retain read-only history, within any agreed deadline.
  scope :with_read_access, -> { where(status: %i[active paused completed]).unexpired }

  belongs_to :user
  belongs_to :cohort
  has_many :module_assignments, dependent: :destroy
  has_many :lesson_assignments, dependent: :destroy
  has_many :interventions, dependent: :destroy
  has_many :recovery_plans, dependent: :destroy
  has_one :learning_plan, dependent: :destroy

  # Coarse assignment reachability only; each lesson still passes the frozen
  # library/cutoff check. Writes continue to require active access separately.
  def module_reachable_for_read?(assignment, on: LearningCalendar.today(school_id: self[:school_id]))
    paused? ? assignment.present? : assignment&.accessible?(cohort, on: on)
  end

  def self.for_school(context:)
    return none unless context

    context.scope(self).where(cohort_id: context.cohorts.select(:id))
  end

  # Active and pending learners may appear on a roster. Revoked and paused
  # memberships remain in storage for historical foreign keys.
  def self.roster_for_school(context:)
    return none unless context

    learners = context.memberships.student.where(state: %w[active pending])
    for_school(context: context).where(user_id: User.not_archived.where(id: learners.select(:user_id)).select(:id))
  end

  def teaching_assignment_scope(model, context:)
    return model.where(enrollment_id: id) unless context

    context.scope(model).where(enrollment_id: id, curriculum_id: curriculum_id)
  end

  def checked_teaching_assignments(assignments, context:)
    return assignments unless context

    assignments.select { |assignment| context.owns?(assignment) && assignment.curriculum_id == curriculum_id }
  end

  def teaching_assignment_keys
    self[:school_id] ? { school_id: school_id, curriculum_id: curriculum_id } : {}
  end

  def self.capture_missing_paused_libraries!(scope = all)
    # Older data migrations may edit calendars before the additive columns exist.
    return unless column_names.include?("paused_lesson_ids")

    scope.where(status: :paused, paused_lesson_ids: nil).find_each(&:ensure_paused_library!)
  end

  # Rows paused by an older API during rollout are captured on their first
  # read, or before a schedule edit. No timestamps or release dates are moved.
  def ensure_paused_library!
    return true unless paused? && paused_lesson_ids.nil?
    return true if @capturing_paused_library
    return paused? && (access_expires_at.nil? || access_expires_at > Time.current) if MaintenanceMode.read_only_request?

    current = self.class.find(id)
    current.with_lock do
      if current.paused? && current.paused_lesson_ids.nil?
        current.association(:cohort).reset
        current.snapshot_paused_lessons
        current.update_columns(paused_lesson_ids: current.paused_lesson_ids, paused_library_cutoff_at: current.paused_library_cutoff_at)
      end
    end
    self.paused_lesson_ids = current.paused_lesson_ids
    self.paused_library_cutoff_at = current.paused_library_cutoff_at
    current.paused? && (current.access_expires_at.nil? || current.access_expires_at > Time.current)
  end

  def lesson_available_for_read?(lesson, assignment, lesson_assignment, on: nil, zone: nil, release_dates: nil)
    return false if lesson.archived? || !lesson.published?
    return false unless ensure_paused_library!

    # A paused library is the set readable at pause, independent of later
    # cohort/module/lesson date edits. Authorization and assignment containment
    # remain the caller's responsibility; archived and draft lessons stay hidden.
    if paused? && paused_lesson_ids && paused_library_cutoff_at == (paused_at || read_cutoff_at)
      governing_assignment = assignment && (cohort.self_paced? || lesson_assignment.nil?) ? assignment : lesson_assignment
      return false if governing_assignment && !content_available_for_read?(governing_assignment.created_at, zone: zone)

      return !lesson.archived? && lesson.published? && paused_lesson_ids.include?(lesson.id)
    end
    unless on
      zone ||= LearningCalendar.time_zone(school_id: self[:school_id])
      on = Time.current.in_time_zone(zone).to_date
    end
    return false unless lesson.available?(cohort, assignment, lesson_assignment, on: on, release_dates: release_dates)
    return true unless paused?

    module_governs = assignment && (cohort.self_paced? || lesson_assignment.nil?)
    zone ||= LearningCalendar.time_zone(school_id: self[:school_id])
    unlock_date = lesson.assigned_unlock_date(cohort, assignment, module_governs ? nil : lesson_assignment, zone: zone, release_dates: release_dates)
    module_created_at = assignment.created_at if module_governs
    module_changed_at = (assignment.availability_changed_at || assignment.updated_at) if module_governs
    assignment_changed_at = if lesson_assignment && (!cohort.self_paced? || assignment.nil?)
      lesson_assignment.availability_changed_at || lesson_assignment.updated_at
    end
    content_available_for_read?(lesson.created_at, unlock_date, module_created_at, module_changed_at, assignment_changed_at, zone: zone)
  end

  def pause_date
    paused_at&.in_time_zone(LearningCalendar.time_zone(school_id: school_id))&.to_date if paused?
  end

  def read_cutoff_date(zone: nil)
    (paused_at || read_cutoff_at)&.in_time_zone(zone || LearningCalendar.time_zone(school_id: school_id))&.to_date if paused?
  end

  def content_available_for_read?(*availability_dates, zone: nil)
    return true unless paused?

    zone ||= LearningCalendar.time_zone(school_id: self[:school_id])
    cutoff_date = read_cutoff_date(zone: zone)
    return false unless cutoff_date

    availability_dates.compact.all? { |date| date.in_time_zone(zone).to_date <= cutoff_date }
  end

  def media_available_for_read?(*availability_dates)
    return true unless paused?

    cutoff = paused_at || read_cutoff_at
    return false unless cutoff

    availability_dates.compact.all? do |value|
      if value.instance_of?(Date)
        value <= read_cutoff_date
      else
        value <= cutoff
      end
    end
  end

  def recording_available_for_read?(recording)
    recorded_on = recording.recorded_date&.in_time_zone(LearningCalendar.time_zone(school_id: school_id))&.to_date
    recording.published? && media_available_for_read?(recording.created_at, recording.published_at || recording.updated_at, recorded_on)
  end

  def resource_available_for_read?(resource)
    resource.ready? && media_available_for_read?(resource.created_at, resource.ready_at || resource.updated_at)
  end

  # Class and private-folder files follow the course-file pause cutoff. A file
  # staged before a pause and shared after it is not part of the paused library.
  def file_available_for_read?(cohort_file)
    cohort_file.ready? && cohort_file.shared_at.present? &&
      media_available_for_read?(cohort_file.created_at, cohort_file.ready_at || cohort_file.updated_at, cohort_file.shared_at)
  end

  # The newest version of a file this learner can read: the file itself while
  # its current version is readable, otherwise (paused learners) the newest
  # earlier version published before the pause, or nil.
  def file_version_for_read(cohort_file, context: nil)
    return nil if context && !context.owns?(cohort_file)
    return cohort_file if file_available_for_read?(cohort_file)
    return nil unless paused? && cohort_file.ready? && cohort_file.shared_at.present? &&
      media_available_for_read?(cohort_file.created_at, cohort_file.shared_at)

    versions = cohort_file.versions.select(&:ready?)
    versions = versions.select { |version| context.owns?(version) } if context
    versions.sort_by(&:version_number).reverse.find { |version| file_version_available_for_read?(version) }
  end

  def file_version_available_for_read?(version)
    version.ready? && media_available_for_read?(version.ready_at || version.created_at)
  end

  # The Learn Doc state this learner can read: the current one while it was
  # saved before any pause, otherwise the newest revision saved before the
  # pause, or nil.
  def doc_state_for_read(cohort_file, context: nil)
    return nil if context && !context.owns?(cohort_file)

    state = cohort_file.current_doc_state
    return state if media_available_for_read?(state.updated_at)

    cutoff = file_read_cutoff
    revisions = context ? context.scope(cohort_file.doc_revisions) : cohort_file.doc_revisions
    revision = cutoff && revisions.includes(:edited_by).where(created_at: ..cutoff).order(:revision_number).last
    revision && CohortFile::DocState.new(title: revision.title, content: revision.content, updated_at: revision.created_at,
      updated_by_name: revision.edited_by&.full_name)
  end

  # Records saved after this moment are hidden from a paused learner; nil
  # when nothing is hidden. A pause without a cutoff hides everything new.
  def file_read_cutoff
    return nil unless paused?

    paused_at || read_cutoff_at || Time.zone.at(0)
  end

  def record_pause_date
    self.paused_at = paused? ? Time.current : nil if will_save_change_to_status?
  end

  # Also used once by the additive migration for existing paused enrollments.
  # Read-side projections use the stored array and add no per-lesson queries.
  def snapshot_paused_lessons
    previous_capture = @capturing_paused_library
    @capturing_paused_library = true
    self.paused_lesson_ids = nil
    cohort.cohort_module_schedules.load
    modules = cohort.curriculum.modules.includes(lessons: :curriculum_module)
    assigned_modules = module_assignments.includes(:curriculum_module).index_by(&:module_id)
    assigned_lessons = lesson_assignments.index_by(&:lesson_id)
    self.paused_library_cutoff_at = paused_at || read_cutoff_at
    zone = LearningCalendar.time_zone(school_id: self[:school_id])
    today = Time.current.in_time_zone(zone).to_date
    # An earlier migration also calls this snapshot before the release table exists.
    release_dates = if self.class.schema_cache.data_source_exists?(:cohort_learning_date_adjustments)
      CohortLearningDateLookup.releases_for_cohort(cohort)
    else
      {}
    end
    self.paused_lesson_ids = modules.flat_map(&:lessons).select do |lesson|
      LessonReadAccess.readable?(self, lesson, assigned_modules[lesson.module_id], assigned_lessons[lesson.id], on: today, zone: zone, release_dates: release_dates)
    end.map(&:id).uniq
  ensure
    @capturing_paused_library = previous_capture
  end

  def record_paused_library
    return unless will_save_change_to_status?

    if paused?
      snapshot_paused_lessons
    else
      self.paused_lesson_ids = nil
      self.paused_library_cutoff_at = nil
    end
  end

  def learning_plan_enabled?
    learning_plan&.active? && FeatureSwitches.for(cohort: cohort)["learning_plans"]
  end

  def lesson_required?(lesson)
    learning_plan_enabled? ? learning_plan.required?(lesson) : lesson.required?
  end
  has_many :private_meeting_bookings, dependent: :restrict_with_error
  has_many :progresses, dependent: :nullify
  has_many :submissions, dependent: :nullify
  has_many :certificates
  has_one :active_certificate, -> { active }, class_name: "Certificate"
  has_many :knowledge_check_attempts, dependent: :nullify

  validates :user_id, uniqueness: { scope: :cohort_id }
  validate :starts_on_needs_personal_pace
  attr_accessor :skip_default_guided_access_terms

  before_save :record_paused_library
  before_validation :record_pause_date
  before_validation :snapshot_self_paced_support
  before_create :set_guided_access_terms
  before_create :set_enrolled_at
  before_create :set_invited_at
  after_create :assign_alumni_curriculum_modules, if: :active_alumni_enrollment?
  after_update :assign_alumni_curriculum_modules, if: :reactivated_alumni_enrollment?
  after_update :record_attendance_status_change, if: :saved_change_to_status?
  # Every way a learner starts or comes back (an admin, a bulk import, a
  # purchase, a restart or a reactivation) gets the class items marked
  # auto-copy in their own folder, after the enrollment commits so storage
  # copies never run inside its transaction. Never undoes the enrollment.
  after_commit :copy_auto_copy_files, on: %i[create update], if: :auto_copy_due?

  # Only a restart advances this token; unrelated access edits do not stale it.
  def restart_version
    learning_state_reset_at&.iso8601(6)
  end

  # A write that can complete the course passes prelock_completion_actors: the
  # grader's id, or [] for the learner's own work. The block receives whether
  # the Users (learner and actors) and the Cohort were locked FOR SHARE first,
  # in canonical order before this row; pass it to CourseCompletion.evaluate!
  # as prelocked:, which records a certificate trigger only after that prelock.
  # A grader is always prelocked (a certificate references them). The learner's
  # own work is prelocked only when its school captures cohort email triggers
  # and the cohort issues certificates, so other schools' frequent learner
  # writes (such as video progress) take no new locks.
  #
  # Both are FOR SHARE, not FOR KEY SHARE: a deletion request locks the user
  # FOR NO KEY UPDATE (DataDeletionRequest#apply_calendar_revocation), which
  # KEY SHARE would not wait for, and the trigger's capture_seq must be taken
  # inside the cohort approval fence (ScheduleApprover's FOR NO KEY UPDATE), as
  # in with_first_open_locks.
  def with_learning_write_guard(request_started_at:, prelock_completion_actors: nil)
    prelock = !prelock_completion_actors.nil? &&
      (prelock_completion_actors.any? || CourseCompletion.certificate_trigger_possible?(self))
    self.class.transaction do
      if prelock
        User.where(id: [ user_id, *prelock_completion_actors ].compact.uniq).order(:id).lock("FOR SHARE").load # L4
        Cohort.where(id: cohort_id).lock("FOR SHARE").load # L6
      end
      lock! # L6b, in this same transaction so a block's ActiveRecord::Rollback rolls back everything
      stale = stale_learning_write(request_started_at: request_started_at)
      raise stale if stale

      yield prelock
    end
  end

  # Why a write from a request that started at `request_started_at` must not
  # land, or nil. Callers hold this row's lock (with_learning_write_guard, or
  # a batch that locked its enrollments in id order).
  def stale_learning_write(request_started_at:)
    # PostgreSQL stores timestamp(6) (microseconds) by truncating sub-microsecond
    # nanoseconds. Compare at microsecond precision so a request started in the
    # same microsecond as a reset or copy can't slip past <= on nanosecond clocks.
    started_at = request_started_at.to_time.floor(6)
    if learning_state_reset_at.present? && started_at <= learning_state_reset_at.to_time.floor(6)
      return StaleLearningWrite.new("Your class progress was restarted while this request was in flight. Reload before saving again.")
    end
    # A cohort copy (CurriculumCopyForCohort) moved this learner's lessons
    # to new ids while the request was in flight, so ids it read may be the
    # shared curriculum's. Nothing is lost: reload and save again.
    if content_moved_at.present? && started_at <= content_moved_at.to_time.floor(6)
      StaleLearningWrite.new(CONTENT_MOVED_MESSAGE, code: "content_moved")
    end
  end

  def active?
    super && (access_expires_at.nil? || access_expires_at > Time.current)
  end

  def instructor_support_active?
    return false unless active?
    return support_expires_at.present? && support_expires_at > Time.current if cohort.self_paced?

    support_expires_at.nil? || support_expires_at > Time.current
  end

  def guided_help_available?
    !cohort.self_paced? && instructor_support_active?
  end

  # The day this learner's own course starts in a personal-pace cohort (W9.1):
  # a date staff set, otherwise the cohort start or the learner's first open,
  # whichever is later, so a late joiner starts when they arrive. Nil when the
  # cohort has no personal pace. Pass `in_cohort` when the caller holds it.
  def personal_start_on(in_cohort = cohort)
    return nil unless in_cohort.personal_pace?

    starts_on || [ in_cohort.start_date, first_opened_at&.in_time_zone(LearningCalendar.time_zone(school_id: in_cohort.school_id))&.to_date ].compact.max
  end

  def support_end_from(opened_at, course = cohort)
    [ opened_at + (self_paced_support_weeks || course.self_paced_support_weeks).weeks, access_expires_at ].compact.min
  end

  def record_first_course_open!
    return record_personal_first_open! if cohort.personal_release?
    return unless cohort.self_paced?
    return if !active? || (first_opened_at.present? && self_paced_support_weeks.present?)

    with_first_open_locks do |locked_user, locked_cohort|
      return unless locked_cohort.self_paced? && active?

      update!(self_paced_support_weeks: locked_cohort.self_paced_support_weeks) if self_paced_support_weeks.nil?
      return if first_opened_at.present?

      opened_at = Time.current
      update!(first_opened_at: opened_at, support_expires_at: support_end_from(opened_at, locked_cohort))
      record_first_course_open_trigger!(cohort: locked_cohort, user: locked_user, occurred_at: opened_at)
      follow_first_open!
    end
  end

  # Guided personal-pace cohorts only need the date (support terms stay the
  # cohort's).
  #
  # The date and any re-plan it causes commit together under the row lock, so
  # a failed re-plan leaves the course unopened and the next open tries again.
  def record_personal_first_open!
    return if first_opened_at.present? || !active?

    with_first_open_locks do |locked_user, locked_cohort|
      return if first_opened_at.present? || !active?

      opened_at = Time.current
      update_columns(first_opened_at: opened_at, updated_at: opened_at)
      record_first_course_open_trigger!(cohort: locked_cohort, user: locked_user, occurred_at: opened_at)
      follow_first_open!
    end
  end

  # A pace chosen before the first open (by staff) was planned from the cohort
  # start. When the first open moves the start later, in any personal-pace
  # cohort, the plan moves with it. A start staff set is left alone; staff
  # module dates are still honored by the re-plan. Call inside this row's lock,
  # right after first_opened_at is set.
  def follow_first_open!
    return unless cohort.personal_pace? && starts_on.nil?
    return unless first_opened_at.in_time_zone(LearningCalendar.time_zone(school_id: school_id)).to_date > cohort.start_date
    return unless LearningPlan.where(enrollment_id: id, active: true, source: "learner_pace").exists?

    LearnerPace.new(self).regenerate!(actor: user)
  end

  def ensure_alumni_curriculum_modules!(context: SchoolContext.current)
    return unless active? && cohort.alumni?
    if SchoolContext.enabled?
      return unless context&.owns?(self) && cohort.roster(context: context).exists?(id)
    end

    cohort.teaching_modules(context: context).find_each do |curriculum_module|
      assignment = module_assignments.find_or_initialize_by(curriculum_module: curriculum_module)
      next if context && assignment.persisted? && !context.owns?(assignment)

      assignment.unlocked = true
      assignment.unlock_date_override = nil
      assignment.save!
    end
  end

  def assign_cohort_content_defaults!(context: SchoolContext.current)
    cohort.with_lock do
      cohort.initialize_content_defaults!(context: context)
      cohort.teaching_modules(context: context).each do |mod|
        defaults = cohort.content_defaults[mod.id.to_s]
        next unless defaults && defaults["assigned"]

        module_assignments.find_or_create_by!(curriculum_module: mod) do |assignment|
          assignment.unlocked = defaults["unlocked"]
          assignment.unlock_date_override = defaults["unlock_date_override"]
        end
      end
    end
  end

  def mark_joined!
    update_column(:joined_at, Time.current) if joined_at.nil?
  end

  # Recalculates guided access and support cutoffs for in-app checkout
  # fulfillment (new enrollment or reactivation of a dropped/expired learner).
  # Uses snapshotted purchase terms when provided so mid-checkout admin edits
  # never alter a paid order. Fixed dates win when set; otherwise relative terms
  # anchor at the latest of starts_on, cohort start, and fulfillment day (updating
  # an expired past starts_on when personal pace is enabled) so repurchasing
  # learners always receive usable access. Preserves first_opened_at and graded
  # submissions.
  def apply_guided_purchase_terms(access_months: nil, support_weeks: nil, terms: nil, at: Time.current)
    sold = terms || {}
    return unless sold[:course_delivery] == "guided" || (sold.empty? && cohort.guided?)

    today = LearningCalendar.today(at: at, school_id: cohort.school_id)
    anchor = [ starts_on, cohort.start_date, today ].compact.max

    fixed_access_ends_at = sold[:guided_access_ends_at] || guided_date_boundary(sold.key?(:guided_access_ends_on) ? sold[:guided_access_ends_on] : cohort.guided_access_ends_on)
    effective_access_months = if fixed_access_ends_at
      nil
    elsif sold.key?(:guided_access_months)
      sold[:guided_access_months] || access_months
    else
      access_months || cohort.guided_access_months
    end

    fixed_support_ends_at = sold[:guided_support_ends_at] || guided_date_boundary(sold.key?(:guided_support_ends_on) ? sold[:guided_support_ends_on] : cohort.guided_support_ends_on)
    effective_support_weeks = if fixed_support_ends_at
      nil
    elsif sold.key?(:guided_support_weeks)
      sold[:guided_support_weeks] || support_weeks
    else
      support_weeks || cohort.guided_support_weeks
    end

    if (effective_access_months || effective_support_weeks) && starts_on.present? && starts_on < anchor && cohort.personal_pace?
      self.starts_on = anchor
    end

    self.access_expires_at = fixed_access_ends_at || (effective_access_months ? guided_date_boundary(anchor + effective_access_months.months) : nil)

    support_end = fixed_support_ends_at
    if !support_end && effective_support_weeks
      support_end = [ guided_date_boundary(anchor + effective_support_weeks.weeks), access_expires_at ].compact.min
    end
    self.support_expires_at = support_end
    self.skip_default_guided_access_terms = true
  end

  private

  def with_first_open_locks
    self.class.transaction do
      locked_user = User.lock("FOR SHARE").find(user_id) # L4
      locked_cohort = Cohort.lock("FOR SHARE").find(cohort_id) # L6
      lock!("FOR NO KEY UPDATE") # L6b
      yield locked_user, locked_cohort
    end
  end

  def record_first_course_open_trigger!(cohort:, user:, occurred_at:)
    return unless CohortEmails::TriggerRecorder.capture_enabled?(cohort.school_id)

    CohortEmails::TriggerRecorder.record_first_course_open!(
      enrollment: self, cohort:, user:, clock: -> { occurred_at }
    )
  end

  def starts_on_needs_personal_pace
    return unless will_save_change_to_starts_on? && starts_on.present?

    errors.add(:starts_on, "can only be set in a course with personal pace on") unless cohort&.personal_pace?
  end

  # Snapshot agreed terms for new guided enrollments. Editing cohort defaults
  # never shortens or extends an existing student's purchase automatically.
  def snapshot_self_paced_support
    self.self_paced_support_weeks ||= cohort.self_paced_support_weeks if cohort.self_paced?
  end

  def set_guided_access_terms
    return if skip_default_guided_access_terms || !cohort.guided?

    anchor = personal_start_on || cohort.start_date || LearningCalendar.today(school_id: cohort.school_id)
    access_end = cohort.guided_access_ends_on
    access_end ||= anchor + cohort.guided_access_months.months if cohort.guided_access_months
    self.access_expires_at ||= guided_date_boundary(access_end)

    support_end = guided_date_boundary(cohort.guided_support_ends_on)
    if !support_end && cohort.guided_support_weeks
      support_end = [ guided_date_boundary(anchor + cohort.guided_support_weeks.weeks), access_expires_at ].compact.min
    end
    self.support_expires_at ||= support_end
  end

  def guided_date_boundary(date)
    (date + 1).in_time_zone(LearningCalendar.time_zone(school_id: cohort.school_id)) if date
  end

  def record_attendance_status_change
    return unless school_id

    SchoolAuditLedger.record!(school_id: school_id, action: "attendance.enrollment_status_changed",
      subject_type: "Enrollment", subject_id: id, changeset: { "status" => saved_change_to_status },
      details: { "cohort" => cohort_id })
  end

  def set_enrolled_at
    self.enrolled_at ||= Time.current
  end

  def set_invited_at
    self.invited_at ||= Time.current
  end

  def active_alumni_enrollment?
    active? && cohort.alumni?
  end

  def reactivated_alumni_enrollment?
    saved_change_to_status? && active_alumni_enrollment?
  end

  def assign_alumni_curriculum_modules
    ensure_alumni_curriculum_modules!
  end

  # A new active enrollment, or one made active again (or given more time).
  def auto_copy_due?
    active? && (previously_new_record? || saved_change_to_status? || saved_change_to_access_expires_at?)
  end

  def copy_auto_copy_files
    return if SchoolContext.enabled? && self[:school_id] != School::CSG_ID

    CohortFileCopy.auto_copy_for_enrollment(self)
  end
end
