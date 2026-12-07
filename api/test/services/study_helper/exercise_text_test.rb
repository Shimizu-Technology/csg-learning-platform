require "test_helper"

# ExerciseText cuts at the first <details> opening tag, as BlockFingerprint
# does, and never reads boxes: whatever the boxes say, nothing from the first
# tag on is visible text.
class StudyHelper::ExerciseTextTest < ActiveSupport::TestCase
  INTRO = "Write `total(items)` and print it.".freeze
  BOXES = {
    "nested" => "<details><summary>Stuck?</summary>Outer.<details><summary>More</summary>NESTED</details>AFTER</details>",
    "unclosed" => "<details><summary>Stuck? One way</summary>UNCLOSED and the rest of the page",
    "formatted summary" => "<details><summary><strong>Stuck?</strong> One way</summary>STRONG</details>",
    "entity before the summary text" => "<details><summary>&nbsp;Stuck? One way</summary>NBSP</details>",
    "inside a quote" => "> <details><summary>Stuck?</summary>\n> QUOTE\n> </details>",
    "upper case, not a Stuck? box" => "<DETAILS open><SUMMARY>Check your work</SUMMARY>CHECK</DETAILS>"
  }.freeze

  test "the visible text is only what comes before the first box, and the rest is one protected text" do
    BOXES.each do |form, box|
      body = "#{INTRO}\r\n\r\n#{box}\n\nThen print TAIL."
      visible = StudyHelper::ExerciseText.visible(body)
      protected_text = StudyHelper::ExerciseText.protected_text(body)

      assert_equal INTRO, visible.delete_suffix(">").strip, form
      assert_no_match(/details|NESTED|AFTER|UNCLOSED|STRONG|NBSP|QUOTE|CHECK|TAIL/i, visible, form)
      assert_equal 1, protected_text.size, form
      assert protected_text.sole.end_with?("Then print TAIL."), form
      assert_equal StudyHelper::BlockFingerprint.boxed_text(body), protected_text.sole, "#{form}: the fingerprint protects the same text"
    end
  end

  test "a body with no box is all visible and protects nothing" do
    assert_equal INTRO, StudyHelper::ExerciseText.visible("  #{INTRO}\n")
    assert_empty StudyHelper::ExerciseText.protected_text(INTRO)
    assert_equal "", StudyHelper::ExerciseText.visible(nil)
    assert_empty StudyHelper::ExerciseText.protected_text(nil)
  end

  test "names in the visible text's code are taught names" do
    assert_equal %w[total items print], StudyHelper::ExerciseText.code_names("Write `total(items)`.\n```\nprint(total)\n```")
  end
end
