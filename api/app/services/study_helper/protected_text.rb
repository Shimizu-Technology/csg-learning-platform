module StudyHelper
  # The protected text of every other protected block in a turn's course,
  # for the reply check only (spec "The reply check"): the staff solution and
  # the collapsed boxes of each No AI help exercise and graded checkpoint in
  # the course's active lessons (CourseProtection, the same scope cohort
  # opt-in requires). None of it goes into the payload; the model sees only
  # its own exercise (Payload).
  #
  # A box here runs from its <details> opening tag to the closing tag that
  # matches it. Every reading that could be wrong errs toward protecting
  # more text, never less:
  # - every opening tag counts, even one inside code, so a box can only grow;
  # - a closing tag inside a fenced code block, a code span or an HTML
  #   comment doesn't close anything, so an example that shows </details>
  #   can't end a box early;
  # - an unclosed fence or box runs to the end of the body.
  # The turn's own exercise keeps its stricter cut (ExerciseText: everything
  # from the first box on).
  module ProtectedText
    TAG = %r{<details\b|</details\s*>}i
    FENCE = /\A {0,3}(`{3,}|~{3,})/
    SPAN = /(`+).+?\1/m
    COMMENT = /<!--.*?(?:-->|\z)/m

    module_function

    # [{ key:, solution:, stuck_boxes: }] for each protected block of the
    # curriculum other than the turn's own (except_id), in id order.
    def other_blocks(curriculum, except_id:)
      return [] unless curriculum

      CourseProtection.protected_blocks(curriculum).reject { |block| block.id == except_id }.map do |block|
        { key: "block_#{block.id}", solution: block.solution.to_s, stuck_boxes: boxes(block.body) }
      end
    end

    # Each outermost box of the body, from its opening tag to the end of its
    # matching closing tag, or to the end of the body when it has none.
    def boxes(body)
      text = body.to_s.gsub(/\r\n?/, "\n")
      shielded = shielded_ranges(text)
      found = []
      depth = 0
      start = nil
      text.to_enum(:scan, TAG).each do
        match = Regexp.last_match
        if match[0].start_with?("</")
          next if depth.zero? || shielded.any? { |range| range.cover?(match.begin(0)) }

          depth -= 1
          if depth.zero?
            found << text[start...match.end(0)]
            start = nil
          end
        else
          start ||= match.begin(0)
          depth += 1
        end
      end
      found << text[start..] if start
      found
    end

    # Where a closing tag is part of code or a comment, not markup: fenced
    # code blocks, code spans and HTML comments.
    def shielded_ranges(text)
      fences(text) + [ SPAN, COMMENT ].flat_map { |pattern| text.to_enum(:scan, pattern).map { Regexp.last_match.then { |m| m.begin(0)...m.end(0) } } }
    end

    # A fence runs from its opening line to a closing line of the same
    # character at least as long, or to the end of the text.
    def fences(text)
      ranges = []
      open = nil
      offset = 0
      text.each_line do |line|
        if open
          marker, from = open
          if line.match?(/\A {0,3}#{Regexp.escape(marker[0])}{#{marker.size},}\s*\z/)
            ranges << (from...(offset + line.size))
            open = nil
          end
        elsif (fence = line[FENCE, 1])
          open = [ fence, offset ]
        end
        offset += line.size
      end
      ranges << (open[1]...text.size) if open
      ranges
    end
  end
end
