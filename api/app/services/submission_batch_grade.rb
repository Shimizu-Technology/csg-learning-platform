# Batch approval (POST /api/v1/submissions/batch_grade): one passing grade for
# several ungraded latest attempts, each saved exactly as a single review
# saves it (SubmissionGradeWriter).
#
# Only Pass (on Pass / Redo curricula) and B (on A / B / C / Redo) are allowed:
# Redo needs feedback written for that student, and A or C is a judgement on
# one piece of work. Rubric exercises are graded one at a time so every
# criterion is rated.
#
# Lock order is the canonical one (Curriculum.lock_for_content!), taken for the
# whole batch in ascending id order at each level:
#   1. curricula FOR SHARE (a scale change waits, or this reads the new scale),
#   2. users FOR SHARE: the learners and the viewer (a certificate references the
#      viewer, and its cohort email trigger the learner),
#   3. cohorts FOR SHARE (a certificate trigger's cohort),
#   4. enrollments FOR NO KEY UPDATE (the learning write guard),
#   5. content_blocks FOR SHARE (authoring edits wait, or this sees the new version/rubric),
#   6. submissions FOR NO KEY UPDATE.
# Every item is then checked under those locks. An item that fails a check is
# skipped with a reason; the others are graded. Notifications and post-commit
# work run after the transaction commits.
class SubmissionBatchGrade
  MAX_ITEMS = 50
  GRADES = %w[P B].freeze
  GRADE_INVALID = "Batch approval only supports Pass or B grades. Grade Redo, A, or C individually.".freeze
  NONE_GRADED = "None of the selected submissions could be approved.".freeze

  # Unknown ids and ids outside the viewer's cohorts read the same, so a
  # skipped reason never reveals that a submission exists.
  REASONS = {
    "not_found" => "Submission not found.",
    "superseded" => "A newer attempt was submitted. Review the latest attempt.",
    "already_graded" => "This submission was already graded.",
    "stale" => "This submission changed after you opened it. Reload and review it again.",
    "content_moved" => "This exercise moved to its cohort's own copy. Reload and review it again.",
    "exercise_changed" => "This exercise changed after you loaded it. Reload and review it again.",
    "learning_state_reset" => "This student's class progress was restarted. Reload and review it again.",
    "off_scale" => "This course's grading scale doesn't use that grade. Reload and review it again.",
    "rubric" => "Requires individual rubric grading."
  }.freeze

  ITEM_KEYS = %w[submission_id base_submission_updated_at expected_content_block_id expected_content_block_updated_at].freeze

  # expected_content_block_id is the exercise the reviewer saw (a cohort copy remaps it), and
  # expected_content_block_updated_at its version (an edit to its checks or rubric changes it).
  Item = Data.define(:submission_id, :base_updated_at, :content_block_id, :content_block_updated_at)

  class Invalid < StandardError; end

  # Raises Invalid with a message for a 422 when the request itself is malformed.
  def self.parse_items(raw)
    raise Invalid, "Choose at least one submission to approve." unless raw.is_a?(Array) && raw.any?
    raise Invalid, "Approve at most #{MAX_ITEMS} submissions at a time." if raw.length > MAX_ITEMS

    items = raw.map do |entry|
      entry = entry.to_unsafe_h if entry.respond_to?(:to_unsafe_h)
      raise Invalid, "Each item needs a submission_id and base_submission_updated_at." unless entry.is_a?(Hash)
      raise Invalid, "Each item may only have #{ITEM_KEYS.to_sentence}." unless (entry.keys.map(&:to_s) - ITEM_KEYS).empty?

      id = entry["submission_id"]
      raise Invalid, "Each submission_id must be a positive integer." unless id.is_a?(Integer) && id.positive?

      base = iso8601(entry["base_submission_updated_at"])
      raise Invalid, "Each base_submission_updated_at must be an ISO 8601 timestamp." unless base

      block_id = entry["expected_content_block_id"]
      raise Invalid, "Each expected_content_block_id must be a positive integer." unless block_id.is_a?(Integer) && block_id.positive?

      block_version = nil
      unless entry["expected_content_block_updated_at"].nil?
        block_version = iso8601(entry["expected_content_block_updated_at"])
        raise Invalid, "Each expected_content_block_updated_at must be an ISO 8601 timestamp." unless block_version
      end

      Item.new(submission_id: id, base_updated_at: base, content_block_id: block_id, content_block_updated_at: block_version)
    end
    raise Invalid, "Each submission can appear only once." if items.map(&:submission_id).uniq.length != items.length

    items
  end

  def self.iso8601(value)
    Time.iso8601(value) if value.is_a?(String)
  rescue ArgumentError
    nil
  end

  def initialize(viewer:, grade:, feedback:, items:, request_started_at:, school_features: nil, context: SchoolContext.current)
    @viewer = viewer
    @grade = grade
    @feedback = Submission.blank_feedback?(feedback) ? nil : feedback
    @items = items
    @request_started_at = request_started_at
    @scoped = SchoolContext.enabled?
    @context = context if @scoped && context&.for_user?(viewer)
    @school_features = school_features || (@scoped ? FeatureSwitches.for_setting(SchoolSetting.for_context(@context)) : FeatureSwitches.school(read_only: true))
    @scope = StaffCohortScope.new(viewer, context: @context)
    @skipped = {}
  end

  def call
    raise SchoolContext::Denied if @scoped && !@context&.staff?

    writers = []
    graded = []
    ApplicationRecord.uncached do
      preflight_school_batch! if @scoped
      candidates = read_candidates
      next if candidates.empty?

      Submission.transaction do
        scales = curriculum_scope.where(id: candidates.values.map { |row| row[:curriculum_id] }.uniq.sort).order(:id)
          .lock("FOR SHARE").pluck(:id, :grading_scale).to_h
        @locked_user_ids = User.where(id: (candidates.values.map { |row| row[:user_id] } << @viewer.id).uniq)
          .order(:id).lock("FOR SHARE").pluck(:id).to_set
        @locked_cohort_ids = Cohort.where(id: candidates.values.map { |row| row[:cohort_id] }.uniq)
          .order(:id).lock("FOR SHARE").pluck(:id).to_set
        enrollments = enrollment_scope.includes(:cohort).where(id: candidates.values.map { |row| row[:enrollment_id] }.uniq.sort)
          .order(:id).lock("FOR NO KEY UPDATE").index_by(&:id)
        # Lock only the current content blocks of scoped candidates (never client-supplied ids)
        # in canonical order (Curriculum -> Enrollment -> ContentBlock -> Submission) so an authoring
        # edit (FOR NO KEY UPDATE / FOR UPDATE) cannot commit between the version check and grading.
        block_ids = candidates.values.map { |row| row[:current_content_block_id] }.compact.uniq.sort
        blocks = content_block_scope.includes(lesson: { curriculum_module: :curriculum })
          .where(id: block_ids).order(:id).lock("FOR SHARE").index_by(&:id)
        submissions = submission_scope
          .includes(:user, :submission_grade_suggestion, enrollment: :cohort)
          .where(id: candidates.keys.sort).order(:id).lock("FOR NO KEY UPDATE").to_a
        latest_ids = Submission.latest_attempt_ids_for(submissions, scope: submission_scope)
        found = submissions.index_by(&:id)

        candidates.keys.sort.each do |id|
          submission = found[id]
          reason = submission ? skip_reason(submission, candidates.fetch(id), scales, enrollments, blocks, latest_ids) : "not_found"
          next skip!(id, reason) if reason

          # The locked enrollment and content block carry the guard state just checked.
          submission.enrollment = enrollments.fetch(submission.enrollment_id)
          submission.association(:content_block).target = blocks.fetch(submission.content_block_id)
          writer = SubmissionGradeWriter.new(submission: submission, grader: @viewer, school_features: @school_features, context: @context).prepare(@grade)
          writer.record!(grade: @grade, feedback: @feedback, grading_scale: scales.fetch(candidates.fetch(id)[:curriculum_id]),
            evaluate_completion: false)
          writers << writer
          # What this batch wrote, before any later delivery step reloads the row.
          graded << { submission_id: submission.id, user_id: submission.user_id, user_name: submission.user.full_name, grade: submission.grade,
            graded_at: submission.graded_at.iso8601(6), updated_at: submission.updated_at.iso8601(6) }
        end

        # Once per learner, after all of their grades: the same check a single grade runs. The
        # users, cohorts and enrollment are already locked above, so certificates take no new lock,
        # and the enrollments were read under those locks (no re-read, as before).
        writers.map { |writer| writer.submission.enrollment }.uniq(&:id).sort_by(&:id).each do |enrollment|
          CourseCompletion.evaluate!(enrollment, actor: @viewer, locked: true, prelocked: true, reread: false)
        end
      end
    end

    # After commit, one submission's notification failing never stops the others or the response.
    writers.each do |writer|
      writer.deliver!
    rescue StandardError => error
      Rails.logger.error("Batch grade delivery failed for submission #{writer.submission.id}: #{error.class}: #{error.message}")
    end
    { graded: graded, skipped: @items.filter_map { |item| @skipped[item.submission_id] } }
  end

  private

  def submission_scope = @scoped ? @context.scope(Submission) : Submission.all
  def enrollment_scope = @scoped ? Enrollment.for_school(context: @context) : Enrollment.all
  def curriculum_scope = @scoped ? @context.scope(Curriculum) : Curriculum.all
  def content_block_scope = @scoped ? @context.scope(ContentBlock) : ContentBlock.all

  # Reject a mixed-school (or unowned/missing) batch atomically before locking,
  # grading, or notifying anyone. Foreign and nonexistent IDs answer alike (404).
  def preflight_school_batch!
    requested_submission_ids = @items.map(&:submission_id).uniq
    owned_submission_count = submission_scope
      .where(id: requested_submission_ids)
      .where(enrollment_id: enrollment_scope.select(:id))
      .where(content_block_id: content_block_scope.select(:id))
      .count
    raise ActiveRecord::RecordNotFound unless owned_submission_count == requested_submission_ids.size

    requested_block_ids = @items.map(&:content_block_id).uniq
    owned_block_count = content_block_scope.where(id: requested_block_ids).count
    raise ActiveRecord::RecordNotFound unless owned_block_count == requested_block_ids.size
  end

  # Metadata for the items the viewer may grade (read without the query cache,
  # like everything here, so ids moved by a cohort copy are seen). Everything
  # is checked again under the locks.
  def read_candidates
    by_id = @items.index_by(&:submission_id)
    rows = submission_scope.joins(:enrollment, content_block: { lesson: :curriculum_module })
      .where(id: by_id.keys)
    rows = rows.where(enrollment_id: enrollment_scope.select(:id), content_block_id: content_block_scope.select(:id)) if @scoped
    rows = rows.pluck("submissions.id", "submissions.enrollment_id", "enrollments.cohort_id", "modules.curriculum_id", "submissions.content_block_id",
      "enrollments.user_id")
    candidates = rows.select { |_, _, cohort_id, _, _, _| @scope.visible?(cohort_id) }.to_h do |id, enrollment_id, cohort_id, curriculum_id, current_block_id, user_id|
      item = by_id.fetch(id)
      [ id, { enrollment_id: enrollment_id, cohort_id: cohort_id, user_id: user_id, curriculum_id: curriculum_id, current_content_block_id: current_block_id,
              base_updated_at: item.base_updated_at, content_block_id: item.content_block_id,
              content_block_updated_at: item.content_block_updated_at } ]
    end
    @items.each { |item| skip!(item.submission_id, "not_found") unless candidates.key?(item.submission_id) }
    candidates
  end

  def skip_reason(submission, candidate, scales, enrollments, blocks, latest_ids)
    enrollment = enrollments[submission.enrollment_id]
    return "not_found" unless enrollment && submission.enrollment_id == candidate[:enrollment_id] && @scope.visible?(enrollment.cohort_id)
    return "not_found" if @scoped && (submission.user_id != enrollment.user_id || submission.curriculum_id != enrollment.curriculum_id)

    # Moved since it was read: its learner or cohort was not locked before the enrollment.
    return "stale" unless @locked_user_ids.include?(enrollment.user_id) && @locked_cohort_ids.include?(enrollment.cohort_id)

    stale = enrollment.stale_learning_write(request_started_at: @request_started_at)
    return stale.code == "content_moved" ? "content_moved" : "learning_state_reset" if stale
    block = blocks[submission.content_block_id]
    return "content_moved" unless block
    # A cohort copy moved this work to its own curriculum after it was read:
    # the scale locked above is the wrong one.
    return "content_moved" unless block.lesson.curriculum_module.curriculum_id == candidate[:curriculum_id]
    # A cohort copy finished between loading the review and approving it: the block was remapped.
    return "content_moved" unless submission.content_block_id == candidate[:content_block_id]
    return "exercise_changed" if candidate[:content_block_updated_at] && block.updated_at != candidate[:content_block_updated_at]
    return "off_scale" unless Curriculum.grades_for_scale(scales.fetch(candidate[:curriculum_id])).include?(@grade)
    return "superseded" unless latest_ids[submission.attempt_key] == submission.id
    return "already_graded" unless submission.grade.nil?
    return "stale" unless submission.updated_at == candidate[:base_updated_at]

    "rubric" unless block.rubric_id.nil?
  end

  def skip!(id, code)
    @skipped[id] ||= { submission_id: id, code: code, reason: REASONS.fetch(code) }
  end
end
