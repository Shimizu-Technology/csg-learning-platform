module StudyHelper
  # The payload screen over authored content: the course, lesson and exercise
  # text a turn sends. It redacts what it can (a URL in an exercise, say), and
  # the payload sends the redacted text. It blocks on what it can't send at
  # all (hidden control characters, a private key), and a block makes the
  # panel unavailable on the exercise (Availability), never a learner-facing
  # screen block: the learner can't fix authored content.
  module AuthoredScreen
    LABEL = "Authored content".freeze

    module_function

    # Block reasons for what any turn on this block could send from the block
    # and its lesson, without the learner: [] when none.
    def block_reasons(block)
      reasons([ block.title, block.display_title(fallback: "Exercise"), block.body, block.solution, block.lesson&.title ])
    end

    # Block reasons for the course part of any payload on the curriculum: its
    # name and every active lesson's title and active goal, a superset of the
    # lessons any one learner can read. [] when none.
    def course_reasons(curriculum)
      reasons([
        curriculum.name,
        *Lesson.where(school_id: curriculum.school_id, curriculum_id: curriculum.id).active.pluck(:title),
        *LearningObjective.where(school_id: curriculum.school_id, curriculum_id: curriculum.id, active: true).pluck(:title)
      ])
    end

    # A turn's snapshot fields screened with the learner's identifier context:
    # [screen result, the same fields with redacted text] (nil fields when
    # blocked).
    def screen_fields(fields, identifier_context:)
      segments = []
      collect(fields, "authored", segments)
      result = Ai::PayloadScreener.screen(segments: segments, identifier_context: identifier_context)
      return [ result, nil ] if result.blocked?

      redacted = result.segments.to_h { |segment| [ segment[:id], segment[:redacted_text] ] }
      [ result, rebuild(fields, "authored", redacted) ]
    end

    def reasons(texts)
      segments = texts.each_with_index.filter_map { |text, index| text.is_a?(String) ? { id: "authored:#{index}", label: LABEL, text: text } : nil }
      result = Ai::PayloadScreener.screen(segments: segments)
      result.blocked? ? result.block_reasons : []
    end

    def collect(value, path, segments)
      case value
      when String then segments << { id: path, label: LABEL, text: value }
      when Array then value.each_with_index { |item, index| collect(item, "#{path}.#{index}", segments) }
      when Hash then value.each { |key, item| collect(item, "#{path}.#{key}", segments) }
      end
    end

    def rebuild(value, path, redacted)
      case value
      when String then redacted.fetch(path)
      when Array then value.each_with_index.map { |item, index| rebuild(item, "#{path}.#{index}", redacted) }
      when Hash then value.to_h { |key, item| [ key, rebuild(item, "#{path}.#{key}", redacted) ] }
      else value
      end
    end
  end
end
