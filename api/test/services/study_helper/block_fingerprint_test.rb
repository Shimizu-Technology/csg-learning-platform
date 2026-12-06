require "test_helper"

class StudyHelper::BlockFingerprintTest < ActiveSupport::TestCase
  BODY = <<~MD.freeze
    Write `total(items)`.

    <details>
    <summary>Check your work</summary>

    Run it twice.

    </details>

    <details open>
    <summary><strong>Stuck?</strong> One way to write it</summary>

    ```python
    def total(items):
        return sum(items)
    ```

    </details>

    <DETAILS><SUMMARY>**stuck?** Another hint</SUMMARY>Use a loop.</DETAILS>
  MD

  Block = Struct.new(:solution, :body)

  test "reads every Stuck? box, whatever its case, markup or open state, and no other box" do
    boxes = StudyHelper::BlockFingerprint.stuck_boxes(BODY)
    assert_equal 2, boxes.size
    assert_includes boxes.first, "return sum(items)"
    assert_equal "<DETAILS><SUMMARY>**stuck?** Another hint</SUMMARY>Use a loop.</DETAILS>", boxes.last
    assert_empty StudyHelper::BlockFingerprint.stuck_boxes("<details><summary>Hint: stuck?</summary>x</details>")
    assert_empty StudyHelper::BlockFingerprint.stuck_boxes(nil)
  end

  test "a Stuck? box inside another box is found" do
    body = "<details><summary>More</summary><details><summary>Stuck?</summary>inner</details></details>"
    assert_equal [ "<details><summary>Stuck?</summary>inner</details>" ], StudyHelper::BlockFingerprint.stuck_boxes(body)
  end

  test "a quoted > in a tag's attributes doesn't hide the box" do
    body = %(<details title="a>b"><summary class='c>d'>Stuck?</summary>old answer</details>)
    assert_equal [ body ], StudyHelper::BlockFingerprint.stuck_boxes(body)
  end

  test "a </details> in a fenced example doesn't close the box, and an edit after the fence changes the fingerprint" do
    body = <<~MARKDOWN
      <details><summary>Stuck?</summary>

      ```html
      </details>
      ```

      Use solution A.
      </details>
    MARKDOWN
    assert(StudyHelper::BlockFingerprint.stuck_boxes(body).any? { |box| box.include?("Use solution A.") })

    block = ContentBlock.new(solution: "x", body: body)
    edited = ContentBlock.new(solution: "x", body: body.sub("solution A", "solution B"))
    refute_equal StudyHelper::BlockFingerprint.for(block), StudyHelper::BlockFingerprint.for(edited)
  end

  test "a Stuck? box with no closing tag runs to the end of the body" do
    body = "<details><summary>Stuck?</summary>\n\n```\nnever closed\n</details>\n\nUse solution A."
    assert_includes StudyHelper::BlockFingerprint.stuck_boxes(body), body
  end

  # Malformed or unusual markup a reading can get wrong. In each, an edit to
  # the Stuck? box's text must change the fingerprint.
  MISREAD_BODIES = {
    "an unclosed fence in a quote before the box" => "> ```\n> code\n\n<details><summary>Stuck?</summary>Use solution A.</details>",
    "an indented code block showing a fence" => "    ```\n    code\n\n<details><summary>Stuck?</summary>Use solution A.</details>",
    "an indented fence line inside a fenced example in the box" =>
      "<details><summary>Stuck?</summary>\n\n```\n    ```\n</details>\n```\n\nUse solution A.\n</details>",
    "an unclosed fence in HTML before the box" => "<div>\n```\n</div>\n<details><summary>Stuck?</summary>Use solution A.</details>",
    "a quoted > on a tag inside the summary" => %(<details><summary><span title="a>b">Stuck?</span></summary>Use solution A.</details>),
    "an apostrophe in an unquoted attribute" => "<details title=don't><summary>Stuck?</summary>It's solution A.</details>",
    "a tilde fence that a backtick line doesn't close" => "<details><summary>Stuck?</summary>\n\n~~~\n```\n</details>\n~~~\n\nUse solution A.\n</details>"
  }.freeze

  MISREAD_BODIES.each do |name, body|
    test "an edit to the Stuck? box changes the fingerprint with #{name}" do
      edited = body.sub("solution A", "solution B")
      refute_equal StudyHelper::BlockFingerprint.for(Block.new("x", body)), StudyHelper::BlockFingerprint.for(Block.new("x", edited))
    end
  end

  test "changes with the solution or a Stuck? box, and not with other text or line endings" do
    base = StudyHelper::BlockFingerprint.for(Block.new("return sum(items)", BODY))
    assert_match StudyHelper::BlockFingerprint::FORMAT, base

    assert_equal base, StudyHelper::BlockFingerprint.for(Block.new("return sum(items)\n", BODY.sub("Write `total(items)`.", "Write `total(items)`, please.")))
    assert_equal base, StudyHelper::BlockFingerprint.for(Block.new("return sum(items)", BODY.sub("Run it twice.", "Run it three times.")))
    assert_equal base, StudyHelper::BlockFingerprint.for(Block.new("return sum(items)", BODY.gsub("\n", "\r\n")))

    refute_equal base, StudyHelper::BlockFingerprint.for(Block.new("return sum(list(items))", BODY))
    refute_equal base, StudyHelper::BlockFingerprint.for(Block.new("return sum(items)", BODY.sub("Use a loop.", "Use a for loop.")))
    refute_equal base, StudyHelper::BlockFingerprint.for(Block.new("return sum(items)", BODY.sub("return sum(items)", "return sum(items or [])")))
  end
end
