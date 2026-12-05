class Lesson < ApplicationRecord
  include CurriculumOwnership

  before_create :lock_parent_module_for_insert, prepend: true
  before_update :preserve_missing_paused_libraries

  def preserve_missing_paused_libraries
    return unless will_save_change_to_release_day? || will_save_change_to_module_id?

    enrollments = Enrollment.joins(:cohort).where(cohorts: { curriculum_id: curriculum_module.curriculum_id })
    if school_id
      owners = SchoolOwnership.legacy_ids_for(school_id)
      enrollments = enrollments.where(school_id: owners, cohorts: { school_id: owners })
    end
    Enrollment.capture_missing_paused_libraries!(enrollments)
  end

  validates :video_layout, inclusion: { in: %w[stacked playlist steps] }

  enum :lesson_type, { video: 0, exercise: 1, reading: 2, project: 3, checkpoint: 4 }

  belongs_to :curriculum_module, foreign_key: :module_id
  curriculum_owned_by :curriculum_module
  has_many :lesson_recordings, dependent: :destroy
  has_many :recordings, through: :lesson_recordings
  has_many :content_blocks, -> { order(:position) }, dependent: :destroy
  has_many :lesson_assignments, dependent: :destroy
  has_many :objective_alignments, dependent: :destroy
  has_many :learning_objectives, through: :objective_alignments

  # Runs before the dependent destroys: each block checks its own learner
  # work under FOR UPDATE. The lesson row is locked first and then its blocks
  # in id order (the lesson -> blocks step of CurriculumModule.lock_for_destroy!),
  # so a lesson delete can't deadlock with authors or with learner writes that
  # hold several of these blocks. In a module or curriculum delete these rows
  # are already held.
  before_destroy -> {
    self.class.where(id: id).lock.pluck(:id)
    ContentBlock.lock_against_learner_writes!(ContentBlock.where(lesson_id: id).pluck(:id))
  }, prepend: true
  before_destroy :detach_content_redirects

  validates :title, presence: true
  validates :position, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :release_day, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :required_teaching_content, unless: :building_teaching_content
  validate :release_day_matches_module_schedule

  scope :published, -> { where(published: true) }
  scope :draft, -> { where(published: false) }
  scope :active, -> { where(archived_at: nil, published: true) }
  scope :archived, -> { where.not(archived_at: nil) }
  scope :ordered, -> { order(:release_day, :position, :id) }

  # Every authoring change to a lesson's blocks runs inside this: the lesson
  # row is locked and its updated_at advances when the block returns, so the
  # block editor's base_updated_at check sees edits from every path (legacy
  # block endpoints, mobile's PATCH /lessons/:id/editor, alignments). FOR NO
  # KEY UPDATE still serializes authors but doesn't block learner rows whose
  # foreign keys point at the lesson.
  def with_authoring_lock(check_teaching_content: false, &block)
    transaction do
      lock!("FOR NO KEY UPDATE")
      result = check_teaching_content ? with_teaching_content_changes(&block) : block.call
      touch unless destroyed?
      result
    end
  end

  def archived?
    archived_at.present?
  end

  def numbered_title
    label = title.to_s.strip
    return id.to_s if label.blank?
    return label if id.blank?

    "#{id} · #{label}"
  end

  def draft?
    !published?
  end

  def archive!
    update!(archived_at: Time.current)
  end

  def restore!
    update!(archived_at: nil)
  end

  def teaching_content_blocks
    return content_blocks unless SchoolContext.enabled? && school_id

    content_blocks.select { |block| block.school_id == school_id && block.curriculum_id == curriculum_id }
  end

  def primary_assignment_block
    blocks = teaching_content_blocks
    blocks.find(&:exercise_like?) || blocks.find(&:submission_checkpoint?)
  end

  REQUIRED_TEACHING_CONTENT_MESSAGE = "Mark at least one block as required, or make the lesson optional.".freeze

  # The caller owns the transaction. Intermediate states may have only extras
  # while the editor or importer is still writing the rest of the lesson.
  def with_teaching_content_changes
    previous = @building_teaching_content
    @building_teaching_content = true
    result = yield
    content_blocks.reload
    ensure_required_teaching_content!
    result
  ensure
    @building_teaching_content = previous
  end

  def self.ensure_required_teaching_content!(lessons)
    extras = ContentBlock.where(block_type: %i[video recording])
      .where("metadata @> ?", { optional_extra: true }.to_json).select(:lesson_id)
    lessons.where(required: true, id: extras).includes(:content_blocks).find_each(&:ensure_required_teaching_content!)
  end

  def ensure_required_teaching_content!
    return unless required_content_missing?

    errors.add(:base, REQUIRED_TEACHING_CONTENT_MESSAGE)
    raise ActiveRecord::RecordInvalid, self
  end

  def completion_blocks
    blocks = teaching_content_blocks.reject(&:optional_extra?)
    actionable_blocks = blocks.select { |block| block.exercise_like? || block.checkpoint? }
    actionable_blocks.presence || blocks.to_a
  end

  def completion_block_ids
    completion_blocks.map(&:id)
  end

  def effective_requires_submission(requires_github: false, feature_cohort: nil)
    block = primary_assignment_block
    return requires_submission unless block

    ContentBlock::REVIEW_REQUIRED_SUBMISSION_TYPES.include?(block.effective_submission_type(requires_github: requires_github, feature_cohort: feature_cohort))
  end

  def effective_submission_type(requires_github: false, feature_cohort: nil)
    primary_assignment_block&.effective_submission_type(requires_github: requires_github, feature_cohort: feature_cohort) || "manual_complete"
  end

  def unlock_date(cohort, module_assignment = nil, release_dates: nil)
    return nil if cohort.self_paced?
    # Personal release (W9.1): every lesson opens with its module on the
    # learner's own start; no per-lesson calendar offset.
    return module_assignment ? module_assignment.effective_start_date(cohort) : cohort.start_date if cohort.personal_release?

    if module_assignment&.unlock_date_override.nil?
      effective = CohortLearningDateLookup.release_date(cohort, self, dates: release_dates)
      return effective if effective
    end

    base_date = module_assignment&.effective_start_date(cohort) || curriculum_module.start_date_for(cohort)
    base_date + curriculum_module.calendar_offset_for(release_day)
  end

  def assigned_unlock_date(cohort, module_assignment = nil, lesson_assignment = nil, zone: nil, release_dates: nil)
    return lesson_assignment.unlock_date_override if lesson_assignment&.unlock_date_override.present?
    if lesson_assignment
      if lesson_assignment.unlocked?
        zone ||= LearningCalendar.time_zone(school_id: cohort[:school_id])
        return lesson_assignment.created_at.in_time_zone(zone).to_date
      end

      return nil
    end

    unlock_date(cohort, module_assignment, release_dates: release_dates)
  end

  def available?(cohort, module_assignment = nil, lesson_assignment = nil, on: LearningCalendar.today(school_id: cohort[:school_id]), release_dates: nil)
    return false if archived? || draft?
    if cohort.self_paced?
      return module_assignment.present? || lesson_assignment&.available?(cohort, module_assignment, on: on)
    end
    return on >= lesson_assignment.unlock_date_override if lesson_assignment&.unlock_date_override.present?
    return lesson_assignment.unlocked? if lesson_assignment.present?

    # For a calendar assignment the lesson date already includes the module's
    # release. A fixed module override and a personal start still govern access.
    if module_assignment && (cohort.personal_release? || module_assignment.unlock_date_override.present?)
      return false unless module_assignment.accessible?(cohort, on: on)
    end

    on >= unlock_date(cohort, module_assignment, release_dates: release_dates)
  end

  private

  def building_teaching_content = @building_teaching_content

  def required_teaching_content
    errors.add(:base, REQUIRED_TEACHING_CONTENT_MESSAGE) if required_content_missing?
  end

  def required_content_missing?
    return false unless required?

    blocks = teaching_content_blocks
    blocks.any? && blocks.all?(&:optional_extra?)
  end

  def detach_content_redirects
    ContentRedirect.where(new_lesson_id: id).update_all(new_lesson_id: nil)
  end

  # Serialize lesson inserts with parent-module readers (such as skip-date
  # publish and lesson duplication) that hold CurriculumModule FOR SHARE.
  # Follows Curriculum.lock_for_content! (after storage advisory locks and
  # curriculum locks); FOR NO KEY UPDATE does not conflict with foreign-key
  # FOR KEY SHARE checks.
  def lock_parent_module_for_insert
    return if module_id.blank?

    CurriculumModule.where(id: module_id).lock("FOR NO KEY UPDATE").pick(:id)
  end

  def release_day_matches_module_schedule
    return if archived?
    return if curriculum_module.blank?
    return if release_day.nil?
    return if curriculum_module.valid_release_day?(release_day)

    errors.add(:release_day, "must match the module schedule")
  end
end
