# Staff gradebook and CSV labels for a step with no submission attempt.
module GradeProgressStatus
  def self.review_required?(block, enrollment, school:)
    block.gradable_work_block? &&
      ContentBlock::REVIEW_REQUIRED_SUBMISSION_TYPES.include?(block.submission_type_for(enrollment, school: school))
  end

  def self.without_attempt(state:, available:, submissions_closed:, review_required:)
    if state == LearnerProgress::BlockState::COMPLETE
      return review_required ? "Marked complete (no submission)" : "Completed (no submission needed)"
    end
    return "In progress" if !review_required && state == LearnerProgress::BlockState::IN_PROGRESS
    return "Upcoming" unless available
    return "Not done yet" unless review_required

    submissions_closed ? "Missed (submissions closed)" : "Not submitted"
  end
end
