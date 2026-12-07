module StudyHelper
  # Splits an exercise block's body into what the learner sees on the page
  # and its Stuck? boxes (collapsed <details> boxes whose summary starts with
  # "Stuck?"). The visible text goes to the model; the boxes are protected
  # text for the reply check. A Stuck? box with no closing tag hides the
  # rest of the body, so a markup slip never sends a box as visible text.
  module ExerciseText
    STUCK_BOX = %r{<details\b[^>]*>\s*<summary\b[^>]*>\s*Stuck\?.*?</summary>(?<inside>.*?)</details>}im
    UNCLOSED_STUCK_BOX = %r{<details\b[^>]*>\s*<summary\b[^>]*>\s*Stuck\?}i
    CODE = /(`+)(.+?)\1/m
    NAME = /[A-Za-z_][A-Za-z0-9_]*/

    module_function

    def visible(body)
      text = body.to_s.gsub("\r\n", "\n").gsub(STUCK_BOX, "")
      cut = text.index(UNCLOSED_STUCK_BOX)
      (cut ? text[0...cut] : text).strip
    end

    # Names the page shows in code (code spans and fenced blocks), which the
    # reply check lets a reply mention: this lesson is taught material.
    def code_names(visible_text)
      visible_text.to_s.scan(CODE).flat_map { |_fence, code| code.scan(NAME) }.uniq
    end

    def stuck_boxes(body)
      text = body.to_s.gsub("\r\n", "\n")
      boxes = text.to_enum(:scan, STUCK_BOX).map { Regexp.last_match[:inside].strip }
      rest = text.gsub(STUCK_BOX, "")
      cut = rest.index(UNCLOSED_STUCK_BOX)
      cut ? boxes << rest[cut..].strip : boxes
    end
  end
end
