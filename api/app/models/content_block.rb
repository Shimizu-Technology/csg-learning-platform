class ContentBlock < ApplicationRecord
  include CurriculumOwnership

  enum :block_type, { video: 0, text: 1, exercise: 2, code_challenge: 3, checkpoint: 4, recording: 5 }
  enum :submission_type, {
    manual_complete: 0,
    text_submission: 1,
    prework_github_sync: 2,
    repo_url_submission: 3,
    repo_and_live_url_submission: 4
  }, prefix: true
  enum :study_helper_setting, {
    not_set: 0,
    hints_on: 1,
    no_ai_help: 2
  }, prefix: true, default: :not_set, validate: true

  has_one :submission_audit_review, dependent: :destroy

  belongs_to :lesson
  curriculum_owned_by :lesson
  belongs_to :rubric, optional: true
  belongs_to :s3_video_uploaded_by, class_name: "User", optional: true
  has_many :progresses, dependent: :destroy
  has_many :submissions, dependent: :destroy
  has_many :exercise_check_policies, dependent: :destroy
  has_one :active_exercise_check_policy, -> { where(active: true) }, class_name: "ExerciseCheckPolicy"
  has_many :submission_grade_suggestions, dependent: :destroy
  has_many :objective_alignments, dependent: :destroy
  has_many :learning_objectives, through: :objective_alignments
  has_one :knowledge_check, dependent: :destroy

  validates :block_type, presence: true
  validates :position, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  before_validation :normalize_video_url
  before_validation :normalize_submission_runner
  before_validation :map_python_runner_files
  before_validation :reset_study_helper_setting_if_non_exercise
  before_validation :clear_course_review_work_if_non_exercise
  validate :submission_runner_is_valid
  validate :python_runner_change_confirmed, on: :update
  before_save :discard_runner_confirmation
  after_save { @submission_config_sent = false }
  validate :study_helper_setting_allowed_for_block_type
  validate :study_helper_final_project_allowed_for_block_type
  validate :course_review_work_allowed_for_block_type
  before_validation :clear_replaced_video_version_duration
  before_validation :establish_video_version_duration
  validate :video_versions_are_valid
  validate :authored_video_sections_fit_duration
  before_update :lock_against_learner_writes!, if: :removing_video_version_source?
  after_update_commit :cleanup_removed_video_versions
  validate :video_url_is_http
  validate :rubric_matches_curriculum
  validate :rubric_change_preserves_recorded_results
  validate :stored_video_object_is_attachable, if: :will_save_change_to_s3_video_key?
  validate :type_change_preserves_learner_work, on: :update, if: :will_save_change_to_block_type?
  validate :media_replacement_respects_watch_progress, on: :update, if: :playable_media_replaced?
  after_update :reset_watch_progress_for_replaced_media, if: :reset_watch_progress_on_save?
  after_update :deactivate_check_policies_if_non_exercise, if: :saved_change_to_block_type?
  after_save :audit_study_helper_setting_change, if: :saved_change_to_study_helper_setting?
  after_save :audit_study_helper_final_project_change, if: :saved_change_to_study_helper_final_project?
  after_save :audit_course_review_work_change, if: :saved_change_to_course_review_work?

  WATCH_RESET_REQUIRED_MESSAGE = "Students have watched this video. Replace it from the web lesson editor, which asks before resetting their watch time.".freeze

  # Set by an authoring path that has asked the author first: replacing the
  # video then resets students' watch progress. Without it, a replacement on
  # a block with watch progress is refused (see
  # media_replacement_respects_watch_progress).
  attr_accessor :confirm_watch_reset

  # Set by an authoring path that already checked the new s3_video_key in
  # storage earlier in the same transaction (S3ObjectCleanup.verify_attachment),
  # so validation doesn't repeat the S3 request while block locks are held.
  attr_accessor :verified_s3_video_key, :verified_video_version_keys

  scope :ordered, -> { order(:position) }
  # Every block marked as a course's final project, in any lesson state.
  scope :study_helper_final_project_in, ->(curriculum_id) {
    joins(lesson: :curriculum_module).where(modules: { curriculum_id: curriculum_id }, study_helper_final_project: true)
  }
  # Every block marked as a course's reviewed work, in any lesson state.
  # With a school active, only blocks that school owns: staff never see or
  # change a mark on content outside their school.
  scope :course_review_work_in, ->(curriculum_id, context: SchoolContext.current) {
    marked = joins(lesson: :curriculum_module).where(modules: { curriculum_id: curriculum_id }, course_review_work: true)
    next marked unless context

    marked.merge(context.scope(Lesson).where(curriculum_id: curriculum_id))
      .merge(context.scope(ContentBlock).where(curriculum_id: curriculum_id))
  }

  # Runs before the dependent destroys above, so a block that holds learner
  # work is never deleted along with that work (lesson and module deletes
  # included). Untouched "not started" rows carry no work and may go. The check
  # runs under lock_against_learner_writes!, so a completion can't commit
  # between the check and the delete.
  before_destroy :preserve_learner_evidence, prepend: true
  before_destroy :detach_content_redirects
  after_destroy_commit :delete_stored_video

  MAX_PER_LESSON = 20

  # submission_config["runner"]: the browser code runner on a text submission.
  # Every key is optional. Checks run in the student's and the instructor's
  # browsers (never on the server); the grading screen always runs these, the
  # author's canonical checks, against the saved submission text.
  RUNNER_LANGUAGES = %w[ruby javascript python].freeze
  RUNNER_KEYS = %w[enabled language starter_code checks].freeze
  # Python only: the one-file exercise format (PythonRunnerFiles).
  RUNNER_PYTHON_FILE_KEYS = %w[entry_path files].freeze
  # Keys the course manifest reserves for a later release. A save that sends
  # one is refused, on the runner or on a check.
  RUNNER_RESERVED_KEYS = %w[files_editable stdin].freeze
  RUNNER_RESERVED_MESSAGE = "files_editable and stdin arrive in a later release".freeze
  RUNNER_CHECK_KEYS = %w[id name code].freeze
  RUNNER_MAX_CHECKS = 20
  RUNNER_STARTER_CODE_MAX = 20_000
  RUNNER_CHECK_ID_MAX = 64
  RUNNER_CHECK_NAME_MAX = 120
  RUNNER_CHECK_CODE_MAX = 10_000

  # Learner work and destructive block changes meet on the block row.
  #
  # - Learner writes (Progress, Submission, KnowledgeCheckAttempt saves) take
  #   FOR KEY SHARE on their block. Those don't conflict with each other or
  #   with ordinary block edits (FOR NO KEY UPDATE), so learners never queue
  #   behind one another.
  # - Deleting a block or changing its type takes FOR UPDATE, which conflicts
  #   with FOR KEY SHARE, and only then reads learner evidence. A learner write
  #   that is in flight commits first and is seen; one that starts later waits
  #   and then finds the block gone (RecordNotFound) or unchanged.
  #
  # Both are transaction-scoped row locks (no session advisory locks), so they
  # are safe behind the Neon connection pooler.
  #
  # Lock order: every path that locks more than one block does it in
  # ascending id order, learners and authors alike, so two transactions can
  # never each hold a block the other is waiting for.
  #
  # strength: "FOR SHARE" also holds off ordinary block edits until the
  # transaction ends, for a write that must act on the block's current text
  # (the study helper's serve check).
  def self.lock_for_learner_write!(id, strength: "FOR KEY SHARE")
    return if id.nil?
    return if where(id: id).lock(strength).pick(:id)

    raise ActiveRecord::RecordNotFound.new("Couldn't find content block #{id}", name, "id", id)
  end

  # A learner transaction that writes work on several blocks (GitHub sync, for
  # one) takes all its block locks up front, in id order, before touching any
  # learner row. Later per-row locks (LearnerWorkBlockLock) are then already
  # held. Returns the ids that still exist; a deleted block is left out.
  def self.lock_for_learner_writes!(ids)
    ids = Array(ids).compact.map(&:to_i).uniq.sort
    return [] if ids.empty?

    where(id: ids).order(:id).lock("FOR KEY SHARE").pluck(:id)
  end

  # Locks the given blocks (in id order, to keep lock order stable) against
  # learner writes for the rest of the current transaction.
  def self.lock_against_learner_writes!(ids)
    ids = Array(ids).compact.map(&:to_i).uniq.sort
    return [] if ids.empty?

    where(id: ids).order(:id).lock("FOR UPDATE").pluck(:id)
  end

  # An author's save locks every block it writes, in one ascending id pass.
  # Blocks being deleted, changing type, losing a retrieval check or getting
  # new media take FOR UPDATE, so learner writes wait and the evidence read
  # afterwards is exact. Every other block takes FOR NO KEY UPDATE: it still
  # serializes with other authors but not with learners' FOR KEY SHARE, so
  # watch pings and submissions on ordinary blocks never wait for the save.
  def self.lock_for_authoring!(ids, exclusive: [])
    exclusive = Array(exclusive).map(&:to_i).to_set
    ids = (Array(ids).compact.map(&:to_i) + exclusive.to_a).uniq.sort
    ids.chunk_while { |a, b| exclusive.include?(a) == exclusive.include?(b) }.each do |run|
      where(id: run).order(:id).lock(exclusive.include?(run.first) ? "FOR UPDATE" : "FOR NO KEY UPDATE").pluck(:id)
    end
  end

  # Trims a pasted link and drops anything typed before its http(s)://.
  def self.normalized_video_url(url)
    return url if url.blank?

    normalized = url.to_s.strip
    protocol_start = normalized.index(/https?:\/\//i)
    protocol_start&.positive? ? normalized[protocol_start..] : normalized
  end

  # What a learner actually plays: the hosted upload when there is one,
  # otherwise the linked URL.
  def self.playable_media(s3_video_key, video_url)
    s3_video_key.presence || normalized_video_url(video_url).presence
  end

  def playable_media_replaced?
    return false unless persisted?

    before = self.class.playable_media(s3_video_key_in_database, video_url_in_database)
    before.present? && before != self.class.playable_media(s3_video_key, video_url)
  end

  def lock_against_learner_writes!
    self.class.lock_against_learner_writes!([ id ]) if persisted?
  end

  # Learner work recorded against each block: submissions, progress that moved
  # past "not started" or holds watch time, and retrieval-check attempts.
  # Returns { block_id => { submissions:, progress:, watched:, check_attempts: } }.
  # `enrollment_ids` (an id list or subquery) limits the counts to those
  # enrollments, for a viewer who may not count other cohorts' work
  # (StaffCohortScope). Without it, every learner's work counts: the write
  # paths that protect learner work always use the unscoped counts.
  def self.learner_evidence_for(block_ids, enrollment_ids: nil)
    ids = Array(block_ids).compact.map(&:to_i).uniq
    return {} if ids.empty?

    scoped = ->(relation) { enrollment_ids.nil? ? relation : relation.where(enrollment_id: enrollment_ids) }
    progresses = scoped.call(Progress.where(content_block_id: ids))
    submissions = scoped.call(Submission.where(content_block_id: ids)).group(:content_block_id).count
    progress = progresses.where(
      "progresses.status <> :not_started OR progresses.video_total_watched > 0 OR progresses.video_last_position > 0 OR progresses.watch_credit_at IS NOT NULL",
      not_started: Progress.statuses[:not_started]
    ).group(:content_block_id).count
    watched = progresses.where("progresses.video_total_watched > 0 OR progresses.video_last_position > 0 OR progresses.watch_credit_at IS NOT NULL")
      .group(:content_block_id).count
    attempts = scoped.call(KnowledgeCheckAttempt.joins(:knowledge_check).where(knowledge_checks: { content_block_id: ids }))
      .group("knowledge_checks.content_block_id").count
    ids.index_with do |id|
      { submissions: submissions[id].to_i, progress: progress[id].to_i, watched: watched[id].to_i, check_attempts: attempts[id].to_i }
    end
  end

  def self.learner_evidence?(counts)
    counts.present? && counts.values.any?(&:positive?)
  end

  # "3 submissions, 1 retrieval-check attempt" for messages about protected work.
  def self.describe_learner_evidence(counts)
    parts = []
    parts << ActionController::Base.helpers.pluralize(counts[:submissions], "submission") if counts[:submissions].to_i.positive?
    parts << ActionController::Base.helpers.pluralize(counts[:progress], "student progress record") if counts[:progress].to_i.positive?
    parts << ActionController::Base.helpers.pluralize(counts[:check_attempts], "retrieval-check attempt") if counts[:check_attempts].to_i.positive?
    parts << ActionController::Base.helpers.pluralize(counts[:helper_conversations], "hint helper conversation") if counts[:helper_conversations].to_i.positive?
    parts.join(", ")
  end

  REVIEW_REQUIRED_SUBMISSION_TYPES = %w[
    text_submission
    prework_github_sync
    repo_url_submission
    repo_and_live_url_submission
  ].freeze

  # What people see for this block: its own title, else its lesson's title.
  # Imported blocks often have no title of their own; never return a blank.
  def display_title(fallback: "your exercise")
    title.presence || lesson&.title.presence || fallback
  end

  def exercise_like?
    exercise? || code_challenge?
  end

  # Pass `school:` (FeatureSwitches.school) when resolving many blocks.
  def effective_submission_type(requires_github: false, feature_cohort: nil, school: nil)
    resolved = submission_type.presence || legacy_submission_type(requires_github: requires_github)
    if resolved == "prework_github_sync" && feature_cohort && !FeatureSwitches.for(cohort: feature_cohort, school: school)["github_sync"]
      "text_submission"
    else
      resolved
    end
  end

  def course_review_included?(cohort, type)
    course_review_work && exercise_like? && REVIEW_REQUIRED_SUBMISSION_TYPES.include?(type) &&
      %w[project check_card].include?(cohort[:review_offer])
  end

  def submission_type_for(enrollment, school: nil)
    config = (enrollment&.cohort&.settings || {}).dig("module_github_config", lesson.module_id.to_s) || {}
    effective_submission_type(requires_github: config["requires_github"] || false, feature_cohort: enrollment&.cohort, school: school)
  end

  # A video may accompany reviewed work or a retrieval check. Its watch metrics
  # must never replace the learning status recorded by that evidence.
  def evidence_controls_completion?(enrollment)
    (knowledge_check.present? && FeatureSwitches.for(cohort: enrollment&.cohort)["knowledge_checks"]) || REVIEW_REQUIRED_SUBMISSION_TYPES.include?(submission_type_for(enrollment))
  end

  def reset_video_progress!
    progresses.includes(enrollment: :cohort).find_each do |progress|
      attributes = { video_last_position: 0, video_total_watched: 0, video_duration: nil, completed_video_sections: {}, watch_credit_at: nil, watch_credit_fraction: 0, updated_at: Time.current }
      unless evidence_controls_completion?(progress.enrollment)
        attributes.merge!(status: Progress.statuses[:not_started], completed_at: nil)
      end
      progress.update_columns(attributes)
    end
  end

  def review_required?(requires_github: false)
    REVIEW_REQUIRED_SUBMISSION_TYPES.include?(effective_submission_type(requires_github: requires_github))
  end

  def github_sync_submission?(requires_github: false)
    effective_submission_type(requires_github: requires_github) == "prework_github_sync"
  end

  def live_url_required?(requires_github: false)
    effective_submission_type(requires_github: requires_github) == "repo_and_live_url_submission"
  end

  def student_work_block?
    exercise_like? || checkpoint?
  end

  # Checkpoints normally complete through a toggle or a retrieval check. A
  # checkpoint with an explicit reviewed submission type (the Python pilot's
  # weekly checkpoints) is graded work exactly like an exercise.
  def submission_checkpoint?
    checkpoint? && submission_type.present? && REVIEW_REQUIRED_SUBMISSION_TYPES.include?(submission_type) &&
      !submission_type_prework_github_sync?
  end

  def gradable_work_block?
    exercise_like? || submission_checkpoint?
  end

  def runner_config
    runner = submission_config.is_a?(Hash) ? submission_config["runner"] : nil
    runner.is_a?(Hash) ? runner : {}
  end

  # Records that this save was given a submission_config (the model's own
  # callbacks write the attribute directly). A save without one, such as a
  # filename-only PATCH, doesn't send the stored runner's paths.
  def submission_config=(value)
    @submission_config_sent = true
    super
  end

  # A reload discards unsaved attributes, so it also forgets that a
  # submission_config was assigned (a failed save keeps the flag otherwise).
  def reload(*)
    @submission_config_sent = false
    super
  end

  # A Python runner's one file, `{ "entry_path", "files" => [{ "path", "content" }] }`.
  # Exercises saved before the file format read as the block file name (or
  # main.py) holding starter_code. Nil for other languages.
  def python_runner_files
    return unless runner_config["language"] == "python"

    PythonRunnerFiles.read(filename: filename, runner: runner_config)
  end

  # True when the browser runner is on and has checks the grading screen runs.
  def runner_checks?
    runner_config["enabled"] == true && runner_config["checks"].is_a?(Array) && runner_config["checks"].any?
  end

  # The legacy source remains the block's watch-credit anchor. Old clients use
  # video_stream without a version id and receive the first version as well.
  def video_versions
    value = metadata.to_h["video_versions"]
    value.is_a?(Array) ? value : []
  end

  def optional_extra?
    (video? || recording?) && metadata.to_h["optional_extra"] == true
  end

  def video_version_keys(value = metadata)
    Array(value.to_h["video_versions"]).filter_map { |item| item["s3_video_key"] if item.is_a?(Hash) }.uniq
  end

  def removing_video_version_source?(new_metadata = metadata)
    (video_version_keys(metadata_in_database) - video_version_keys(new_metadata)).any?
  end

  def author_video_sections(raw_sections)
    @authored_video_sections = VideoSegmentSet.normalize_for_authoring(raw_sections)
    self.metadata = metadata.to_h.merge(
      "video_segments" => @authored_video_sections,
      "video_segments_version" => VideoSegmentSet::CURRENT_VERSION,
      "video_segments_review_method" => "staff_authored",
      "video_segments_reviewed_at" => Date.current.iso8601
    )
  end

  private

  def authored_video_sections_fit_duration
    return unless @authored_video_sections && s3_video_key.present? && s3_video_duration_seconds.to_i.positive?

    # Only the hosted anchor has a stored duration. Equivalent versions share
    # its section timeline, and staff must check any shorter alternate.
    @authored_video_sections.each do |section|
      next if section.fetch("end_seconds") <= s3_video_duration_seconds

      errors.add(:base, "Recording section \"#{section.fetch('label')}\" must end at or before the recording duration (#{s3_video_duration_seconds} seconds)")
    end
  end

  def clear_replaced_video_version_duration
    return unless persisted? && will_save_change_to_s3_video_key?

    self.metadata = metadata.to_h.except("video_versions_duration_seconds")
  end

  def establish_video_version_duration
    return if video_versions.empty? || s3_video_duration_seconds.present?

    seconds = metadata.to_h["video_versions_duration_seconds"]
    self.s3_video_duration_seconds = seconds if seconds.is_a?(Integer) && seconds.between?(1, 28_800)
  end

  def video_versions_are_valid
    raw = metadata.to_h["video_versions"]
    return if raw.nil? || raw == []

    unless (video? || recording?) && s3_video_key.present? && raw.is_a?(Array) && raw.length.between?(1, 8)
      errors.add(:metadata, "video versions need a hosted video block and between 1 and 8 versions")
      return
    end
    unless s3_video_duration_seconds.to_i.positive?
      errors.add(:metadata, "set the original video duration before adding versions")
    end
    ids = []
    raw.each do |item|
      unless item.is_a?(Hash) && item["id"].is_a?(String) && item["id"].match?(/\A[a-zA-Z0-9_-]{1,80}\z/) &&
          item["label"].is_a?(String) && item["label"].strip.length.between?(1, 40) && S3ObjectCleanup.managed_key?(item["s3_video_key"])
        errors.add(:metadata, "each video version needs a unique id, short label and managed video upload")
        next
      end
      ids << item["id"]
      next unless will_save_change_to_metadata?
      next if video_version_keys(metadata_in_database).include?(item["s3_video_key"]) || item["s3_video_key"] == s3_video_key
      next if verified_video_version_keys&.include?(item["s3_video_key"]) && ApplicationRecord.connection.transaction_open?

      problem = ApplicationRecord.transaction { S3ObjectCleanup.verify_attachment(item["s3_video_key"]) }
      errors.add(:metadata, "video version #{problem}") if problem
    end
    errors.add(:metadata, "video version ids must be unique") if ids.uniq.length != ids.length
    if persisted? && will_save_change_to_s3_video_key?
      errors.add(:metadata, "remove video versions before replacing the underlying video")
    end
  end

  def video_cleanup_options
    SchoolContext.enabled? ? { school_id: school_id } : {}
  end

  def cleanup_removed_video_versions
    return unless previous_changes.key?("metadata")

    old = previous_changes["metadata"].first
    (video_version_keys(old) - video_version_keys).each { |key| S3ObjectCleanup.delete_if_unreferenced(key, **video_cleanup_options) }
  end

  def preserve_learner_evidence
    lock_against_learner_writes!
    counts = guarded_learner_evidence
    return unless self.class.learner_evidence?(counts)

    errors.add(:base, "#{display_title(fallback: block_type.to_s.humanize)} has learner work (#{self.class.describe_learner_evidence(counts)}), so it can't be deleted")
    throw :abort
  end

  def type_change_preserves_learner_work
    lock_against_learner_writes!
    counts = guarded_learner_evidence
    return unless self.class.learner_evidence?(counts)

    previous = block_type_in_database.to_s.humanize
    errors.add(:block_type, "can't change: #{display_title(fallback: previous)} has learner work (#{self.class.describe_learner_evidence(counts)})")
  end

  # Learner work plus study helper conversations, which also keep a block
  # from being deleted or changing type. Called under the block lock that
  # TurnRecorder's FOR KEY SHARE waits on, so a conversation saved first is
  # seen and one saved later waits for this change.
  def guarded_learner_evidence
    counts = self.class.learner_evidence_for([ id ])[id]
    counts.merge(helper_conversations: StudyHelperThread.where(school_id: school_id, curriculum_id: curriculum_id, content_block_id: id).count)
  end

  def delete_stored_video
    ([ s3_video_key ] + video_version_keys).compact.uniq.each { |key| S3ObjectCleanup.delete_if_unreferenced(key, **video_cleanup_options) }
  end

  def stored_video_object_is_attachable
    S3ObjectCleanup.validate_attachment(self, :s3_video_key, verified_key: verified_s3_video_key)
  end

  # Watch progress belongs to the media it was earned on. Carrying it over to
  # replacement media would let old credit complete a video nobody watched,
  # so a replacement on a block with student progress either resets it (the
  # author confirmed) or is refused. The block is locked first, so a watch
  # ping can't land between this check and the reset.
  def media_replacement_respects_watch_progress
    @reset_watch_progress_on_save = false
    lock_against_learner_writes!
    return unless self.class.learner_evidence_for([ id ])[id][:progress].positive?

    if ActiveModel::Type::Boolean.new.cast(confirm_watch_reset) == true
      @reset_watch_progress_on_save = true
    else
      errors.add(:base, WATCH_RESET_REQUIRED_MESSAGE)
    end
  end

  def reset_watch_progress_on_save?
    @reset_watch_progress_on_save == true
  end

  def reset_watch_progress_for_replaced_media
    @reset_watch_progress_on_save = false
    reset_video_progress!
  end

  def deactivate_check_policies_if_non_exercise
    return if exercise_like?

    exercise_check_policies.active.update_all(active: false, updated_at: Time.current)
  end

  # Trims the runner's text fields and drops empty optional ones, so a null or
  # blank starter and a null or empty check list read the same as none. Values
  # keep their JSON types: anything else is left for submission_runner_is_valid
  # to refuse ("true" is not a boolean).
  def normalize_submission_runner
    return unless submission_config.is_a?(Hash)

    config = submission_config.deep_stringify_keys
    runner = config["runner"]
    return self[:submission_config] = config unless runner.is_a?(Hash)

    runner = without_empty_runner_fields(runner)
    runner["language"] = runner["language"].strip.downcase if runner["language"].is_a?(String)
    if runner["checks"].is_a?(Array)
      runner["checks"] = runner["checks"].map do |check|
        next check unless check.is_a?(Hash)

        check.to_h { |key, value| [ key, %w[id name].include?(key) && value.is_a?(String) ? value.strip : value ] }
      end
    end
    # The one-file format's keys, on Python runners only: Ruby and JavaScript
    # validate them exactly as before (unsupported settings).
    if runner["language"] == "python"
      runner["entry_path"] = PythonRunnerFiles.trim(runner["entry_path"]) if runner["entry_path"].is_a?(String)
      runner.delete("entry_path") if runner.key?("entry_path") && PythonRunnerFiles.blank?(runner["entry_path"])
      runner.delete("files") if runner.key?("files") && runner["files"].nil?
      if runner["files"].is_a?(Array)
        runner["files"] = runner["files"].map do |file|
          file.is_a?(Hash) && file["path"].is_a?(String) ? file.merge("path" => PythonRunnerFiles.trim(file["path"])) : file
        end
      end
    end
    # Old mobile editors replace unknown languages with Ruby on every save.
    # Compare stored and submitted settings with the same empty-field rules.
    if runner_without_code(runner) == { "enabled" => false, "language" => "ruby" } && !config.key?("confirm_python_change_to")
      stored = submission_config_in_database
      previous = stored["runner"] if stored.is_a?(Hash)
      if previous.is_a?(Hash) && runner_without_code(previous) == { "enabled" => false, "language" => "python" }
        runner["language"] = "python"
      end
    end
    self[:submission_config] = config.merge("runner" => runner)
  end

  # Keeps a Python runner's file name, entry_path, files[0] and starter_code
  # equal (PythonRunnerFiles.map), or records why the save is refused. Only a
  # runner whose other settings are valid is mapped; anything else is left
  # for submission_runner_is_valid to report.
  def map_python_runner_files
    @python_runner_file_errors = []
    runner = runner_config
    return unless runner["language"] == "python" && submission_config["runner"].is_a?(Hash)
    return if (runner.keys - RUNNER_KEYS - RUNNER_PYTHON_FILE_KEYS).any?
    return if PythonRunnerFiles.shape_errors(runner).any?
    return if runner.key?("starter_code") && !(runner["starter_code"].is_a?(String) && runner["starter_code"].length <= RUNNER_STARTER_CODE_MAX)

    previous = submission_config_in_database
    previous_runner = previous.is_a?(Hash) && previous["runner"].is_a?(Hash) && previous["runner"]["language"] == "python" ? previous["runner"] : nil
    # When the save didn't send the runner, its stored paths weren't sent
    # either: they follow the block file name, and the code and checks stay.
    runner = runner.except("entry_path", "files") if persisted? && !@submission_config_sent
    result = PythonRunnerFiles.map(filename: filename, runner: runner, previous_runner: persisted? ? previous_runner : nil)
    if result.ok?
      self.filename = result.filename if result.filename != filename
      self[:submission_config] = submission_config.merge("runner" => result.runner)
    else
      @python_runner_file_errors = result.errors
    end
  end

  def without_empty_runner_fields(runner)
    runner = runner.dup
    runner.delete("starter_code") if runner["starter_code"].nil? || runner["starter_code"] == ""
    runner.delete("checks") if runner["checks"].nil? || runner["checks"] == []
    runner
  end

  # A runner's settings without its code: also drops the one-file format's
  # keys when its file is empty, as they are then derived from the file name.
  def runner_without_code(runner)
    runner = without_empty_runner_fields(runner)
    files = runner["files"]
    empty_file = files.is_a?(Array) && files.length == 1 && files.first.is_a?(Hash) && files.first["content"].to_s.empty?
    empty_file ? runner.except("entry_path", "files") : runner
  end

  # Older mobile editors write Ruby for any language they don't recognize.
  # Reject the whole edit so incompatible starter code and checks aren't saved either.
  def python_runner_change_confirmed
    return unless python_change_unconfirmed?

    errors.add(:submission_config, "uses Python. Change the runner language in the web lesson editor.")
  end

  def python_change_unconfirmed?
    return false unless persisted?

    previous = submission_config_in_database
    return false unless previous.is_a?(Hash) && previous["runner"].is_a?(Hash) && previous["runner"]["language"] == "python"
    language = runner_config["language"]
    return false if language == "python"

    !(RUNNER_LANGUAGES.include?(language) && submission_config["confirm_python_change_to"] == language)
  end

  def discard_runner_confirmation
    return unless submission_config.is_a?(Hash)

    self[:submission_config] = submission_config.except("confirm_python_change_to") if submission_config.key?("confirm_python_change_to")
  end

  def submission_runner_is_valid
    unless submission_config.is_a?(Hash)
      errors.add(:submission_config, "must be an object")
      return
    end
    return unless submission_config.key?("runner")

    runner = submission_config["runner"]
    unless runner.is_a?(Hash)
      errors.add(:submission_config, "runner must be an object")
      return
    end
    # A reserved key, on the runner or a check, is the save's only message:
    # the rest of a manifest entry from a later release isn't judged yet.
    checks = runner["checks"].is_a?(Array) ? runner["checks"] : []
    if runner.keys.intersect?(RUNNER_RESERVED_KEYS) || checks.any? { |check| check.is_a?(Hash) && check.keys.intersect?(RUNNER_RESERVED_KEYS) }
      errors.add(:base, RUNNER_RESERVED_MESSAGE)
      return
    end
    python = runner["language"] == "python"
    unknown = runner.keys - RUNNER_KEYS - (python ? RUNNER_PYTHON_FILE_KEYS : [])
    # A phone editor converting Python echoes the file keys; that save is
    # refused by python_runner_change_confirmed alone.
    unknown -= RUNNER_PYTHON_FILE_KEYS if python_change_unconfirmed?
    errors.add(:submission_config, "runner has unsupported settings: #{unknown.join(', ')}") if unknown.any?
    if python
      PythonRunnerFiles.shape_errors(runner).each { |message| errors.add(:submission_config, message) }
      Array(@python_runner_file_errors).each { |message| errors.add(:base, message) }
    end
    if runner.key?("enabled") && ![ true, false ].include?(runner["enabled"])
      errors.add(:submission_config, "runner enabled must be true or false")
    end
    if runner.key?("language") && !RUNNER_LANGUAGES.include?(runner["language"])
      errors.add(:submission_config, "runner language must be ruby, javascript or python")
    end
    if runner.key?("starter_code")
      starter = runner["starter_code"]
      if !starter.is_a?(String)
        errors.add(:submission_config, "runner starter code must be text")
      elsif starter.length > RUNNER_STARTER_CODE_MAX
        errors.add(:submission_config, "runner starter code must be #{RUNNER_STARTER_CODE_MAX.to_fs(:delimited)} characters or fewer")
      end
    end
    runner_checks_are_valid(runner["checks"]) if runner.key?("checks")
  end

  def runner_checks_are_valid(checks)
    unless checks.is_a?(Array)
      errors.add(:submission_config, "runner checks must be a list")
      return
    end
    if checks.length > RUNNER_MAX_CHECKS
      errors.add(:submission_config, "runner can have at most #{RUNNER_MAX_CHECKS} checks")
      return
    end
    checks.each_with_index do |check, index|
      label = "runner check #{index + 1}"
      unless check.is_a?(Hash) && (check.keys - RUNNER_CHECK_KEYS).empty?
        errors.add(:submission_config, "#{label} must have only an id, name and code")
        next
      end
      { "id" => RUNNER_CHECK_ID_MAX, "name" => RUNNER_CHECK_NAME_MAX, "code" => RUNNER_CHECK_CODE_MAX }.each do |key, max|
        value = check[key]
        if !value.is_a?(String) || value.strip.empty?
          errors.add(:submission_config, "#{label} needs a #{key == 'code' ? 'check code' : key}")
        elsif value.length > max
          errors.add(:submission_config, "#{label} #{key == 'code' ? 'code' : key} must be #{max.to_fs(:delimited)} characters or fewer")
        end
      end
    end
    ids = checks.filter_map { |check| check["id"] if check.is_a?(Hash) && check["id"].is_a?(String) }
    errors.add(:submission_config, "runner check ids must be unique") if ids.uniq.length != ids.length
  end

  def normalize_video_url
    return if video_url.blank?

    self.video_url = self.class.normalized_video_url(video_url)
  end

  def video_url_is_http
    return if video_url.blank?

    uri = URI.parse(video_url)
    return if %w[http https].include?(uri.scheme&.downcase) && uri.host.present?

    errors.add(:video_url, "must be a valid http or https URL")
  rescue URI::InvalidURIError
    errors.add(:video_url, "must be a valid http or https URL")
  end

  def detach_content_redirects
    ContentRedirect.where(new_content_block_id: id).update_all(new_content_block_id: nil)
  end

  def rubric_matches_curriculum
    return if rubric.nil?

    same_curriculum = rubric.curriculum_id == lesson&.curriculum_module&.curriculum_id
    same_school = school_id.nil? || rubric.school_id == school_id
    return if same_curriculum && same_school

    errors.add(:rubric, "must belong to the lesson curriculum")
  end

  def rubric_change_preserves_recorded_results
    return unless will_save_change_to_rubric_id?
    return unless submissions.joins(:submission_criterion_results).exists?

    errors.add(:rubric, "cannot be changed after criterion feedback has been recorded")
  end

  def legacy_submission_type(requires_github: false)
    return "manual_complete" unless exercise_like?
    return "prework_github_sync" if requires_github && filename.present?
    return "text_submission" if lesson&.requires_submission?
    return "prework_github_sync" if filename.present? && lesson&.curriculum_module&.prework?

    "manual_complete"
  end

  def reset_study_helper_setting_if_non_exercise
    return unless persisted? && will_save_change_to_block_type? && !exercise_like?
    return if will_save_change_to_study_helper_setting? || study_helper_setting_not_set?

    self.study_helper_setting = :not_set
  end

  def study_helper_setting_allowed_for_block_type
    return if exercise_like? || study_helper_setting_not_set?
    return unless self.class.study_helper_settings.key?(study_helper_setting.to_s)

    errors.add(:study_helper_setting, "is only available for exercise and code challenge blocks")
  end

  def audit_study_helper_setting_change
    SchoolAuditLedger.content_block_study_helper_setting_saved(self)
  end

  # Only a new mark is checked. A marked block whose type later changes keeps
  # its mark, so the study helper checks still find it and refuse it (it can't
  # be No AI help) instead of the course silently losing its final project.
  def study_helper_final_project_allowed_for_block_type
    return unless study_helper_final_project && will_save_change_to_study_helper_final_project?
    return if exercise_like?

    errors.add(:study_helper_final_project, "can only mark an exercise or code challenge block")
  end

  def audit_study_helper_final_project_change
    SchoolAuditLedger.content_block_study_helper_final_project_saved(self)
  end

  def course_review_work_allowed_for_block_type
    return unless course_review_work && will_save_change_to_course_review_work?

    if !exercise_like?
      errors.add(:course_review_work, "can only mark an exercise or code challenge block")
    elsif persisted? && !review_required?(requires_github: true) # Copies keep the source's mark.
      errors.add(:course_review_work, "can only mark work students submit. Choose how students submit this block first")
    end
  end

  # The mark names work a student submits, so it goes when the block stops
  # being an exercise. The change is audited like any other.
  def clear_course_review_work_if_non_exercise
    return unless persisted? && course_review_work && will_save_change_to_block_type? && !exercise_like?

    self.course_review_work = false
  end

  def audit_course_review_work_change
    SchoolAuditLedger.content_block_course_review_work_saved(self)
  end
end
