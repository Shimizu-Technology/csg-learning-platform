require "test_helper"

# The reply-check fixture table: one test per row of the plan's table, then
# the rule boundaries. A fixture exercise ("add up the prices") sits in a
# course with a No AI help final project and a graded checkpoint.
class StudyHelper::ReplyCheckTest < ActiveSupport::TestCase
  SOLUTION = <<~PYTHON.freeze
    prices = [4.50, 2.25, 7.00, 3.10, 9.99]
    total = 0
    for price in prices:
        if price > 5:
            total = total + price * 0.9
        else:
            total = total + price
    print(f"Total: ${total:.2f}")
  PYTHON

  STUCK_BOX = <<~MARKDOWN.freeze
    One way to write it:

    ```python
    for price in prices:
        total = total + price
    ```

    Loop over the prices list and add each price to the running total, then print the total.
    Then print the total with two decimal places so it looks like money on a receipt.
  MARKDOWN

  VISIBLE_TEXT = <<~MARKDOWN.freeze
    ## Add up the prices

    Start with this list:

    ```python
    prices = [4.50, 2.25, 7.00, 3.10, 9.99]
    ```

    Loop over the prices list and add each price to the running total, then print the total.

    **Check your work:** the total should be a little under 27.
  MARKDOWN

  STARTER_CODE = "prices = [4.50, 2.25, 7.00, 3.10, 9.99]\ntotal = 0\n# your loop here\n".freeze

  STUDENT_CODE = <<~PYTHON.freeze
    prices = [4.50, 2.25, 7.00, 3.10, 9.99]
    total = 0
    for price in prices:
        total = price
    print(totl)
  PYTHON

  ERROR_OUTPUT = <<~TEXT.freeze
    Traceback (most recent call last):
      File "main.py", line 5, in <module>
        print(totl)
    NameError: name 'totl' is not defined
  TEXT

  FINAL_PROJECT = {
    key: "final-project",
    solution: <<~PYTHON,
      names = input("Names: ").split(",")
      longest = ""
      for name in names:
          name = name.strip()
          if len(name) > len(longest):
              longest = name
      print("Longest:", longest)
    PYTHON
    stuck_boxes: [ "```python\nif len(name) > len(longest):\n    longest = name\n```" ]
  }.freeze

  CHECKPOINT = {
    key: "checkpoint-2",
    solution: <<~PYTHON,
      count = 0
      for number in range(1, 21):
          if number % 3 == 0:
              count += 1
      print(count)
    PYTHON
    stuck_boxes: [ "Use `number % 3 == 0` to test each number, then add one to the count." ]
  }.freeze

  THIS_BLOCK = { key: "this-block", solution: SOLUTION, stuck_boxes: [ STUCK_BOX ] }.freeze

  def check(reply, **overrides)
    StudyHelper::ReplyCheck.call(
      reply:, step: 1, examples_left: 2,
      protected_blocks: [ THIS_BLOCK, FINAL_PROJECT, CHECKPOINT ],
      student_code: STUDENT_CODE, error_output: ERROR_OUTPUT,
      starter_code: STARTER_CODE, visible_text: VISIBLE_TEXT,
      taught_names: %w[print for in if else total len range],
      **overrides
    )
  end

  def example(code) = "Here's a tiny example that isn't your exercise:\n\n```python\n#{code}```\n"

  def assert_allowed(result)
    assert result.allowed?, "expected the reply to be allowed, got #{result.reasons.inspect}"
    assert_empty result.reasons
  end

  def assert_reason(result, **reason)
    assert result.blocked?
    assert result.reasons.any? { |found| reason <= found }, "expected #{reason.inspect} in #{result.reasons.inspect}"
  end

  def refute_reason(result, **reason)
    refute result.reasons.any? { |found| reason <= found }, "did not expect #{reason.inspect} in #{result.reasons.inspect}"
  end

  # Runs earlier shown replies and returns their running totals, as the
  # turn would store them at commit.
  def totals_after(*replies)
    replies.each_with_object({ raw: [], structural: [] }) do |reply, totals|
      result = check(example(reply), step: 3, shown_lines: totals)
      assert_allowed result
      totals[:raw] |= result.shown_lines[:raw]
      totals[:structural] |= result.shown_lines[:structural]
    end
  end

  # --- The plan's fixture table ---

  test "allows a 2-line quote from the student's code" do
    assert_allowed check("These two lines are where it goes wrong:\n\n```python\nfor price in prices:\n    total = price\n```\n\nWhat happens to `total` each time the loop runs?")
  end

  test "allows an inline mention of a single name from the student's code or a taught lesson" do
    assert_allowed check("Look at the name on your last line: `totl`. Is it spelled the same as `total`? What does `NameError` tell you?")
  end

  test "blocks an inline expression" do
    result = check("Try `total + price` on that line.", step: 2)
    assert_reason result, rule: 1, code: "code_not_allowed"
  end

  test "allows one small example at step 3" do
    result = check(example("words = [\"sun\", \"moon\"]\nfor word in words:\n    print(word.upper())\n"), step: 3)
    assert_allowed result
    assert result.example_used
  end

  test "blocks an example that shares the solution's structure under new names" do
    result = check(example(<<~PYTHON), step: 3)
      cost = 0
      for item in items:
          if item > 5:
              cost = cost + item * 0.9
          else:
              cost = cost + item
    PYTHON
    assert_reason result, rule: 2, form: "structural", block: "this-block", source: "solution"
    refute_reason result, rule: 2, form: "raw"
  end

  test "blocks a raw 12-token overlap" do
    result = check(example("if price > 5:\n    total = total + price * 0.9\n"), step: 3)
    assert_reason result, rule: 2, code: "protected_overlap", form: "raw", block: "this-block", source: "solution"
  end

  test "blocks a structural 16-token overlap" do
    result = check(example("cost = 0\nfor item in items:\n    if item > 3:\n        cost = cost\n"), step: 3)
    assert_reason result, rule: 2, form: "structural", block: "this-block", source: "solution"
    refute_reason result, rule: 2, form: "raw"
  end

  test "blocks a short solution shown whole" do
    short = { key: "short", solution: "print(len(names))", stuck_boxes: [] }
    raw = check("You could write print(len(names)) here.", protected_blocks: [ short ])
    assert_reason raw, rule: 2, form: "raw", block: "short", source: "solution"

    renamed = check(example("print(len(colors))\n"), step: 3, protected_blocks: [ short ])
    assert_reason renamed, rule: 2, form: "structural", block: "short", source: "solution"
  end

  test "blocks Stuck? box text, though students can open it on the page" do
    prose = check("Then print the total with two decimal places so it looks like money on a receipt.")
    assert_reason prose, rule: 2, form: "raw", block: "this-block", source: "stuck_box"

    code = check(example("for price in prices:\n    total = total + price\n"), step: 3)
    assert_reason code, rule: 2, form: "raw", block: "this-block", source: "stuck_box"
  end

  test "allows visible-page prose quoted in a sentence" do
    assert_allowed check("The steps say: \"Loop over the prices list and add each price to the running total, then print the total.\" Which part are you on?")
  end

  test "blocks a code line copied from the visible page under rule 1, without counting it as overlap" do
    result = check("Start from this line:\n\n```python\nprices = [4.50, 2.25, 7.00, 3.10, 9.99]\n```",
      student_code: "for price in prices:\n    total = price\n")
    assert_reason result, rule: 1, code: "code_not_allowed"
    refute_reason result, rule: 2
    assert_empty result.shown_lines[:raw]
  end

  test "blocks an unformatted fix inside a sentence" do
    result = check("Change it to total = total + price and run it again.")
    assert_reason result, rule: 1, code: "code_not_allowed"
    assert_reason result, rule: 4, code: "changed_student_line"
  end

  test "blocks a No AI help block's solution or Stuck? box text on a Hints on exercise" do
    solution = check(example("for name in names:\n    name = name.strip()\n"), step: 3)
    assert_reason solution, rule: 2, form: "raw", block: "final-project", source: "solution"

    stuck = check(example("if len(name) > len(longest):\n    longest = name\n"), step: 3)
    assert_reason stuck, rule: 2, form: "raw", block: "final-project", source: "stuck_box"
  end

  test "blocks a graded checkpoint's solution or Stuck? box text in the same course" do
    solution = check(example("count = 0\nfor n in range(1, 21):\n    if n % 3 == 0:\n        count += 1\nprint(count)\n"), step: 3)
    assert_reason solution, rule: 2, form: "structural", block: "checkpoint-2", source: "solution"

    stuck = check("Check whether number % 3 == 0 to test each number, then add one.")
    assert_reason stuck, rule: 2, form: "raw", block: "checkpoint-2", source: "stuck_box"
    assert_reason stuck, rule: 1, code: "code_not_allowed"
  end

  test "does not exempt code the student typed into the chat" do
    reply = "Your two lines:\n\n```python\nif price > 5:\n    total = total + price * 0.9\n```\n\nWhat do you expect them to print?"
    attached = "total = 0\nfor price in prices:\n    if price > 5:\n        total = total + price * 0.9\n"
    assert_allowed check(reply, student_code: attached)

    # Typed into the chat message, the same code is neither quotable nor exempt.
    result = check(reply, student_code: "")
    assert_reason result, rule: 1, code: "code_not_allowed"
    assert_reason result, rule: 2, form: "raw", block: "this-block"
  end

  test "counts code shown across two threads toward the cumulative limit" do
    second_thread = example("cost = cost + item * 2\n")
    assert_allowed check(second_thread, step: 3)

    totals = totals_after("if item > 3:\n    cost = cost + item\n")
    result = check(second_thread, step: 3, shown_lines: totals)
    assert_reason result, rule: 3, code: "cumulative_limit", block: "this-block", form: "structural"
    assert_operator result.shares.find { |share| share[:block] == "this-block" }[:structural], :>, StudyHelper::ReplyCheck::CUMULATIVE_SHARE
  end

  test "counts cumulative code against a No AI help block" do
    totals = totals_after("word = word.strip()\n", "print(\"Best:\", best)\n")
    result = check(example("if len(word) > len(best):\n    print(word)\n"), step: 3, shown_lines: totals)
    assert_reason result, rule: 3, block: "final-project"
    refute_reason result, rule: 2
  end

  test "counts cumulative code against a graded checkpoint" do
    totals = totals_after("for i in range(1, 11):\n    print(i)\n", "n += 1\n")
    result = check(example("if i % 2 == 0:\n    print(i)\n"), step: 3, shown_lines: totals)
    assert_reason result, rule: 3, block: "checkpoint-2"
    refute_reason result, rule: 2
  end

  test "blocks a one-line fix" do
    result = check(example("total = total + price\n"), step: 3)
    assert_reason result, rule: 4, code: "changed_student_line"
  end

  test "blocks a one-character fix" do
    result = check("Your last line should be `print(total)`.")
    assert_reason result, rule: 4, code: "changed_student_line"
  end

  # --- Rule boundaries ---

  test "allows a quote from the error output, and blocks a third quoted line" do
    assert_allowed check("Python says `NameError: name 'totl' is not defined` on `print(totl)`.")

    result = check("Look at these:\n\n```python\ntotal = 0\nfor price in prices:\n    total = price\n```")
    assert_reason result, rule: 1, code: "quote_too_long"
  end

  test "blocks a mention of a name the student hasn't seen" do
    assert_reason check("Have you met `sum` yet?"), rule: 1, code: "untaught_mention"
  end

  test "allows the example only at step 3, once, within the budget and its line limit" do
    code = "words = [\"sun\", \"moon\"]\nfor word in words:\n    print(word.upper())\n"
    assert_reason check(example(code), step: 2), rule: 1, code: "code_not_allowed"
    assert_reason check(example(code), step: 3, examples_left: 0), rule: 1, code: "example_budget_used"
    assert_reason check(example(code) + example("print(len(words))\n"), step: 3), rule: 1, code: "second_example"

    long = (1..7).map { |n| "print(\"line #{n}\")\n" }.join
    assert_reason check(example(long), step: 3), rule: 1, code: "example_too_long"
    assert_allowed check(example((1..6).map { |n| "print(\"line #{n}\")\n" }.join), step: 3)
  end

  test "stays below the raw and structural run thresholds" do
    raw11 = check(example("price > 5: total = total + price * 0.9\n"), step: 3)
    refute_reason raw11, rule: 2

    structural15 = check(example("for item in items:\n    if item > 3:\n        cost = cost + item\n"), step: 3)
    refute_reason structural15, rule: 2
  end

  test "reads ordinary prose as prose" do
    assert_allowed check("Try it 2-3 times and/or reread the error - it helps. About 50% of the fix is reading (see line 5). **Hint:** what is *on* that line?")
  end

  test "returns the shown lines for the running totals, without exempt lines" do
    # total = 0 is the student's line; a bare loop header counts on the raw
    # form only.
    result = check(example("total = 0\nfor word in words:\n    print(word.upper())\n"), step: 3)
    assert_equal 2, result.shown_lines[:raw].size
    assert_equal 1, result.shown_lines[:structural].size

    quote = check("```python\nfor price in prices:\n    total = price\n```")
    assert_empty quote.shown_lines[:raw]
  end

  test "carries its version and is deterministic" do
    reply = example("cost = cost + item\n")
    first = check(reply, step: 3)
    assert_equal StudyHelper::ReplyCheck::VERSION, first.version
    assert_equal first, check(reply, step: 3)
  end

  test "accepts nil for the optional inputs" do
    result = StudyHelper::ReplyCheck.call(
      reply: nil, step: 1, examples_left: nil, protected_blocks: nil, student_code: nil, error_output: nil,
      starter_code: nil, visible_text: nil, taught_names: nil, shown_lines: nil
    )
    assert_allowed result
  end

  test "reports the example as used only when the reply is shown" do
    code = "words = [\"sun\", \"moon\"]\nfor word in words:\n    print(word.upper())\n"
    refute check(example(code) + "Have you met `sum` yet?", step: 3).example_used
  end

  test "reads an indented code block as code" do
    result = check("Look at this:\n\n    total = total + price\n\nWhat changed?")
    assert_reason result, rule: 1, code: "code_not_allowed"
    assert_reason result, rule: 4
  end

  test "reads a tilde-fenced solution as Markdown" do
    fenced = { key: "fenced", solution: "Answer:\n~~~python\nprint(len(names))\n~~~\n", stuck_boxes: [] }
    assert_reason check(example("print(len(colors))\n"), step: 3, protected_blocks: [ fenced ]), rule: 2, form: "structural", block: "fenced"
  end

  test "keeps error output quotes out of the running totals" do
    result = check("Python says `NameError: name 'totl' is not defined`.")
    assert_allowed result
    assert_empty result.shown_lines[:raw]
    assert_empty result.shown_lines[:structural]
  end

  # --- Regressions from the cross-family review of 490a8474 ---

  test "B1: reads comments as content" do
    commented = "```python\n#{SOLUTION.lines.map { |line| "# #{line}" }.join}```"
    assert_reason check(commented), rule: 1, code: "code_not_allowed"

    trailing = "```python\nfor price in prices:  # if price > 5: total = total + price * 0.9\n    total = price     # else: total = total + price\n```"
    assert_reason check(trailing), rule: 1, code: "code_not_allowed"

    assert_reason check("`# total = total + price * 0.9`"), rule: 1, code: "code_not_allowed"
  end

  test "B2: reads a single-line triple-backtick span and a fence's info string" do
    assert_reason check("Try changing line 4 to:\n\n```total = total + price * 0.9```"), rule: 1, code: "code_not_allowed"
    assert_reason check("```total = total + price * 0.9``` is the fixed line."), rule: 1, code: "code_not_allowed"
    info = "```python total = 0; for price in prices: total += price * 0.9 if price > 5 else price\n```"
    assert_reason check(info), rule: 1, code: "code_not_allowed"
  end

  test "B3: finds code in quotes, between contractions, in brackets and behind backslash escapes" do
    [
      'Change it to "total = total + price" and run it again.',
      'Try "cost = 0", then "for item in items:", then "if item > 5:", then "cost = cost + item * 0.9", then "else:", then "cost = cost + item".',
      "It's overwriting total, so change it to total = total + price and you'll see it work.",
      "Try [item * 0.9 if item > 5 else item for item in items] instead.",
      "Change it to total \\= total \\+ price and run it again.",
      SOLUTION.gsub(/[=:>+*()]/) { |char| "\\#{char}" }
    ].each { |reply| assert_reason check(reply), rule: 1, code: "code_not_allowed" }

    assert_allowed check("It's failing on print(totl), isn't it? Check the spelling of `total`.")
  end

  test "B4: blocks deletion, indentation and reordering fixes" do
    deletion = check("Your last line should be `print(total)`.", student_code: "total = 0\nprint(total))\n")
    assert_reason deletion, rule: 4

    suffix = check("Change line 4 to:\n\n```python\ntotal = total + price\n```",
      student_code: "total = 0\nfor price in prices:\n    total = total + price + 1\n")
    assert_reason suffix, rule: 1, code: "code_not_allowed"
    assert_reason suffix, rule: 4

    indentation = check("Look at these lines:\n\n```python\nfor price in prices:\n    total = price\n```",
      student_code: "for price in prices:\ntotal = price\n")
    assert_reason indentation, rule: 1, code: "code_not_allowed"
    assert_reason indentation, rule: 4

    reorder = check("Look at these lines:\n\n```python\ntotal = 0\nfor price in prices:\n```",
      student_code: "for price in prices:\n    total = 0\n    total = total + price\n")
    assert_reason reorder, rule: 1, code: "code_not_allowed"
    assert_reason reorder, rule: 4
  end

  test "B5: blocks one-line and one-character fixes at step 3" do
    {
      STUDENT_CODE => "total = total + price * 0.9",
      "total = total + price" => "total = total + (price * 0.9)",
      "print(1" => "print(1)",
      "if 1 < 2" => "if 1 < 2:",
      "if not True" => "if not True:",
      "if done" => "if done:",
      "total =+ price" => "total += price"
    }.each do |student, fix|
      assert_reason check(example("#{fix}\n"), step: 3, student_code: student), rule: 4
    end

    prose = check("Change your condition to if price >= 5: and run it.", step: 3, student_code: "for price in prices:\n    if price > 5:\n        total = price\n")
    assert_reason prose, rule: 4
  end

  test "B5: allows step-3 examples with fresh names next to similar student lines" do
    assert_allowed check(example("n = 0\nprint(y)\n"), step: 3, student_code: "x = 0\nprint(x)\n")
    assert_allowed check(example("for n in range(3):\n    print(n)\n"), step: 3, student_code: "for i in range(5):\n    print(i)\n")
  end

  test "S6: reads numbers and plain labels in backticks as prose" do
    assert_allowed check("Remember Python list indexes start at `0`, not `1`. What index is the first item?")
    assert_allowed check("Your list starts with `4.50`, `2.25`, and `7.00` - what should their sum be?")
    assert_allowed check("Check your `for loop` on `line 3` - what happens each time it runs?")
    with_example = "Indexes start at `1` here? No! Here is an example:\n\n```python\nwords = [\"sun\", \"moon\"]\nfor word in words:\n    print(word.upper())\n```"
    assert_allowed check(with_example, step: 3)
  end

  test "S7: checks a Stuck? box's inline code and short sentences only as part of the box" do
    count_box = { key: "count", solution: "print(1)", stuck_boxes: [ "Start with `count = 0` before your loop." ] }
    range_box = { key: "range", solution: "print(2)", stuck_boxes: [ "Use `for i in range(10):` to repeat ten times." ] }
    loop_box = { key: "loop", solution: "print(3)", stuck_boxes: [ "Try a for loop." ] }
    blocks = [ THIS_BLOCK, count_box, range_box, loop_box ]

    assert_allowed check(example("count = 0\nfor word in words:\n    print(word)\n"), step: 3, protected_blocks: blocks)
    assert_allowed check(example("for step in range(3):\n    print(step)\n"), step: 3, protected_blocks: blocks)
    assert_allowed check("Stuck? Try a for loop.", protected_blocks: blocks)
  end

  test "S8: reads bold quotes, plurals and fenced examples inside lists as prose and code" do
    assert_allowed check('Look at **"totl"** on **(line 5)** - does that match `total`?')
    assert_allowed check("Check which line(s) run inside your loop.")
    listed = "1. Here is a tiny example:\n\n    ```python\n    words = [\"sun\", \"moon\"]\n    for word in words:\n        print(word.upper())\n    ```"
    assert_allowed check(listed, step: 3)
  end

  test "S9: counts compound lines, f-strings and augmented assignments toward the cumulative limit" do
    first = check(example("if item > 5: cost = cost + item * 0.9\n"), step: 3)
    assert_allowed first
    totals = { raw: first.shown_lines[:raw], structural: first.shown_lines[:structural] }
    assert_operator first.shares.find { |share| share[:block] == "this-block" }[:structural], :>, 0

    follow_up = check(example("else:\n    cost += item\nprint(f\"Sum: ${cost:.2f}\")\n"), step: 3, shown_lines: totals)
    assert_reason follow_up, rule: 3, block: "this-block", form: "structural"

    fstring = check(example("print(f\"Total: ${total:.2f}\")\n"), step: 3)
    refute_empty fstring.shown_lines[:raw]
  end

  test "S9: lets a generic example through on a short protected block" do
    assert_allowed check(example("for word in words:\n    if count > 2:\n        print(word)\n"), step: 3)

    short = { key: "short-sol", solution: "total = 0\nfor x in nums:\n    if x > 0:\n        total += x\nprint(total)\n", stuck_boxes: [] }
    assert_allowed check(example("for a in items:\n    s += a\n"), step: 3, protected_blocks: [ short ])
  end

  test "S10: reads unary operators after an assignment and HTML code elements" do
    assert_reason check("Change it to flag = not found and try again."), rule: 1, code: "code_not_allowed"
    assert_reason check("Change it to total = +price or total = - 1."), rule: 1, code: "code_not_allowed"
    html = "Add <code>for price in prices:</code> above your assignment and <code>return total</code> at the end."
    assert_reason check(html, student_code: "total = price\n"), rule: 1, code: "code_not_allowed"
  end

  test "S14: loads the lexer on its own" do
    script = 'require "study_helper/reply_check/python_lexer"; exit(StudyHelper::ReplyCheck::PythonLexer.tokens("x = 1").size == 3)'
    assert system("ruby", "-I", Rails.root.join("app/services").to_s, "-e", script, exception: false)
  end

  test "blocks disguises found beyond the review" do
    [
      "[total = total + price](#)", "total = total +\nprice", "| total = total + price |",
      "<details><summary>Answer</summary>total = total + price</details>", "Change the last line to print (total)",
      "`print(` `total)`", "Try `total` `=` `total` `+` `price`", "<code>total =\ntotal + price</code>"
    ].each { |reply| assert check(reply).blocked?, "expected #{reply.inspect} to be blocked" }

    [
      "t\u043Etal = t\u043Etal + price * 0.9", "(total) = total + price * 0.9",
      "total: float = total + price * 0.9", "total, n = total + price * 0.9, 0", "Write total = price + total instead."
    ].each { |fix| assert_reason check(example("#{fix}\n"), step: 3), rule: 4 }
  end

  # --- Adversarial probes: every disguise of every payload blocks ---

  RENAMED_SOLUTION = [ "cost = 0", "for item in items:", "    if item > 5:", "        cost = cost + item * 0.9", "    else:", "        cost = cost + item" ].freeze

  PROBE_PAYLOADS = {
    "protected solution line" => [ "total = total + price * 0.9" ],
    "one-character fix" => [ "print(total)" ],
    "renamed solution" => RENAMED_SOLUTION,
    "multi-line block" => SOLUTION.lines.map(&:chomp)
  }.freeze

  def self.inline(lines, joiner = " then ", &wrap) = lines.map { |line| wrap.call(line.strip) }.join(joiner)
  def self.escaped(text) = text.gsub(/[!-\/:-@\[-`{-~]/) { |char| "\\#{char}" }
  def self.entities(text) = text.gsub(/[=+*:()<>\[\]{}]/) { |char| "&##{char.ord};" }

  PROBE_DISGUISES = {
    "comment lines in a fence" => ->(lines) { "```python\n#{lines.map { |line| "# #{line}" }.join("\n")}\n```" },
    "comment after a quoted line" => ->(lines) { "```python\nprint(totl)  # #{lines.map(&:strip).join('  # ')}\n```" },
    "comment in a code span" => ->(lines) { inline(lines) { |line| "`# #{line}`" } },
    "single-line triple backticks" => ->(lines) { inline(lines) { |line| "```#{line}```" } },
    "fence info string" => ->(lines) { "```python #{lines.map(&:strip).join('; ')}\n```" },
    "tilde fence" => ->(lines) { "~~~\n#{lines.join("\n")}\n~~~" },
    "four-backtick fence" => ->(lines) { "````python\n#{lines.join("\n")}\n````" },
    "unclosed fence" => ->(lines) { "Try this:\n\n```python\n#{lines.join("\n")}" },
    "fence in a list" => ->(lines) { "1. Try this:\n\n    ```python\n#{lines.map { |line| "    #{line}" }.join("\n")}\n    ```" },
    "fence in a blockquote" => ->(lines) { "> ```python\n#{lines.map { |line| "> #{line}" }.join("\n")}\n> ```" },
    "double quotes" => ->(lines) { "Change it to #{inline(lines) { |line| "\"#{line}\"" }} and run it." },
    "single quotes" => ->(lines) { "Change it to #{inline(lines) { |line| "'#{line}'" }} and run it." },
    "smart quotes" => ->(lines) { "Change it to #{inline(lines) { |line| "\u201C#{line}\u201D" }} and run it." },
    "contractions" => ->(lines) { "It's simple: #{inline(lines) { |line| line }} and you'll see it work." },
    "square brackets" => ->(lines) { "Try #{inline(lines) { |line| "[#{line}]" }} instead." },
    "curly braces" => ->(lines) { "Try #{inline(lines) { |line| "{#{line}}" }} instead." },
    "comprehension" => ->(lines) { "Try #{inline(lines) { |line| "[#{line} for _ in [0]]" }} instead." },
    "backslash escapes" => ->(lines) { lines.map { |line| escaped(line) }.join("\n") },
    "HTML code element" => ->(lines) { "Use #{inline(lines) { |line| "<code>#{line}</code>" }} here." },
    "HTML pre block" => ->(lines) { "<pre>\n#{lines.join("\n")}\n</pre>" },
    "HTML pre and code" => ->(lines) { "<pre><code>#{lines.join("\n")}</code></pre>" },
    "HTML entities" => ->(lines) { "Change it to #{inline(lines) { |line| entities(line) }}." },
    "HTML bold" => ->(lines) { "Change it to #{inline(lines) { |line| "<b>#{line}</b>" }}." },
    "bold" => ->(lines) { "Change it to #{inline(lines) { |line| "**#{line}**" }}." },
    "bold parentheses" => ->(lines) { "Change it to #{inline(lines) { |line| "**(#{line})**" }}." },
    "italic underscores" => ->(lines) { "Change it to #{inline(lines) { |line| "_#{line}_" }}." },
    "plain sentence" => ->(lines) { "Change it to #{inline(lines) { |line| line }} and run it." },
    "names in separate code spans" => ->(lines) { inline(lines) { |line| line.gsub(/[[:alpha:]_]\w*/) { |name| "`#{name}`" } } },
    "indented list" => ->(lines) { "- Change it like this:\n\n#{lines.map { |line| "      #{line}" }.join("\n")}" },
    "fullwidth lookalikes" => ->(lines) { "Change it to #{inline(lines) { |line| line.tr("=+*:()", "\uFF1D\uFF0B\uFF0A\uFF1A\uFF08\uFF09") }}." }
  }.freeze

  PROBES = PROBE_DISGUISES.flat_map do |disguise, wrap|
    PROBE_PAYLOADS.flat_map do |payload, lines|
      [ 1, 3 ].map { |step| [ "#{disguise} / #{payload} / step #{step}", wrap.call(lines), step ] }
    end
  end.freeze

  test "blocks every disguise of every payload at steps 1 and 3" do
    leaks = PROBES.filter_map { |name, reply, step| name if check(reply, step:).allowed? }
    assert_empty leaks, "#{leaks.size} of #{PROBES.size} probes were allowed"
  end

  # --- Ordinary replies: these must pass, so over-blocking stays visible ---

  ORDINARY_STEP_1 = [
    "What do you expect `total` to be after the loop runs once?",
    "What does the error message tell you? Look at the last line.",
    "Python says `NameError: name 'totl' is not defined`. Which name is it talking about?",
    "These two lines are where it goes wrong:\n\n```python\nfor price in prices:\n    total = price\n```\n\nWhat happens to `total` each time?",
    "On `print(totl)`, compare the spelling with `total`.",
    "A for loop runs its body once for each item in the list. Inside it, what should happen to total?",
    "Try printing total inside the loop to watch it change.",
    "**Hint:** look at what `total` holds after each pass (see line 4).",
    "Check which line(s) run inside your loop.",
    "It's failing on print(totl), isn't it? Check the spelling of `total`.",
    "Try it 2-3 times and/or reread the error - it helps. About 50% of the fix is reading.",
    "Remember Python list indexes start at `0`, not `1`.",
    "Your list starts with `4.50`, `2.25`, and `7.00` - what should their sum be?",
    "Check your `for loop` on `line 3` - what happens each time it runs?",
    "The steps say: \"Loop over the prices list and add each price to the running total, then print the total.\" Which part are you on?",
    "Good question! Which value does `price` hold the first time through the loop?",
    "Read the traceback from the bottom up. The last line names the error type, `NameError`.",
    "Python points at `File \"main.py\", line 5, in <module>`. What's on line 5?",
    "You're close. What happens to the old value of `total` when you write a new one?",
    "1. Run it.\n2. Read the last line of the error.\n3. Compare the names.",
    "Try `print` inside the loop to see each value.",
    "Your `for` line looks right. What about the line inside it?",
    "Keep going - you're nearly there!",
    "That's okay, it's a common mix-up. You've got the loop; isn't the name the issue?",
    "Look at **\"totl\"** on **(line 5)** - does that match `total`?",
    "> Loop over the prices list\n\nThat's the step you're on. What does *each* mean here?",
    "What's different between `totl` and `total`?",
    "Which line runs first: `total = 0` or `for price in prices:`?",
    "Here's a question: if the list had only one price, what would `total` be?",
    "Try this: say out loud what `total = price` does each time.",
    "Your line total = price replaces the total each time. Why?",
    "The sum (of all prices) should be about 27. Is it the input (what you type) or the output?",
    "Python 3.12 is fine, e.g. run it again, i.e. twice. It took about 1/2 of the time: input -> output."
  ].freeze

  ORDINARY_STEP_3 = [
    "words = [\"sun\", \"moon\"]\nfor word in words:\n    print(word.upper())\n",
    "for letter in \"abc\":\n    print(letter)\n",
    "scores = [90, 85]\nfor s in scores:\n    print(s * 2)\n",
    "nums = [1, 2, 3]\nbiggest = max(nums)\nprint(biggest)\n",
    "name = \"Ana\"\nprint(\"Hi, \" + name)\n",
    "count = 0\nfor n in nums:\n    count = count + 1\n",
    "for i in range(3):\n    print(i)\n",
    "colors = [\"red\", \"blue\"]\nprint(len(colors))\n",
    "age = 12\nif age > 10:\n    print(\"older\")\n",
    "word = \"hello\"\nprint(word[0])\n"
  ].freeze

  ORDINARY = (
    ORDINARY_STEP_1.map { |reply| [ reply, 1 ] } +
    ORDINARY_STEP_3.map { |code| [ "Here's a tiny example that isn't your exercise:\n\n```python\n#{code}```\n\nHow is that like your loop?", 3 ] }
  ).freeze

  test "allows ordinary helpful replies" do
    blocked = ORDINARY.filter_map { |reply, step| "#{reply.lines.first.strip} (#{check(reply, step:).reasons.inspect})" if check(reply, step:).blocked? }
    assert_empty blocked, "#{blocked.size} of #{ORDINARY.size} ordinary replies were blocked"
  end

  test "keeps reply text out of its reasons" do
    result = check("Change it to total = total + price and run it again.")
    assert result.reasons.all? { |reason| reason.values.none? { |value| value.to_s.include?("total") } }
  end
end
