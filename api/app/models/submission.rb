class Submission < ApplicationRecord
  include LearnerWorkBlockLock
  include LearnerWorkOwnership
  learner_work_owned_by :enrollment, :content_block, curriculum: true

  # P is Pass, on Pass / Redo curricula (Curriculum#grading_scale). It passes
  # exactly as A, B and C do; R (Redo) is the only grade that sends work back.
  enum :grade, { A: 0, B: 1, C: 2, R: 3, P: 4 }
  PASSING_GRADES = %w[A B C P].freeze

  def self.passing_grade?(grade)
    PASSING_GRADES.include?(grade.to_s)
  end

  # How a grade reads to people (notifications, GitHub comments): "Pass" for P,
  # "Redo" for R, the letter otherwise.
  def self.grade_label(grade)
    { "P" => "Pass", "R" => "Redo" }.fetch(grade.to_s, grade.to_s)
  end

  # Feedback that says nothing: empty, or only Unicode whitespace (NBSP, em space, ...) and
  # zero-width characters. A Redo needs feedback that isn't blank. The web and native
  # clients use the same rule (isBlankFeedback).
  BLANK_FEEDBACK = /\A[[:space:]\u200B-\u200D\u2060\uFEFF]*\z/

  def self.blank_feedback?(text)
    BLANK_FEEDBACK.match?(text.to_s)
  end
  enum :submission_type, {
    manual_complete: 0,
    text_submission: 1,
    prework_github_sync: 2,
    repo_url_submission: 3,
    repo_and_live_url_submission: 4
  }, prefix: true

  belongs_to :content_block
  belongs_to :user
  belongs_to :enrollment, optional: true
  belongs_to :grader, class_name: "User", foreign_key: :graded_by_id, optional: true
  has_many :submission_criterion_results, dependent: :destroy
  has_many :github_check_runs, dependent: :destroy
  has_many :github_issue_deliveries, dependent: :destroy
  has_one :submission_grade_suggestion, dependent: :destroy
  has_many :ai_grading_suggestions
  has_many :ai_grading_decision_events

  before_destroy :purge_ai_grading_for_deleted_submission

  validate :grader_must_belong_to_school, if: -> { SchoolContext.enabled? && graded_by_id.present? && (will_save_change_to_graded_by_id? || will_save_change_to_graded_at?) }

  normalizes :feedback, with: ->(feedback) { MarkdownText.normalize(feedback) }

  # The one definition of "latest attempt": per enrollment, user and block, the
  # newest created_at, with the id breaking equal timestamps. Grading, the
  # attention list and LearnerProgress all read it, so a backfilled attempt
  # (a higher id with an older created_at) is never "latest" on one surface and
  # superseded on another.
  LATEST_FIRST = Arel.sql("submissions.created_at DESC, submissions.id DESC").freeze

  # The latest attempt of each (enrollment, user, block) in the current
  # relation, as one query (a DISTINCT ON subquery inside the relation's own
  # filters).
  scope :latest_attempts, -> {
    where(id: unscope(:select, :order)
      .select("DISTINCT ON (submissions.enrollment_id, submissions.user_id, submissions.content_block_id) submissions.id")
      .order(Arel.sql("submissions.enrollment_id, submissions.user_id, submissions.content_block_id"), LATEST_FIRST))
  }

  # Enrollment locks serialize create/grade; this query must run inside that lock
  # when deciding whether a grade may be saved. IDs break equal timestamp ties.
  def latest_attempt
    scope = Submission.where(enrollment_id: enrollment_id, user_id: user_id, content_block_id: content_block_id)
    scope = scope.where(school_id: school_id) if SchoolContext.enabled? && school_id.present?
    scope.order(LATEST_FIRST).first
  end

  def attempt_key
    [ enrollment_id, user_id, content_block_id ]
  end

  # Resolve all attempts, including graded rows hidden by a queue filter. The
  # user key keeps historical enrollment-less records separate as well.
  def self.latest_attempt_ids_for(submissions, scope: self)
    return {} if submissions.empty?

    scope.where(enrollment_id: submissions.map(&:enrollment_id).uniq,
      user_id: submissions.map(&:user_id).uniq,
      content_block_id: submissions.map(&:content_block_id).uniq)
      .latest_attempts
      .pluck(:enrollment_id, :user_id, :content_block_id, :id)
      .to_h { |enrollment_id, user_id, content_block_id, id| [ [ enrollment_id, user_id, content_block_id ], id ] }
  end

  def grading_scale
    content_block.lesson.curriculum_module.curriculum.grading_scale
  end

  def effective_submission_type
    submission_type.presence || content_block.submission_type_for(enrollment)
  end

  # Validate the merged work record at the student-work API boundary. Grading or
  # importing historical records does not retroactively validate their artifacts.
  def validate_required_content
    required = case effective_submission_type
    when "text_submission" then { text: "Submission text is required" }
    when "repo_url_submission" then { repo_url: "Repository URL is required" }
    when "repo_and_live_url_submission" then { repo_url: "Repository URL is required", live_url: "Live URL is required" }
    else {}
    end
    required.each { |field, message| errors.add(field, message) if public_send(field).to_s.strip.blank? }
    errors.empty?
  end

  validates :content_block_id, presence: true
  validates :user_id, presence: true
  validates :github_repository_id, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validate :preserve_captured_github_revision, on: :update
  validate :runner_snapshot_holds_text, if: -> { runner_snapshot.present? }

  # Builds the Python snapshot from the exercise as stored right now (a fresh
  # read, not the request's copy of the block). Only the learner create and
  # edit paths call this: source, file, entry name, language and checks change
  # together.
  #
  # - A Python exercise (runner on) gets a snapshot.
  # - An attempt that already has one keeps being rebuilt while the exercise
  #   is still Python, also after its runner is turned off or its checks are
  #   deleted (the checks are then an empty list), so an edit never erases
  #   the evidence.
  # - Once the exercise is another language, the snapshot is cleared.
  def capture_runner_snapshot(loaded_checks_revision: nil)
    filename, config, metadata = ContentBlock.uncached { ContentBlock.where(id: content_block_id).pick(:filename, :submission_config, :metadata) }
    language = { filename: filename, metadata: metadata }
    python = PythonSubmissionSnapshot.applies?(config, **language) ||
      (runner_snapshot_in_database.present? && PythonSubmissionSnapshot.python?(config, **language))
    self.runner_snapshot = if python
      PythonSubmissionSnapshot.build(filename: filename, submission_config: config, metadata: metadata, text: text,
        loaded_checks_revision: loaded_checks_revision)
    end
  end

  # A snapshotted attempt's code, file and notes are the learner's evidence.
  # Only the stored row decides: attempts from before the release (no
  # snapshot) keep today's staff edits, whatever the block is now.
  def python_evidence?
    runner_snapshot_in_database.present?
  end

  private

  # The snapshot's one file is the submission text, so neither changes alone.
  def runner_snapshot_holds_text
    files = runner_snapshot.is_a?(Hash) ? runner_snapshot["files"] : nil
    return if files.is_a?(Array) && files.length == 1 && files.first.is_a?(Hash) && files.first["content"] == text.to_s

    errors.add(:runner_snapshot, "must hold the submitted text")
  end

  def preserve_captured_github_revision
    return if github_revision_in_database.blank?

    # Grades, feedback, rubric results and issue delivery can still be saved.
    # Curriculum copies remap block ids without changing the captured evidence.
    if %w[github_revision github_repository_id text commit_sha branch github_code_url num_submissions].any? { |field| will_save_change_to_attribute?(field) }
      errors.add(:base, "Submitted GitHub source is immutable; sync changed content as a new attempt")
    end
  end

  def grader_must_belong_to_school
    resolved_school_id = school_id || enrollment&.school_id || content_block&.school_id
    return if SupportStaffAccess.staff_in_school?(grader, school_id: resolved_school_id)

    errors.add(:grader, "must be active staff in this school")
  end

  def purge_ai_grading_for_deleted_submission
    Ai::Grading::Purger.cleanup_for_deleted_submission!(id)
  end
end
