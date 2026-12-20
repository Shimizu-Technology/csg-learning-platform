class Curriculum < ApplicationRecord
  attr_readonly :school_id

  self.table_name = "curricula"

  enum :status, { draft: 0, active: 1, archived: 2 }, validate: true

  # How this curriculum's work is graded: A / B / C / Redo (every curriculum
  # made before scales existed) or Pass / Redo. A cohort's copy keeps its
  # source's scale. Changing it later leaves saved grades as they are; only
  # grades saved afterwards must be on the new scale.
  GRADING_SCALES = %w[letter_abc_redo pass_redo].freeze
  GRADES_BY_SCALE = {
    "letter_abc_redo" => %w[A B C R].freeze,
    "pass_redo" => %w[P R].freeze
  }.freeze

  has_many :modules, -> { order(:position) }, class_name: "CurriculumModule", dependent: :destroy
  has_many :cohorts, dependent: :restrict_with_error
  has_many :class_templates, dependent: :restrict_with_error
  has_many :rubrics, dependent: :destroy
  has_many :learning_objectives, -> { ordered }, dependent: :destroy
  has_many :curriculum_resources, dependent: :restrict_with_error
  # Template files each new cohort starts with. Each destroy queues its stored
  # objects in this transaction, after the tree lock below.
  has_many :curriculum_files, dependent: :destroy
  # Set when this curriculum is one cohort's own copy (CurriculumCopyForCohort).
  has_one :cohort_copy, class_name: "CurriculumCopy", foreign_key: :copy_curriculum_id, inverse_of: :copy_curriculum

  # Lock the curriculum, then its whole tree top-down (see
  # CurriculumModule.lock_for_destroy!), before the restrict checks and the
  # modules' own learner-data guards run. Those guards then re-take locks
  # this transaction already holds, so the order never inverts.
  before_destroy -> { lock_tree_for_destroy! }, prepend: true
  before_destroy :detach_curriculum_copy_sources

  validates :name, presence: true
  validates :grading_scale, inclusion: { in: GRADING_SCALES, message: "must be letter_abc_redo or pass_redo" }
  validate :archive_preserves_live_offerings

  # Lock order for curriculum content. Every transaction that takes more than
  # one of these locks takes them in this order, so two can never each hold
  # a lock the other is waiting for:
  #
  #   0. Hosted video keys' advisory locks, after the storage checks
  #      (S3ObjectCleanup), before any row lock.
  #   1. The curriculum row. Lesson authors take FOR SHARE here, inside the
  #      authorization check (LessonEditAccess, lock: true), so saves on the
  #      same curriculum run side by side. Anything that changes which cohorts
  #      use a curriculum (Cohort#lock_curriculum_for_availability: cohort
  #      create, a cohort's curriculum_id change, status and checkout changes,
  #      which #264's archive guard reads) and anything that restructures it
  #      (LessonMove, reorder_modules!, destroy) takes FOR UPDATE; updating
  #      the row itself (rename, archive) conflicts with FOR SHARE too. Each
  #      waits for authors already past their check, and vice versa.
  #   2. Instructor grant rows (cohort_instructor_assignments), FOR SHARE in
  #      ascending id (LessonEditAccess). Revokes and removals lock only their
  #      own row.
  #   3. Modules, ascending id (LessonMove, LessonDuplicate).
  #   4. Lessons, ascending id (Lesson#with_authoring_lock, LessonMove,
  #      LessonDuplicate).
  #   5. Content blocks, ascending id (ContentBlock lock helpers).
  #
  # mode is "FOR SHARE" for authors and "FOR UPDATE" for membership or
  # structure changes. Raises RecordNotFound when the curriculum is gone.
  def self.lock_for_content!(id, mode = "FOR SHARE")
    where(id: id).lock(mode).pick(:id) || raise(ActiveRecord::RecordNotFound.new("Couldn't find Curriculum with 'id'=#{id}", name, "id", id))
  end

  def reorder_modules!(ids, context: nil)
    with_lock do
      ordered = context ? context.scope(modules).to_a : modules.to_a
      if context && ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) }
        unknown = ids - ordered.map(&:id)
        if unknown.any?
          raise ActiveRecord::RecordNotFound.new("Couldn't find CurriculumModule with 'id'=#{unknown.first}", "CurriculumModule", "id", unknown.first)
        end
      end
      unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(Integer) } && ids.sort == ordered.map(&:id).sort
        errors.add(:base, "module_ids must contain every module exactly once")
        raise ActiveRecord::RecordInvalid, self
      end
      offset = (ordered.map(&:position).max || 0) + ordered.size + 1
      ordered.each_with_index { |mod, index| mod.update_columns(position: offset + index) }
      ids.each_with_index { |id, index| ordered.find { |mod| mod.id == id }.update!(position: index) }
    end
  end

  def self.grades_for_scale(scale)
    GRADES_BY_SCALE.fetch(scale.to_s, GRADES_BY_SCALE.fetch("letter_abc_redo"))
  end

  def pass_redo?
    grading_scale == "pass_redo"
  end

  def archive_blockers
    cohorts.where(status: [ :upcoming, :active ]).or(cohorts.where(public_checkout_enabled: true)).exists?
  end

  # The blocks the study helper checks treat as this course's final project:
  # owner-set marks in its active (published, not archived) lessons. Marking a
  # block in the editor clears every other mark in the course, and a package
  # import never adds a second one, so this is normally one block or none.
  # Checks that report problems should still look at every block returned.
  def study_helper_final_project_blocks
    ContentBlock.study_helper_final_project_in(id).merge(Lesson.active).order(:id)
  end

  def study_helper_final_project_block
    study_helper_final_project_blocks.first
  end

  def course_review_work_blocks
    ContentBlock.course_review_work_in(id).merge(Lesson.active).order(:id)
  end

  def course_review_work_block
    course_review_work_blocks.first
  end

  def course_review_work_any_block
    ContentBlock.course_review_work_in(id).includes(:lesson).order(:id).first
  end

  private

  def lock_tree_for_destroy!
    self.class.where(id: id).lock.pluck(:id)
    CurriculumModule.lock_for_destroy!(CurriculumModule.where(curriculum_id: id).pluck(:id))
  end

  def detach_curriculum_copy_sources
    CurriculumCopy.where(source_curriculum_id: id).update_all(source_curriculum_id: nil)
  end

  def archive_preserves_live_offerings
    return unless will_save_change_to_status? && archived? && archive_blockers

    errors.add(:status, "cannot archive while upcoming or active cohorts or checkout-enabled offerings use this curriculum")
  end
end
