class Cohort < ApplicationRecord
  include LegacyCsgOwned

  has_many :github_app_installations, dependent: :destroy
  before_update :preserve_missing_paused_libraries
  after_update do
    if self[:school_id] && saved_change_to_settings? && settings&.dig("features", "recordings") == false
      RecordingShare.revoke_all!(school_id, recordings.select(:id))
    end
  end

  def preserve_missing_paused_libraries
    return unless will_save_change_to_start_date? || will_save_change_to_learner_pace_weeks?

    Enrollment.capture_missing_paused_libraries!(enrollments)
  end

  has_many :feature_switch_changes, dependent: :nullify
  has_many :ai_dispatch_claims, dependent: :nullify
  has_many :ai_audit_events, dependent: :nullify
  has_many :ai_grading_exercise_configs, foreign_key: :pilot_cohort_id
  has_many :ai_grading_suggestions
  has_many :ai_grading_decision_events
  has_one :study_helper_test_cohort, dependent: :delete
  CSG_ALUMNI_GITHUB_ORGANIZATION = "Code-School-of-Guam-Alumni".freeze
  # A staff save that named one of this cohort's modules (or lessons) refused
  # because "Make a copy for this cohort" moved the cohort to its own copy
  # while the save waited (ApplicationController#lock_cohort_for_module_write!).
  CONTENT_MOVED_MESSAGE = "This cohort moved to its own copy of the curriculum while this was saving. Reload, then save again.".freeze
  RETAINED_HISTORY_MESSAGE = "This cohort has email or learning-date history. Archive the cohort to keep its history.".freeze
  RETAINED_HISTORY_CONSTRAINTS = %w[
    fk_cohort_email_sched_rev_cohort_school
    fk_cohort_email_triggers_cohort_school
    fk_cohort_email_occurrences_cohort_school
    fk_cohort_email_occurrences_template_school
    fk_learning_skip_dates_cohort_school
    fk_cohort_learning_date_adjustments_cohort_school
  ].freeze
  private_constant :RETAINED_HISTORY_MESSAGE, :RETAINED_HISTORY_CONSTRAINTS

  enum :cohort_type, { bootcamp: 0, workshop: 1, alumni: 2, custom: 3 }
  enum :status, { upcoming: 0, active: 1, completed: 2, archived: 3 }

  # Stored upcoming cohorts become active by the school calendar, without writes.
  scope :active, ->(school_id: nil, on: LearningCalendar.today(school_id: school_id)) {
    where(status: :active).or(where(status: :upcoming).where("start_date <= ?", on))
  }

  def active?(on: nil)
    super() || (upcoming? && start_date.present? && start_date <= (on || LearningCalendar.today(school_id: self[:school_id])))
  end

  def effective_status
    active? ? "active" : status
  end

  def status=(value)
    @explicit_status = true
    super
  end

  attr_readonly :school_id

  belongs_to :curriculum
  belongs_to :class_template, optional: true
  belongs_to :support_instructor, class_name: "User", optional: true
  has_many :enrollments, dependent: :destroy
  has_many :users, through: :enrollments
  has_many :cohort_instructor_assignments, dependent: :destroy
  has_many :instructors, through: :cohort_instructor_assignments, source: :user
  has_many :recordings, dependent: :destroy
  # Each file removes its stored objects after the deletion commits.
  has_many :cohort_files, dependent: :destroy
  has_many :announcements, dependent: :destroy
  has_one :workspace, dependent: :destroy
  has_many :channels, dependent: :destroy
  has_many :direct_conversations, dependent: :destroy
  has_many :cohort_module_schedules, dependent: :destroy
  has_many :cohort_module_submission_windows, dependent: :destroy
  has_many :learning_skip_dates
  has_many :cohort_learning_date_adjustments
  has_many :office_hours, dependent: :destroy
  has_many :cohort_setup_session_drafts # Removed by the cohort foreign key.
  has_one :private_meeting_config, dependent: :restrict_with_error
  has_many :private_meeting_bookings, dependent: :restrict_with_error
  has_many :help_requests, dependent: :destroy
  # Bookkeeping for "Make a copy for this cohort"; the database cascades both.
  has_many :curriculum_copies, dependent: :delete_all
  has_many :content_redirects, dependent: :delete_all
  belongs_to :checkout_test_student, class_name: "User", optional: true
  has_many :course_purchases, dependent: :restrict_with_error

  around_save :lock_curriculum_for_availability
  # Lesson-editing grant and revoke records (ActivityEvent::CONTENT_TYPES) are
  # staff audit rows, kept after the cohort goes: the delete detaches them
  # instead of being blocked by their cohort reference.
  before_destroy :detach_content_audit_events
  before_destroy :purge_ai_grading_for_deleted_cohort
  before_destroy :purge_study_helper_for_deleted_cohort
  # Locks the cohort before its enrollments and files go, FOR NO KEY UPDATE:
  # - it conflicts with FOR SHARE, so a class-file import (CohortFileImport,
  #   which holds the cohort FOR SHARE while it inserts) either finishes
  #   first, and its row is destroyed with the rest, or sees the cohort gone;
  # - it does not conflict with FOR KEY SHARE, the lock every cohort_files
  #   insert takes on the cohort for its foreign key. A learner write or copy
  #   holding an enrollment (Enrollment before CohortFile) can still insert
  #   and commit, and the destroy, waiting on that enrollment, then removes
  #   the new row too. FOR UPDATE here would deadlock with it.
  before_destroy :lock_and_check_deletion_history, prepend: true

  def deletion_history?
    return false unless persisted?

    scope = { school_id: school_id, cohort_id: id }
    self.class.uncached do
      [
        CohortEmailScheduleRevision, CohortEmailTriggerEvent, CohortEmailOccurrence,
        LearningSkipDate, CohortLearningDateAdjustment
      ].any? { |model| model.exists?(scope) } ||
        CohortEmailOccurrence.exists?(school_id: school_id, template_version_id: CohortEmailTemplateVersion.where(scope).select(:id))
    end
  end

  def destroy
    errors.delete(:base, :retained_history)
    # A concurrent insert can take a foreign key lock after the history check.
    # Roll back dependent cleanup before turning that specific conflict into a refusal.
    self.class.transaction(requires_new: true) do
      result = super
      raise ActiveRecord::Rollback unless result

      result
    end || false
  rescue ActiveRecord::InvalidForeignKey => error
    constraint = error.cause.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) if error.cause.is_a?(PG::ForeignKeyViolation)
    raise unless RETAINED_HISTORY_CONSTRAINTS.include?(constraint)

    # Dependent callbacks may have emptied association caches before the rollback.
    self.class.reflect_on_all_associations.each do |reflection|
      association(reflection.name).reset if association_cached?(reflection.name)
    end
    errors.add(:base, :retained_history, message: RETAINED_HISTORY_MESSAGE)
    false
  end

  validates :name, presence: true
  validates :start_date, presence: true
  validates :self_paced_access_months, :self_paced_support_weeks, numericality: { only_integer: true, greater_than: 0 }
  validates :guided_access_months, numericality: { only_integer: true, in: 1..120 }, allow_nil: true
  validates :guided_support_weeks, numericality: { only_integer: true, in: 1..104 }, allow_nil: true
  validates :review_sla_business_days, numericality: { only_integer: true, in: 1..30 }, allow_nil: true
  validates :seat_limit, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :course_delivery, inclusion: { in: %w[program guided self_paced] }
  before_validation :normalize_learner_pace_weeks
  validate :validate_quiet_window, if: :will_save_change_to_settings?
  validate :learner_pace_weeks_are_valid
  after_create { @explicit_status = false }
  after_save { @explicit_status = false }
  validate :upcoming_requires_future_start, on: :update

  def upcoming_requires_future_start
    if @explicit_status && upcoming? && start_date && start_date <= LearningCalendar.today(school_id: self[:school_id])
      errors.add(:status, "Move the start date to hold this cohort. To take it off sale, turn off checkout.")
    end
  end

  # Set only by CurriculumCopyForCohort#move_cohort!, to the curriculum the
  # cohort is leaving: "Make a copy for this cohort" is the one sanctioned way
  # to change an enrolled cohort's curriculum (its learner data moves with
  # it), and the copy remaps content_defaults itself. Not a permitted param.
  attr_accessor :moving_to_copy_of

  validate :curriculum_belongs_to_school
  validate :curriculum_change_allowed
  validate :study_helper_opt_in_kept_for_new_curriculum
  validate :ai_grading_opt_in_kept_for_new_curriculum
  before_save :reset_content_defaults_for_curriculum
  validate :guided_access_dates_are_valid
  validate :checkout_delivery_allowed
  validate :seat_limit_requires_checkout_delivery
  validate :unlisted_requires_checkout_delivery
  validate :no_pending_checkouts_on_non_checkout_delivery, on: :update
  validate :support_instructor_is_staff
  validates :public_price_cents, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :stripe_price_id, format: { with: /\Aprice_[a-zA-Z0-9_]+\z/ }, allow_blank: true
  before_update :clear_offering_price_verification, if: -> { will_save_change_to_stripe_price_id? || will_save_change_to_public_price_cents? }
  validates :github_organization_name, format: { with: /\A[a-z\d](?:[a-z\d-]{0,37}[a-z\d])?\z/i }, allow_blank: true

  before_save :record_class_resource_availability, if: :will_save_change_to_settings?

  before_validation :default_status_by_start_date, on: :create
  validates :public_image_url, format: { with: /\Ahttps:\/\/[^\s]+\z/ }, allow_blank: true

  before_save :assign_public_slug
  validates :public_slug, uniqueness: true, format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/ }, allow_nil: true
  validate :public_slug_is_stable
  validates :review_offer, inclusion: { in: %w[project check_card none] }, allow_nil: true, if: -> { has_attribute?(:review_offer) }
  validates :public_duration, :review_response_time, length: { maximum: 200 }
  before_validation :sync_purchase_terms
  validates :purchase_terms_text, length: { maximum: PurchaseTermsAcceptance::MAX_TEXT_LENGTH }, allow_nil: true,
    if: -> { has_attribute?(:purchase_terms_text) }

  def course_review(setting: nil)
    offer = self[:review_offer]
    target = case offer
    when nil then effective_review_response_time(setting: setting)
    when "project", "check_card" then review_response_time.presence
    end
    { review_offer: offer, instructor_response_target: target }
  end

  # Installed clients display the original string field directly.
  def learner_review(setting: nil)
    review = course_review(setting: setting)
    return { review_response_time: review[:instructor_response_target] } unless review[:review_offer]

    review.merge(review_response_time: review[:instructor_response_target].to_s)
  end

  def effective_review_response_time(setting: nil)
    review_response_time.presence ||
      (setting || SchoolSetting.for_school_id(self[:school_id]))&.review_response_time ||
      SchoolSetting.column_defaults.fetch("review_response_time")
  end

  # These names remain available for course collection/actions as routes grow.
  RESERVED_PUBLIC_SLUGS = %w[new edit checkout return canceled success status].freeze
  validates :public_slug, exclusion: { in: RESERVED_PUBLIC_SLUGS }, allow_nil: true

  # parameterize keeps underscores, which the slug format rejects.
  def self.public_slug_base(title)
    title.to_s.parameterize.tr("_", "-").squeeze("-").delete_prefix("-").delete_suffix("-")
  end

  def assign_public_slug
    return unless public_slug.nil? && public_title.present?

    # One allocation lock also covers a title that equals another title's suffix.
    self.class.connection.execute("SELECT pg_advisory_xact_lock(hashtext('public-course-slug'))")
    stored_slug = self.class.uncached { self.class.where(id: id).pick(:public_slug) } if persisted?
    if stored_slug.present?
      self.public_slug = stored_slug
      return
    end

    base = self.class.public_slug_base(public_title)
    if base.blank? || RESERVED_PUBLIC_SLUGS.include?(base)
      self.id ||= self.class.connection.select_value("SELECT nextval(#{self.class.connection.quote(self.class.sequence_name)})")
      base = "course-#{id}"
    end
    candidate = base
    suffix = 1
    while self.class.exists?(public_slug: candidate)
      suffix += 1
      candidate = "#{base}-#{suffix}"
    end
    self.public_slug = candidate
  end

  def public_slug_is_stable
    errors.add(:public_slug, "cannot change") if persisted? && public_slug_in_database.present? && will_save_change_to_public_slug?
  end

  def checkout_provider_available?(context)
    !context || (context.csg? && context.admin? && context.owns?(self) && purchase_terms_required?)
  end

  def checkout_open_to?(user)
    public_checkout_enabled? && active? && (!checkout_test_student_id || checkout_test_student_id == user&.id)
  end

  def setup_readiness(context: nil)
    offering_readiness(context: context).merge(
      catalog_copy: public_title.present? && public_description.present? && public_image_url.present?,
      school_checkout_enabled: checkout_provider_available?(context) && CourseCheckout.enabled?
    )
  end

  def default_status_by_start_date
    self.status = start_date && start_date > LearningCalendar.today(school_id: self[:school_id]) ? :upcoming : :active unless @explicit_status
  end

  before_validation :normalize_github_organization_name
  before_validation :default_alumni_github_organization, on: :create
  # Before initialize_content_defaults!, whose save replaces saved_changes.
  after_create { SchoolAuditLedger.cohort_updated(self) }
  after_create :initialize_content_defaults!
  after_create :provision_workspace
  after_update :complete_alumni_enrollments, if: :became_alumni?
  # Cohort feature-switch and review-time overrides go to the school audit
  # ledger (W5-AUDIT), including those set when the cohort is created.
  after_update { SchoolAuditLedger.cohort_updated(self) }
  after_update :realign_personal_pace_plans, if: -> { saved_change_to_start_date? && personal_pace? }
  # Who saved this cohort, for revisions written by its callbacks (set by the controller).
  attr_accessor :edited_by

  def class_resources_for_read(enrollment = nil)
    Array((settings || {})["class_resources"]).select { |resource| content_link_available_for_read?(resource, enrollment) }
  end

  def content_link_available_for_read?(resource, enrollment, date_key: nil)
    return true unless enrollment&.paused?

    available_at = Time.iso8601(resource["available_at"]) if resource["available_at"].present?
    recorded_on = Date.iso8601(resource[date_key]) if date_key && resource[date_key].present?
    enrollment.media_available_for_read?(available_at || updated_at, recorded_on)
  rescue ArgumentError
    false
  end

  def record_class_resource_availability
    %w[class_resources recordings].each do |key|
      next unless settings&.key?(key)

      previous = Array((settings_in_database || {})[key]).index_by { |resource| resource["url"] }
      self.settings = settings.merge(key => Array(settings[key]).map do |resource|
        resource = resource.stringify_keys
        old = previous[resource["url"]]
        available_at = old ? old["available_at"].presence || updated_at&.iso8601 : Time.current.iso8601
        resource.merge("available_at" => available_at || Time.current.iso8601)
      end)
    end
  end

  # A complete snapshot makes an empty selection durable, including when no
  # learners are enrolled. New library modules are opt-in for existing cohorts.
  def initialize_content_defaults!(context: SchoolContext.current)
    return if content_defaults.present? || content_defaults == {}

    update!(content_defaults: teaching_modules(context: context).to_h { |mod| [ mod.id.to_s, { assigned: true, unlocked: false, unlock_date_override: nil } ] })
  end

  def teaching_schedules(context:)
    teaching_rows(cohort_module_schedules, context)
  end

  def module_schedule_for(curriculum_module, context: SchoolContext.current)
    schedules = teaching_schedules(context: context)
    if schedules.is_a?(Array) || schedules.loaded?
      schedules.find { |schedule| schedule.module_id == curriculum_module.id }
    else
      schedules.find_by(module_id: curriculum_module.id)
    end
  end

  CHECKOUT_DELIVERIES = %w[self_paced guided].freeze

  def self_paced?
    course_delivery == "self_paced"
  end

  def guided?
    course_delivery == "guided"
  end

  def checkout_eligible_delivery?
    CHECKOUT_DELIVERIES.include?(course_delivery) && !alumni?
  end

  def optional_guided_check_ins?
    guided? && (guided_access_months.present? || guided_support_weeks.present? || review_sla_business_days.present?)
  end

  # W9.1 personal pace (AS-1, AS-2). A guided or self-paced cohort can offer
  # learners a choice of pace (`learner_pace_weeks`, for example [3, 4, 6]).
  # NULL is off, and every cohort starts off, so program cohorts, the alumni
  # library and any cohort that doesn't opt in compute exactly as before.
  # With it on, each enrollment has its own start (Enrollment#personal_start_on),
  # milestones come from the chosen pace (LearnerPace), and "behind" is measured
  # against them (LearnerProgress#pace).
  PACE_WEEK_RANGE = (1..26)
  MAX_PACE_OPTIONS = 4

  def personal_pace?
    learner_pace_weeks.present? && (guided? || self_paced?) && !alumni?
  end

  # A guided cohort with personal pace opens every assigned lesson on each
  # learner's own start date instead of the cohort calendar. Self-paced
  # courses already open everything, so their release rule is unchanged.
  # Checks the values as sent, on every assignment, before the integer column
  # casts them: Rails reads 3.5 or "3weeks" as 3, so [3.5, 4, 6] over a stored
  # [3, 4, 6] wouldn't even look like a change. Whole numbers only, as integers
  # or digit strings (form params); nil turns pace off.
  def learner_pace_weeks=(value)
    @raw_pace_choices_invalid = !value.nil? &&
      !(value.is_a?(Array) && value.all? { |item| item.is_a?(Integer) || (item.is_a?(String) && item.strip.match?(/\A\d+\z/)) })
    self[:learner_pace_weeks] = value
  end

  def personal_release?
    personal_pace? && guided?
  end

  def guided_access_ends_at
    return nil unless guided? && guided_access_ends_on.present?

    (guided_access_ends_on + 1).in_time_zone(LearningCalendar.time_zone(school_id: school_id))
  end

  def guided_support_ends_at
    return nil unless guided? && guided_support_ends_on.present?

    (guided_support_ends_on + 1).in_time_zone(LearningCalendar.time_zone(school_id: school_id))
  end

  def guided_access_window_open?(at: Time.current)
    ends_at = guided_access_ends_at
    ends_at.nil? || ends_at > at
  end

  def csg_offering?
    return self[:school_id] == School::CSG_ID if has_attribute?(:school_id) && self[:school_id].present?
    return false if SchoolContext.enabled?

    curriculum_school_id = curriculum&.[](:school_id) if curriculum&.has_attribute?(:school_id)
    curriculum_school_id.nil? || curriculum_school_id == School::CSG_ID
  end

  def purchase_terms_required?
    self_paced? && !alumni? && csg_offering?
  end

  def purchase_terms_present?
    return false unless has_attribute?(:purchase_terms_text)

    PurchaseTermsAcceptance.normalize_text(purchase_terms_text).present?
  end

  def effective_purchase_terms_version
    return nil unless has_attribute?(:purchase_terms_text)

    normalized = PurchaseTermsAcceptance.normalize_text(purchase_terms_text)
    return nil unless normalized

    (has_attribute?(:purchase_terms_version) && purchase_terms_version.presence) || PurchaseTermsAcceptance.version_for(normalized)
  end

  def current_purchase_terms
    return nil unless purchase_terms_present?

    {
      version: effective_purchase_terms_version,
      text: PurchaseTermsAcceptance.normalize_text(purchase_terms_text)
    }
  end

  def public_purchase_terms
    return nil unless purchase_terms_required?

    current_purchase_terms
  end

  # What a fresh checkout needs beyond an open offering. A checkout that is
  # already open keeps what it was sold under.
  def ready_for_new_checkout?
    offering_price_verification.present? && offering_readiness[:review_response_time_set] != false
  end

  def purchase_ready?(at: Time.current, require_verified_price: true, require_purchase_terms: true, require_review_time: true)
    return false unless checkout_eligible_delivery? && public_checkout_enabled? && guided_access_window_open?(at: at)

    readiness = offering_readiness
    readiness.delete(:price_verified) unless require_verified_price
    readiness.delete(:purchase_terms_set) unless require_purchase_terms
    readiness.delete(:review_response_time_set) unless require_review_time
    readiness.values.all?
  end

  def roster(context:)
    return enrollments.joins(:user).merge(User.not_archived) unless context
    return Enrollment.none unless context.owns?(self)

    Enrollment.roster_for_school(context: context).where(cohort_id: id)
  end

  def current_instructor_assignments(context:)
    return cohort_instructor_assignments.joins(:user).merge(User.not_archived.instructor) unless context
    return CohortInstructorAssignment.none unless context.owns?(self)

    context.scope(cohort_instructor_assignments).where(user_id: active_school_instructors.select(:id))
  end

  def school_workspace(context:)
    record = workspace
    record if context.nil? || context.owns?(record)
  end

  def teaching_modules(context:)
    return CurriculumModule.none if context && !context.owns?(self)

    context ? context.scope(curriculum.modules) : curriculum.modules
  end

  # Use the module's published, ordered association (often already preloaded).
  def published_teaching_lessons(curriculum_module, context:)
    return Lesson.none if context && (!context.owns?(self) || !context.owns?(curriculum_module) || curriculum_module.curriculum_id != curriculum_id)

    lessons = curriculum_module.lessons
    return lessons unless context

    lessons.select { |lesson| context.owns?(lesson) && lesson.curriculum_id == curriculum_id }
  end

  def teaching_lessons(context:)
    return Lesson.none if context && !context.owns?(self)

    scope = Lesson.where(module_id: teaching_modules(context: context).reorder(nil).select(:id))
    context ? context.scope(scope).where(curriculum_id: curriculum_id) : scope
  end

  def occupied_enrollment_user_ids(at: Time.current, context: nil)
    roster(context: context).where(status: %i[active paused completed]).unexpired(at: at)
      .distinct.pluck(:user_id)
  end

  def limited_csg_checkout?
    seat_limit.present? && purchase_terms_required?
  end

  def active_pending_purchase_user_ids(at: Time.current)
    purchases = course_purchases
    purchases = purchases.where(school_id: [ nil, school_id ]) if limited_csg_checkout?
    purchases.holding_seat(at: at, use_saved_expiry: limited_csg_checkout?).distinct.pluck(:user_id)
  end

  def seats_taken(at: Time.current, excluding_user_id: nil)
    ids = occupied_enrollment_user_ids(at: at) | active_pending_purchase_user_ids(at: at)
    ids.delete(excluding_user_id) if excluding_user_id
    ids.size
  end

  def seats_remaining(at: Time.current)
    return nil if seat_limit.nil?

    [ seat_limit - seats_taken(at: at), 0 ].max
  end

  def sold_out?(at: Time.current)
    seat_limit.present? && seats_taken(at: at) >= seat_limit
  end

  def full_for_checkout?(user:, at: Time.current)
    seat_limit.present? && seats_taken(at: at, excluding_user_id: user.id) >= seat_limit
  end

  def seat_capacity(at: Time.current, include_taken_when_unlimited: true, include_breakdown: false, context: nil)
    occupied_ids = occupied_enrollment_user_ids(at: at, context: context)
    include_pending = !context || (context.school_id == school_id && limited_csg_checkout?)
    pending_ids = include_pending ? active_pending_purchase_user_ids(at: at) : []
    taken = (occupied_ids | pending_ids).size
    breakdown = include_breakdown ? { occupied_enrollments_count: occupied_ids.size, pending_checkouts_count: pending_ids.size } : {}
    if seat_limit.nil?
      {
        seat_limit: nil,
        seats_taken: include_taken_when_unlimited ? taken : nil,
        seats_remaining: nil,
        sold_out: false,
        **breakdown
      }
    else
      remaining = [ seat_limit - taken, 0 ].max
      {
        seat_limit: seat_limit,
        seats_taken: taken,
        seats_remaining: remaining,
        sold_out: remaining.zero?,
        **breakdown
      }
    end
  end

  def offering_readiness(context: SchoolContext.current)
    readiness = {
      curriculum_assigned: curriculum.present? && curriculum.active?,
      price_set: stripe_price_id.present? && public_price_cents.to_i.positive?,
      price_verified: offering_price_verification.present?,
      support_instructor_set: valid_support_instructor?,
      published_content: published_selected_content?(context: context),
      cohort_active: active?
    }
    readiness[:review_response_time_set] = review_response_time.present? if %w[project check_card].include?(self[:review_offer])
    readiness[:purchase_terms_set] = purchase_terms_present? if purchase_terms_required?
    readiness
  end

  def offering_price_verification
    stamp = settings.to_h["offering_price_verified"]
    return unless stamp.is_a?(Hash) && stamp["verified_at"].present?
    return unless stamp["stripe_price_id"] == stripe_price_id && stamp["price_cents"] == public_price_cents

    stamp
  end

  def published_selected_content?(context: SchoolContext.current)
    return false unless curriculum

    modules = teaching_modules(context: context)
    selected_ids = if content_defaults.nil?
      modules.ids # Same legacy fallback as enrollment assignment.
    else
      content_defaults.filter_map { |id, defaults| id if defaults["assigned"] }
    end
    content = modules.where(id: selected_ids).joins(lessons: :content_blocks).merge(Lesson.active)
    if context
      content = content.merge(context.scope(Lesson).where(curriculum_id: curriculum_id))
        .merge(context.scope(ContentBlock).where(curriculum_id: curriculum_id))
    end
    content.exists?
  end

  # The published marked piece of work inside this cohort's selected modules,
  # when the course's review covers one piece of work. Used to show staff a
  # clear readiness note without blocking checkout.
  def course_review_work_block(context: SchoolContext.current)
    return nil unless curriculum

    modules = teaching_modules(context: context)
    selected_ids = if content_defaults.nil?
      modules.ids
    else
      content_defaults.filter_map { |id, defaults| id if defaults["assigned"] }
    end
    blocks = ContentBlock.joins(lesson: :curriculum_module)
      .includes(lesson: :curriculum_module)
      .where(modules: { id: selected_ids, curriculum_id: curriculum_id }, course_review_work: true, block_type: %w[exercise code_challenge])
      .merge(Lesson.active)
    if context
      blocks = blocks.merge(context.scope(Lesson).where(curriculum_id: curriculum_id))
        .merge(context.scope(ContentBlock).where(curriculum_id: curriculum_id))
    end
    # Work students can't submit in this cohort has nothing to review.
    blocks.order(:id).find do |block|
      config = (settings || {}).dig("module_github_config", block.lesson.module_id.to_s) || {}
      submission_type = block.effective_submission_type(requires_github: config["requires_github"] || false, feature_cohort: self)
      ContentBlock::REVIEW_REQUIRED_SUBMISSION_TYPES.include?(submission_type)
    end
  end

  def valid_support_instructor?
    if SchoolContext.enabled?
      return false unless school_id && support_instructor_id

      return active_school_instructors.where(id: support_instructor_id)
        .where(id: cohort_instructor_assignments.where(school_id: school_id).select(:user_id)).exists?
    end

    support_instructor.present? && support_instructor.instructor? && !support_instructor.archived? && instructors.exists?(id: support_instructor_id)
  end

  def lock_curriculum_for_availability
    return yield unless new_record? || will_save_change_to_curriculum_id? || will_save_change_to_public_checkout_enabled? || will_save_change_to_status?

    # Both the curriculum the cohort leaves and the one it joins, ascending,
    # FOR UPDATE: lesson authors hold FOR SHARE on a curriculum while their
    # access (which depends on every cohort using it) is checked and saved.
    # See Curriculum.lock_for_content! for the lock order.
    transaction do
      ids = [ curriculum_id_in_database, curriculum_id ].compact.uniq.sort
      locked = Curriculum.where(id: ids).order(:id).lock.index_by(&:id)
      locked_curriculum = locked[curriculum_id] || raise(ActiveRecord::RecordNotFound.new("Couldn't find Curriculum with 'id'=#{curriculum_id}", "Curriculum", "id", curriculum_id))
      if locked_curriculum.archived? && (new_record? || will_save_change_to_curriculum_id? || public_checkout_enabled? || upcoming? || active?)
        errors.add(:curriculum, "is archived and unavailable for new cohorts or checkout")
        return false
      end
      yield
    end
  end

  def checkout_delivery_allowed
    if checkout_test_student_id && !purchase_terms_required?
      errors.add(alumni? ? :cohort_type : :course_delivery, "cannot change until you remove the test student")
    end
    errors.add(:public_checkout_enabled, "requires a guided or self-paced course") if public_checkout_enabled? && !checkout_eligible_delivery?
  end

  def seat_limit_requires_checkout_delivery
    errors.add(:seat_limit, "is only for guided or self-paced courses") if seat_limit.present? && !checkout_eligible_delivery?
  end

  def unlisted_requires_checkout_delivery
    errors.add(:unlisted, "is only for guided or self-paced courses") if unlisted? && !checkout_eligible_delivery?
  end

  def no_pending_checkouts_on_non_checkout_delivery
    return unless (will_save_change_to_course_delivery? || will_save_change_to_cohort_type?) && !checkout_eligible_delivery?
    return unless course_purchases.holding_seat.exists?

    if will_save_change_to_cohort_type? && alumni?
      errors.add(:cohort_type, "cannot change to alumni while open checkout sessions exist")
    else
      errors.add(:course_delivery, "cannot change to program while open checkout sessions exist")
    end
  end

  def support_instructor_is_staff
    return if purchase_terms_required? && will_save_change_to_public_checkout_enabled? && !public_checkout_enabled? && !will_save_change_to_support_instructor_id?
    return unless support_instructor_id && (new_record? || will_save_change_to_support_instructor_id? || will_save_change_to_public_checkout_enabled?)

    errors.add(:support_instructor, "must be an active instructor assigned to this cohort") unless valid_support_instructor?
  end

  def submission_window_for(module_id:, week_number:, context: SchoolContext.current)
    windows = teaching_rows(cohort_module_submission_windows, context)
    if windows.is_a?(Array) || windows.loaded?
      windows.find { |window| window.module_id == module_id && window.week_number == week_number }
    else
      windows.find_by(module_id: module_id, week_number: week_number)
    end
  end

  def quiet_window
    return unless SchoolContext.enabled? && settings
    raise TypeError, "Cohort settings must be an object" unless settings.is_a?(Hash)

    window_settings = CohortQuietWindow.normalize(settings["quiet_window"])
    return unless window_settings

    CohortQuietWindow.new(window_settings, LearningCalendar.time_zone(school_id: school_id))
  rescue ArgumentError, TZInfo::InvalidTimezoneIdentifier, KeyError, TypeError => error
    Rails.logger.warn("[CohortQuietWindow] cohort_id=#{id} invalid_window=#{error.class.name}")
    nil
  end

  private

  def lock_and_check_deletion_history
    self.class.where(id: id).lock("FOR NO KEY UPDATE").pluck(:id)
    return unless deletion_history?

    errors.add(:base, :retained_history, message: RETAINED_HISTORY_MESSAGE)
    throw :abort
  end

  def validate_quiet_window
    CohortQuietWindow.normalize(settings.to_h["quiet_window"])
  rescue ArgumentError => error
    errors.add(:settings, error.message)
  end

  def teaching_rows(rows, context)
    return rows unless context
    return rows.none unless context.owns?(self)
    return rows.select { |row| context.owns?(row) && row.curriculum_id == curriculum_id } if rows.loaded?

    context.scope(rows).where(curriculum_id: curriculum_id)
  end

  def clear_offering_price_verification
    self.settings = settings.to_h.except("offering_price_verified")
  end

  def active_school_instructors
    members = SchoolMembership.where(school_id: school_id).active.instructor
    User.not_archived.where(id: members.select(:user_id))
  end

  def curriculum_belongs_to_school
    return unless self[:school_id]
    return if curriculum&.[](:school_id) == self[:school_id]

    errors.add(:curriculum, "must belong to the same school")
  end

  def curriculum_change_allowed
    return unless persisted? && will_save_change_to_curriculum_id?
    return if moving_to_own_copy?

    errors.add(:curriculum, "cannot change while students are enrolled") if enrollments.exists?
    if self[:school_id] && (cohort_module_schedules.exists? || cohort_module_submission_windows.exists?)
      errors.add(:curriculum, "cannot change while modules are scheduled")
    end
    if LessonRecording.where(recording_id: recordings.select(:id)).exists?
      errors.add(:curriculum, "cannot change while recordings are attached to lessons")
    end
  end

  # An opted-in cohort can move only to a course that passes the helper's
  # opt-in gate. Moving to this cohort's own copy keeps the opt-in, and the
  # helper still rechecks the copy's gate record on every request.
  def study_helper_opt_in_kept_for_new_curriculum
    return unless persisted? && will_save_change_to_curriculum_id?
    return if moving_to_own_copy?
    return unless settings.to_h.dig("features", StudyHelper::Switches::SWITCH_KEY) == true

    Ai::CohortOptInGate.validate!(feature_key: StudyHelper::Switches::FEATURE_KEY, cohort: self, school_id: self[:school_id])
  rescue Ai::CohortOptInGate::RejectedError => error
    errors.add(:curriculum, "can't change while the cohort is opted in to the study helper. #{error.message} Opt the cohort out first, or choose a course that's ready.")
  end

  def ai_grading_opt_in_kept_for_new_curriculum
    return unless persisted? && will_save_change_to_curriculum_id?
    return if moving_to_own_copy?
    return unless settings.to_h.dig("features", Ai::Features.switch_key_for("grading")) == true

    errors.add(:curriculum, "can't change while the cohort is opted in to the AI grading assistant. Opt the cohort out first.")
  end

  def reset_content_defaults_for_curriculum
    return unless persisted? && will_save_change_to_curriculum_id?
    return if moving_to_own_copy?

    self.content_defaults = teaching_modules(context: SchoolContext.current).to_h { |mod| [ mod.id.to_s, { assigned: true, unlocked: false, unlock_date_override: nil } ] }
  end

  def moving_to_own_copy?
    persisted? && will_save_change_to_curriculum_id? && !moving_to_copy_of.nil? && moving_to_copy_of == curriculum_id_in_database
  end

  def normalize_learner_pace_weeks
    return if learner_pace_weeks.nil? || @raw_pace_choices_invalid

    values = learner_pace_weeks.compact
    self.learner_pace_weeks = values.empty? ? nil : values.uniq.sort
  end

  def learner_pace_weeks_are_valid
    return if learner_pace_weeks.nil? && !@raw_pace_choices_invalid

    if @raw_pace_choices_invalid || !(learner_pace_weeks.all? { |value| value.is_a?(Integer) && PACE_WEEK_RANGE.cover?(value) } && learner_pace_weeks.size <= MAX_PACE_OPTIONS)
      errors.add(:learner_pace_weeks, "must be up to #{MAX_PACE_OPTIONS} choices of #{PACE_WEEK_RANGE.min} to #{PACE_WEEK_RANGE.max} weeks, as whole numbers")
    end
    errors.add(:learner_pace_weeks, "are only for guided or self-paced courses") unless (guided? || self_paced?) && !alumni?
  end

  # A new cohort start moves the start of every learner who has no start of
  # their own (Enrollment#personal_start_on), so their chosen pace is
  # re-planned from it in the same transaction as the cohort save. Learners
  # with a staff-set start keep their dates. Credited to the staff member who
  # edited the cohort (`edited_by`) or, failing that, the plan's last author.
  def realign_personal_pace_plans
    enrollments.active.where(starts_on: nil)
      .where(id: LearningPlan.where(active: true, source: "learner_pace").select(:enrollment_id))
      .order(:id).each do |enrollment|
      enrollment.with_lock do
        actor = edited_by || enrollment.learning_plan&.revisions&.order(:id)&.last&.author || enrollment.user
        LearnerPace.new(enrollment).regenerate!(actor: actor)
      end
    end
  end

  def guided_access_dates_are_valid
    invalid_date = false
    %w[guided_access_ends_on guided_support_ends_on].each do |attribute|
      next if public_send("#{attribute}_before_type_cast").blank?
      next if self[attribute].is_a?(Date)

      errors.add(attribute, "is invalid")
      invalid_date = true
    end
    if !invalid_date && guided_access_ends_on && guided_support_ends_on && guided_support_ends_on > guided_access_ends_on
      errors.add(:guided_support_ends_on, "must be on or before lesson access ends")
    end
    if !guided? && (guided_access_ends_on || guided_support_ends_on)
      errors.add(:course_delivery, "must be guided to set guided access dates")
    end
  end

  def normalize_github_organization_name
    self.github_organization_name = github_organization_name.to_s.strip.presence
  end

  def sync_purchase_terms
    return unless has_attribute?(:purchase_terms_text) && has_attribute?(:purchase_terms_version)

    normalized = PurchaseTermsAcceptance.normalize_text(purchase_terms_text)
    self.purchase_terms_text = normalized
    self.purchase_terms_version = PurchaseTermsAcceptance.version_for(normalized)
  end

  def default_alumni_github_organization
    return if SchoolContext.enabled? && self[:school_id] != School::CSG_ID

    self.github_organization_name = CSG_ALUMNI_GITHUB_ORGANIZATION if alumni? && github_organization_name.blank?
  end

  def provision_workspace
    return if AppReviewIsolation.cohort?(self)

    return if SchoolContext.enabled? && self[:school_id]

    Workspace.find_or_create_for_cohort!(self)
  end

  def became_alumni?
    saved_change_to_cohort_type? && alumni?
  end

  def complete_alumni_enrollments
    context = SchoolContext.current
    return if SchoolContext.enabled? && !context

    learners = context ? roster(context: context) : enrollments
    learners.active.find_each { |enrollment| enrollment.ensure_alumni_curriculum_modules!(context: context) }
  end

  def detach_content_audit_events
    ActivityEvent.where(cohort_id: id, event_type: ActivityEvent::CONTENT_TYPES).update_all(cohort_id: nil)
  end

  def purge_ai_grading_for_deleted_cohort
    Ai::Grading::Purger.cleanup_for_deleted_cohort!(id)
  end

  def purge_study_helper_for_deleted_cohort
    StudyHelper::Purger.cleanup_for_deleted_cohort!(id, school_id: school_id)
  end
end
