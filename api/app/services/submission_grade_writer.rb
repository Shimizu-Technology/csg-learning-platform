# Saves one grade. The single review (PATCH /submissions/:id/grade) and batch
# approval (POST /submissions/batch_grade) both write through here, so the two
# never record a grade differently.
#
# `record!` runs inside the caller's transaction, after the caller has taken
# the canonical locks (curriculum FOR SHARE, then the enrollment, then the
# submission) and checked the attempt is still the latest, unchanged and on
# the locked scale. `deliver!` runs after that transaction commits: email,
# notification jobs and legacy GitHub issue calls never run under the locks.
class SubmissionGradeWriter
  class InvalidSuggestionDecision < StandardError; end
  class BoundaryViolation < StandardError; end

  attr_reader :submission, :grade_notification_intent

  def initialize(submission:, grader:, school_features: nil, context: SchoolContext.current)
    @submission = submission
    @grader = grader
    @scoped = SchoolContext.enabled?
    @context = context if @scoped && context&.for_user?(grader)
    @school_features = school_features || (@scoped ? FeatureSwitches.for_setting(SchoolSetting.for_context(@context)) : FeatureSwitches.school(read_only: true))
    enrollment = submission.enrollment
    # TODO(hafa-w2-pr8): route school-scoped GitHub issue delivery through slice 8's provider service.
    @use_v2_issue_delivery = !@scoped && GithubIssueDeliveryPlanner.enabled_for?(enrollment&.cohort, school: @school_features)
    @suggestions_enabled = GithubGradeSuggestionEvaluator.enabled_for?(enrollment&.cohort, school: @school_features)
  end

  # A Redo posts to GitHub only by the same rule that warned the grader (UX-1).
  # Read before any lock: it may look up the repository binding.
  def prepare(grade)
    # TODO(hafa-w2-pr8): delegate school-scoped Redo GitHub route checks to slice 8's provider service.
    @redo_issue_route = (!@scoped && grade == "R") ? GithubIssueService.redo_issue_route(submission) : nil
    self
  end

  # `evaluate_completion: false` lets a batch evaluate each enrollment's course
  # completion once, after every one of its grades is written.
  def record!(grade:, feedback:, grading_scale:, criterion_results: nil, suggestion_decision: nil,
    override_reason_provided: false, override_reason: nil, evaluate_completion: true)
    enrollment = submission.enrollment
    verify_scoped_ownership!(enrollment) if @scoped
    redo_grade = grade == "R"

    rubric_snapshot_id = verified_rubric_snapshot_id(criterion_results) if @scoped
    submission.submission_criterion_results.destroy_all unless criterion_results.nil?

    graded_at = Time.current
    if @scoped
      # Preserve distinct versions even when the database clock precision or
      # the application clock would otherwise give two grades the same time.
      previous_version = [ submission.updated_at, submission.graded_at ].compact.max
      graded_at = [ graded_at, previous_version + Rational(1, 1_000_000) ].max
    end
    attrs = { grade: grade, feedback: feedback, graded_by_id: @grader.id, graded_at: graded_at }
    attrs[:updated_at] = graded_at if @scoped
    if @scoped
      attrs[:rubric_id] = rubric_snapshot_id
    elsif !criterion_results.nil? && submission.has_attribute?(:rubric_id) && submission.school_id.present?
      attrs[:rubric_id] = submission.content_block.rubric_id
    end
    submission.update!(attrs)

    unless criterion_results.nil?
      criterion_results.each do |result|
        row = submission.submission_criterion_results.new(result)
        if @scoped
          row.school_id = submission.school_id
          row.rubric_id = submission.rubric_id
        end
        row.save!
      end
    end

    progress = Progress.find_or_initialize_by(enrollment: enrollment, user_id: submission.user_id, content_block_id: submission.content_block_id)
    progress.update!(status: redo_grade ? :in_progress : :completed)
    ActivityEvent.record!(event_type: "submission_graded", actor: @grader,
      subject_user: submission.user, cohort: enrollment&.cohort, record: submission)
    CourseCompletion.evaluate!(enrollment, actor: @grader) if evaluate_completion && !redo_grade

    if @scoped
      @grade_notification_intent = SubmissionGradeNotificationIntent.record_for_grade!(
        submission: submission,
        redo_email: redo_grade
      )
    end

    if @suggestions_enabled
      record_suggestion_decision!(grading_scale: grading_scale, grade: grade, requested_decision: suggestion_decision,
        override_reason_provided: override_reason_provided, override_reason: override_reason)
    end

    if @use_v2_issue_delivery && (!redo_grade || @redo_issue_route == :v2)
      GithubIssueDeliveryPlanner.record!(submission: submission, grade: submission.grade, feedback: submission.feedback)
    elsif @use_v2_issue_delivery && redo_grade
      # This Redo stays in Learn; an earlier queued Redo (with older feedback) must not
      # post later if the repository is verified after all.
      GithubIssueDeliveryPlanner.obsolete_pending!(enrollment_id: submission.enrollment_id, content_block_id: submission.content_block_id)
    end
    submission
  end

  def deliver!
    submission.association(:submission_grade_suggestion).reset if @suggestions_enabled
    redo_grade = submission.grade == "R"
    if @scoped
      SubmissionGradeNotificationIntent.enqueue!(@grade_notification_intent)
      return submission
    end

    if redo_grade
      NotificationEmailService.send_redo_notification(user: submission.user, submission: submission, feedback: submission.feedback)
    end
    SubmissionNotificationJob.perform_later("graded", submission.id, submission.graded_at.iso8601(6))

    if @use_v2_issue_delivery
      submission.association(:github_issue_deliveries).reset
    else
      deliver_legacy_github_issue!(redo_grade: redo_grade)
    end
    submission
  end

  private

  # TODO(hafa-w2-pr8): delegate school-scoped GitHub issue posting to slice 8's provider service.
  def deliver_legacy_github_issue!(redo_grade:)
    return if @scoped

    token = ENV["GITHUB_ORGANIZATION_ADMIN_TOKEN"]
    if token.present? && (!redo_grade || @redo_issue_route == :legacy)
      GithubIssueService.handle_grade(submission: submission, grade: submission.grade, feedback: submission.feedback, token: token)
      submission.reload
    end
  end

  def verify_scoped_ownership!(enrollment)
    raise SchoolContext::Denied unless @context&.staff?

    block = submission.content_block
    unless @context.owns?(submission) && @context.owns?(enrollment) && @context.owns?(block)
      raise BoundaryViolation, "Submission does not belong to the selected school"
    end
    unless submission.user_id == enrollment.user_id
      raise BoundaryViolation, "Submission learner does not match the enrollment"
    end
    unless submission.curriculum_id == enrollment.curriculum_id && block.curriculum_id == enrollment.curriculum_id
      raise BoundaryViolation, "Submission curriculum does not match the enrollment"
    end
  end

  def verified_rubric_snapshot_id(criterion_results)
    rubric_id = submission.rubric_id || submission.content_block.rubric_id
    return nil if rubric_id.nil? && criterion_results.blank?

    rubric = rubric_id && @context.scope(Rubric).find_by(id: rubric_id, curriculum_id: submission.curriculum_id)
    raise ActiveRecord::RecordInvalid.new(submission) unless rubric

    criterion_ids = Array(criterion_results).map { |entry| entry[:rubric_criterion_id].to_i }.uniq
    matched = @context.scope(RubricCriterion)
      .where(id: criterion_ids, rubric_id: rubric.id, curriculum_id: submission.curriculum_id)
      .count
    raise ActiveRecord::RecordInvalid.new(submission) unless matched == criterion_ids.size

    rubric.id
  end

  def record_suggestion_decision!(grading_scale:, grade:, requested_decision:, override_reason_provided:, override_reason:)
    suggestion_scope = @scoped ? @context.scope(SubmissionGradeSuggestion) : SubmissionGradeSuggestion
    suggestion = suggestion_scope.lock.find_by(submission_id: submission.id)
    if suggestion.nil?
      if requested_decision.present? && requested_decision != "dismissed"
        raise InvalidSuggestionDecision, "Suggestion decision does not match the saved grade and suggestion state."
      end
      return
    end

    policy_scope = @scoped ? @context.scope(ExerciseCheckPolicy).where(curriculum_id: submission.curriculum_id) : ExerciseCheckPolicy
    active_policy = policy_scope.active.find_by(content_block_id: submission.content_block_id)
    stale = suggestion.stale_for?(
      active_policy: active_policy,
      latest_submission_id: submission.id,
      submission_commit_sha: submission.commit_sha,
      grading_scale: grading_scale
    )

    computed_decision = if stale
      nil
    elsif (suggested = SubmissionGradeSuggestion::GRADE_FOR_OUTCOME[suggestion.outcome])
      grade == suggested ? "accepted" : "overridden"
    elsif suggestion.outcome == "review_for_redo"
      grade == "R" ? "accepted" : "overridden"
    end

    if requested_decision.present? && requested_decision != "dismissed" && requested_decision != computed_decision
      raise InvalidSuggestionDecision, "Suggestion decision does not match the saved grade and suggestion state."
    end

    timestamp = submission.graded_at || Time.current

    if stale && requested_decision != "dismissed"
      if suggestion.decision.present?
        archived_evidence = (suggestion.evidence || {}).deep_dup
        archived_evidence["prior_decision"] = {
          "decision" => suggestion.decision,
          "override_reason" => suggestion.override_reason,
          "decided_by_id" => suggestion.decided_by_id,
          "decided_at" => suggestion.decided_at&.iso8601(6),
          "prior_outcome" => suggestion.outcome,
          "prior_suggested_grade" => suggestion.suggested_grade,
          "prior_reason_code" => suggestion.reason_code,
          "prior_policy_version" => suggestion.policy_version,
          "prior_commit_sha" => suggestion.commit_sha,
          "superseded_at" => timestamp.iso8601(6)
        }
        suggestion.update!(evidence: archived_evidence, decision: nil, override_reason: nil, decided_by_id: nil, decided_at: nil)
      end
      return
    end

    decision = requested_decision == "dismissed" ? "dismissed" : computed_decision
    return unless decision

    reason = if decision == "accepted"
      nil
    elsif override_reason_provided
      override_reason
    elsif %w[overridden dismissed].include?(suggestion.decision)
      suggestion.override_reason
    end

    suggestion.update!(decision: decision, override_reason: reason, decided_by_id: @grader.id, decided_at: timestamp)
  end
end
