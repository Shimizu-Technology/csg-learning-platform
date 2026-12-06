require "test_helper"
require "benchmark"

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

  test "reads from the first Stuck? box, whatever its case, markup or open state, to the end" do
    text = StudyHelper::BlockFingerprint.stuck_text(BODY)
    assert text.start_with?("<details open>")
    assert text.end_with?("Use a loop.</DETAILS>")
    assert_includes text, "return sum(items)"
    refute_includes text, "Run it twice."
    assert_nil StudyHelper::BlockFingerprint.stuck_text("<details><summary>Hint</summary>x</details>")
    assert_nil StudyHelper::BlockFingerprint.stuck_text(nil)
  end

  test "a Stuck? box inside another box is found" do
    body = "<details><summary>More</summary><details><summary>Stuck?</summary>inner</details></details>"
    assert_equal "<details><summary>Stuck?</summary>inner</details></details>", StudyHelper::BlockFingerprint.stuck_text(body)
  end

  test "a quoted > in a tag's attributes doesn't hide the box" do
    body = %(<details title="a>b"><summary class='c>d'>Stuck?</summary>old answer</details>)
    assert_equal body, StudyHelper::BlockFingerprint.stuck_text(body)
  end

  test "edits before the first Stuck? box leave the fingerprint alone, and edits after it don't" do
    body = "#{BODY}\nGood luck!"
    base = StudyHelper::BlockFingerprint.for(Block.new("x", body))
    assert_equal base, StudyHelper::BlockFingerprint.for(Block.new("x", body.sub("Run it twice.", "Run it again.")))
    refute_equal base, StudyHelper::BlockFingerprint.for(Block.new("x", body.sub("Good luck!", "Good luck, friend!")))
  end

  test "a box counts as a Stuck? box unless its summary is found and plainly isn't one" do
    assert StudyHelper::BlockFingerprint.stuck_text("<details>Use solution A.</details>")
    assert StudyHelper::BlockFingerprint.stuck_text("<details><summary>Stuck? #{'x' * 600}</summary>Use solution A.</details>")
    assert_nil StudyHelper::BlockFingerprint.stuck_text("<details><summary>Check your work</summary>Run it twice.</details>")
    # Erring toward reading more: "stuck" anywhere in the summary counts.
    assert StudyHelper::BlockFingerprint.stuck_text("<details><summary>Hint: stuck?</summary>x</details>")
  end

  test "long non-ASCII bodies stay fast" do
    body = ("Håfa adai, ñ #{'<details><summary>Hint</summary>é</details>'}" * 4_000) + "<details><summary>Stuck?</summary>Use solution A.</details>"
    seconds = Benchmark.realtime { assert_includes StudyHelper::BlockFingerprint.stuck_text(body), "Use solution A." }
    assert_operator seconds, :<, 2
  end

  test "a very long run of backticks or tildes is just text" do
    body = "#{'`' * 100_001}\n<details><summary>Stuck?</summary>Use solution A.</details>\n#{'~' * 100_001}"
    assert_includes StudyHelper::BlockFingerprint.stuck_text(body), "Use solution A."
  end

  # Markup a reader can get wrong. In each, an edit to the Stuck? box's text
  # must change the fingerprint.
  MISREAD_BODIES = {
    "a </details> in a fenced example" => "<details><summary>Stuck?</summary>\n\n```html\n</details>\n```\n\nUse solution A.\n</details>",
    "an unclosed fence in a quote before the box" => "> ```\n> code\n\n<details><summary>Stuck?</summary>Use solution A.</details>",
    "an indented code block showing a fence" => "    ```\n    code\n\n<details><summary>Stuck?</summary>Use solution A.</details>",
    "an indented fence line inside a fenced example in the box" =>
      "<details><summary>Stuck?</summary>\n\n```\n    ```\n</details>\n```\n\nUse solution A.\n</details>",
    "an unclosed fence in HTML before the box" => "<div>\n```\n</div>\n<details><summary>Stuck?</summary>Use solution A.</details>",
    "an inline triple-backtick span before the box" =>
      "Use ```python``` here.\n\n<details><summary>Stuck?</summary>\n\n```\n</details>\n```\n\nUse solution A.\n</details>",
    "a fenced example indented in a list item before the box" =>
      "10. Example:\n\n    ```\n    x = 1\n\n<details><summary>Stuck?</summary>\n\n~~~\n</details>\n~~~\n\nUse solution A.\n</details>",
    "a quoted > on a tag inside the summary" => %(<details><summary><span title="a>b">Stuck?</span></summary>Use solution A.</details>),
    "an apostrophe in an unquoted attribute" => "<details title=don't><summary>Stuck?</summary>It's solution A.</details>",
    "a box inside a Markdown quote" => "> <details>\n> <summary>Stuck?</summary>\n>\n> Use solution A.\n> </details>",
    "an unclosed Stuck? box holding a closed box" =>
      "<details><summary>Stuck?</summary><details><summary>More</summary>Example.</details>Use solution A.",
    "whitespace filling the summary window" => "<details>#{' ' * 501}<summary>Stuck?</summary>Use solution A.</details>",
    "markup before the summary" => "<details><div class=\"hint\"></div><summary>Stuck?</summary>Use solution A.</details>",
    "a second summary reading Stuck?" => "<details><span><summary>Hint</summary></span><summary>Stuck?</summary>Use solution A.</details>",
    "a <div>-closed Stuck? box holding a closed box" =>
      "<div>\n<details>\n<summary>Stuck?</summary>\n<details><summary>Hint 1</summary>Start with a loop.</details>\n<p>Use solution A.</p>\n</div>",
    "a commented-out </details> in a <div>-closed box" => "<div>\n<details>\n<summary>Stuck?</summary>\n<!-- </details> -->\n<p>Use solution A.</p>\n</div>",
    "a comment before the summary" => "<p>Try it.</p><details><!-- hint --><summary>Stuck?</summary><p>Use solution A.</p></details>",
    "content before the summary" => "<p>Try it.</p><details><p>Use solution A.</p><summary>Stuck?</summary></details>",
    "&nbsp; before Stuck?" => "<p>Try it.</p><details><summary>&nbsp;Stuck?</summary><p>Use solution A.</p></details>",
    "&quest; for the question mark" => "<p>Try it.</p><details><summary>Stuck&quest;</summary><p>Use solution A.</p></details>",
    "a comment holding > in the summary" => "<p>Try it.</p><details><summary><!-- a > b -->Stuck?</summary><p>Use solution A.</p></details>",
    "a nested quote with spaced markers" => ">  > <details>\n>  > <summary>Stuck?</summary>\n>  >\n>  > Use solution A.\n>  > </details>",
    "an opening tag split across quoted lines" => "> <details\n>   open>\n> <summary>Stuck?</summary>\n>\n> Use solution A.\n> </details>",
    "a tilde fence holding a backtick line" => "<details><summary>Stuck?</summary>\n\n~~~\n```\n</details>\n~~~\n\nUse solution A.\n</details>"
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
