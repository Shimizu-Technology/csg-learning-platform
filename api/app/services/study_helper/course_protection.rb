module StudyHelper
  # What a course needs before the helper can protect it, as
  # [{ block:, reason: }]. Empty when nothing is missing.
  #
  # Scope: blocks in the course's active lessons (published, not archived;
  # Lesson.active). A draft lesson's blocks count once it is published.
  # - Protected blocks are exercise blocks set to No AI help and graded
  #   submission checkpoints (ContentBlock#submission_checkpoint?). Each needs
  #   a staff solution (not blank after trimming): reason
  #   protected_block_missing_solution.
  # - The block marked as the course's final project must be set to No AI
  #   help: reason final_project_not_no_ai_help.
  #
  # The reply check's protected-text loader uses this same scope, so the check
  # protects exactly what this requires.
  module CourseProtection
    MISSING_SOLUTION = "protected_block_missing_solution".freeze
    FINAL_PROJECT = "final_project_not_no_ai_help".freeze
    REASONS = [ MISSING_SOLUTION, FINAL_PROJECT ].freeze

    Problem = Data.define(:block, :reason)

    module_function

    def problems(curriculum)
      missing = protected_blocks(curriculum).select { |block| block.solution.to_s.strip.empty? }
        .map { |block| Problem.new(block: block, reason: MISSING_SOLUTION) }
      final = curriculum.study_helper_final_project_blocks.includes(:lesson).to_a
        .reject(&:study_helper_setting_no_ai_help?)
        .map { |block| Problem.new(block: block, reason: FINAL_PROJECT) }
      missing + final
    end

    def protected_blocks(curriculum)
      active_blocks(curriculum).where(study_helper_setting: :no_ai_help)
        .or(active_blocks(curriculum).where(block_type: :checkpoint))
        .includes(:lesson).order(:id).to_a
        .select { |block| block.study_helper_setting_no_ai_help? || block.submission_checkpoint? }
    end

    def active_blocks(curriculum)
      ContentBlock.joins(lesson: :curriculum_module).where(modules: { curriculum_id: curriculum.id }).merge(Lesson.active)
    end
  end
end
