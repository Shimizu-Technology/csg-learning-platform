require "test_helper"

# How the reply check reads another protected block's Stuck? boxes. Every
# reading that could go wrong protects more text, never less.
class StudyHelper::ProtectedTextTest < ActiveSupport::TestCase
  P = StudyHelper::ProtectedText
  SECRET = "Add each amount to the total for its name.".freeze

  test "reads each box from its opening tag to its closing tag, and nothing outside the boxes" do
    body = "Intro text.\n\n<details><summary>Stuck?</summary>#{SECRET}</details>\n\nMore text.\n\n<DETAILS open>Second</Details >\n\nOutro."
    assert_equal [ "<details><summary>Stuck?</summary>#{SECRET}</details>", "<DETAILS open>Second</Details >" ], P.boxes(body)
    assert_empty P.boxes("No boxes here.")
    assert_empty P.boxes(nil)
  end

  test "a closing tag shown in a fenced example, a code span or a comment doesn't end the box" do
    [
      "```html\n</details>\n```",
      "~~~~\n</details>\n~~~~",
      "Write `</details>` to end a box.",
      "<!-- </details> -->"
    ].each do |example|
      body = "<details><summary>Stuck?</summary>\n\nA box ends like this:\n\n#{example}\n\n#{SECRET}\n\n</details>\n\nAfter."
      boxes = P.boxes(body)
      assert_equal 1, boxes.size, example
      assert_includes boxes.first, SECRET, example
      refute_includes boxes.first, "After.", example
    end
  end

  test "a nested box stays inside its outer box" do
    body = "<details>Outer <details>Inner</details> #{SECRET}</details> After."
    assert_equal [ "<details>Outer <details>Inner</details> #{SECRET}</details>" ], P.boxes(body)
  end

  test "an unclosed box, an unclosed fence or an opening tag inside code protects to the end" do
    assert_equal [ "<details>#{SECRET}\n\nMore." ], P.boxes("Intro <details>#{SECRET}\n\nMore.")
    assert_equal [ "<details>Stuck\n```python\n</details>\n#{SECRET}" ], P.boxes("<details>Stuck\n```python\n</details>\n#{SECRET}")
    fenced_open = "Show it:\n```html\n<details>\n```\n\n<details>Stuck</details>\n\n#{SECRET}"
    assert_includes P.boxes(fenced_open).join, SECRET
  end

  test "a stray closing tag before any box is ignored, and Windows line endings read the same" do
    assert_equal [ "<details>\n#{SECRET}\n</details>" ], P.boxes("</details> Intro\r\n<details>\r\n#{SECRET}\r\n</details>")
  end
end
