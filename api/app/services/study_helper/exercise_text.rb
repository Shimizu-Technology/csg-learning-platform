module StudyHelper
  # Splits an exercise block's body into the text the model may see and the
  # text it may not. Which collapsed box is a Stuck? box, and where a box
  # ends, both depend on markup authored bodies get wrong (nested boxes,
  # formatted summaries, missing closing tags), so nothing here reads boxes.
  # The cut is BlockFingerprint's: everything before the first <details>
  # opening tag is visible, and everything from it to the end is protected,
  # whatever the boxes say. Instructions written after a box are withheld
  # from the model along with it.
  module ExerciseText
    CODE = /(`+)(.+?)\1/m
    NAME = /[A-Za-z_][A-Za-z0-9_]*/

    module_function

    # The body before its first <details> box: sent to the model and exempt
    # in the reply check.
    def visible(body)
      BlockFingerprint.split(body).first.strip
    end

    # The body from its first <details> box to the end, as one protected text
    # for the reply check, or none when there is no box.
    def protected_text(body)
      boxed = BlockFingerprint.split(body).last.to_s.strip
      boxed.empty? ? [] : [ boxed ]
    end

    # Names the page shows in code (code spans and fenced blocks), which the
    # reply check lets a reply mention: this lesson is taught material.
    def code_names(visible_text)
      visible_text.to_s.scan(CODE).flat_map { |_fence, code| code.scan(NAME) }.uniq
    end
  end
end
