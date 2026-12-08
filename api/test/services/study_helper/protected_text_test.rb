require "test_helper"

# How the reply check reads another protected block's Stuck? boxes: by the
# helper's one rule (ExerciseText), everything from the first <details> tag
# to the end of the body. Each body below once cut a box short under a
# parser that read where a box ends; none can now.
class StudyHelper::ProtectedTextTest < ActiveSupport::TestCase
  SECRET_SOLUTION = "Add each amount to the total for its name, then return the totals.".freeze

  BODIES = {
    "indented code" => "<details><summary>Stuck?</summary>\n\nA box ends with:\n\n    </details>\n\n#{SECRET_SOLUTION}\n</details>",
    "tab-indented code" => "<details><summary>Stuck?</summary>\n\n\t</details>\n\n#{SECRET_SOLUTION}\n</details>",
    "a stray tick earlier" => "Use ` carefully.\n\n<details>\n\n``example ` </details> ` text``\n\n#{SECRET_SOLUTION}\n</details>",
    "an empty double tick" => "<details>\n\nAn empty span ```` then `</details>` here.\n\n#{SECRET_SOLUTION}\n</details>",
    "a tick in a tilde fence" => "<details>\n\n~~~\n`\n~~~\n\n</details> `x`\n\n#{SECRET_SOLUTION}\n</details>",
    "a tick in a comment" => "<details>\n\n<!-- ` -->\n</details>`\n\n#{SECRET_SOLUTION}\n</details>",
    "a fence in a list" => "<details>\n\n- Example:\n\n      ~~~html\n      </details>\n      ~~~\n\n#{SECRET_SOLUTION}\n</details>",
    "a fence in a quote" => "<details>\n\n> ~~~html\n> </details>\n> ~~~\n\n#{SECRET_SOLUTION}\n</details>",
    "a closing tag in an attribute" => "<details><summary title=\"</details>\">Stuck?</summary>\n\n#{SECRET_SOLUTION}\n</details>",
    "a nested box" => "<details>Outer <details>Inner</details> </details>\n\n#{SECRET_SOLUTION}",
    "an uppercase tag" => "Intro.\n\n<DETAILS OPEN><SUMMARY>Stuck?</SUMMARY>\n\n#{SECRET_SOLUTION}\n</DETAILS>",
    "whitespace in the tag" => "Intro.\n\n<details\n  open ></details >\n\n#{SECRET_SOLUTION}",
    "Windows line endings" => "Intro.\r\n\r\n<details>\r\n</details>\r\n\r\n#{SECRET_SOLUTION}\r\n",
    "an unclosed box" => "Intro.\n\n<details><summary>Stuck?</summary>\n\n#{SECRET_SOLUTION}"
  }.freeze

  test "the staff solution's words after any box markup stay protected" do
    BODIES.each do |name, body|
      protected = StudyHelper::ExerciseText.protected_text(body)
      assert_equal 1, protected.size, name
      assert_includes protected.first, SECRET_SOLUTION, name
    end
    assert_empty StudyHelper::ExerciseText.protected_text("No boxes here.")
    assert_empty StudyHelper::ExerciseText.protected_text(nil)
  end

  test "reads each other protected block by that rule, with its staff solution, and digests the set" do
    school = School.create!(slug: "sh-protected-#{SecureRandom.hex(3)}", name: "Protected School", time_zone: "Pacific/Guam")
    curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: school.id)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "Loops", position: 0, release_day: 0)
    own = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Own", study_helper_setting: :hints_on, solution: "x = 1")
    no_ai = lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "AI-free", study_helper_setting: :no_ai_help,
      body: BODIES.fetch("a fence in a quote"), solution: "print('done')")
    checkpoint = lesson.content_blocks.create!(block_type: :checkpoint, position: 2, title: "Checkpoint", submission_type: :text_submission,
      solution: "A worked answer")

    read = StudyHelper::ProtectedText.read(curriculum, except_id: own.id)
    assert_equal [ "block_#{no_ai.id}", "block_#{checkpoint.id}" ], read.blocks.map { |block| block[:key] }
    assert_equal StudyHelper::ExerciseText.protected_text(no_ai.body), read.blocks.first[:stuck_boxes]
    assert_equal "print('done')", read.blocks.first[:solution]
    assert_equal read.digest, StudyHelper::ProtectedText.digest(curriculum, except_id: own.id)

    no_ai.update!(solution: "print('changed')")
    refute_equal read.digest, StudyHelper::ProtectedText.digest(curriculum, except_id: own.id), "a changed solution changes it"
    changed = StudyHelper::ProtectedText.digest(curriculum, except_id: own.id)
    no_ai.update!(body: "#{no_ai.body}\nOne more hint.")
    refute_equal changed, StudyHelper::ProtectedText.digest(curriculum, except_id: own.id), "a changed box changes it"
    changed = StudyHelper::ProtectedText.digest(curriculum, except_id: own.id)
    no_ai.update!(study_helper_setting: :hints_on)
    refute_equal changed, StudyHelper::ProtectedText.digest(curriculum, except_id: own.id), "a block leaving the set changes it"
  end
end
