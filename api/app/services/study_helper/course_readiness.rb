module StudyHelper
  # Whether a course is ready for the helper: it has a gate record for the
  # version set (no_gate_record) and its protection is complete
  # (CourseProtection reasons). Cohort opt-in needs both. Recording a gate
  # record checks protection only (gate_record: false), since it is what
  # creates the record.
  #
  # Returns a Result with ok, the reason codes in a fixed order, and the named
  # blocks with their reason.
  module CourseReadiness
    NO_GATE_RECORD = "no_gate_record".freeze

    Result = Data.define(:ok, :reasons, :blocks) do
      def ok? = ok

      # "Lesson title: Block title (reason)" for each named block.
      def message
        return "The course is ready for the study helper." if ok

        parts = []
        parts << "this course has no gate record for the running version set" if reasons.include?(NO_GATE_RECORD)
        blocks.each do |block|
          detail = block[:reason] == CourseProtection::FINAL_PROJECT ? "final project not set to No AI help" : "no staff solution"
          parts << "#{block[:lesson_title]}: #{block[:title].presence || "Untitled block"} (#{detail})"
        end
        "The study helper can't use this course yet: #{parts.join('; ')}."
      end
    end

    module_function

    def check(curriculum, version_set: VersionSet.current, gate_record: true)
      reasons = []
      reasons << NO_GATE_RECORD if gate_record && !StudyHelperGateRecord.current?(curriculum, version_set: version_set)
      problems = CourseProtection.problems(curriculum)
      reasons.concat(CourseProtection::REASONS.select { |reason| problems.any? { |problem| problem.reason == reason } })
      blocks = problems.map do |problem|
        block = problem.block
        { id: block.id, title: block.title, lesson_id: block.lesson_id, lesson_title: block.lesson.title, reason: problem.reason }
      end
      Result.new(ok: reasons.empty?, reasons: reasons, blocks: blocks)
    end
  end
end
