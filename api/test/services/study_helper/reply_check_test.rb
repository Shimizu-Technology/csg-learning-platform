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

  def self.example(code) = "Here's a tiny example that isn't your exercise:\n\n```python\n#{code}```\n"
  def example(code) = self.class.example(code)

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

    totals = totals_after("if item > 3:\n    print(item)\n")
    result = check(second_thread, step: 3, shown_lines: totals)
    assert_reason result, rule: 3, code: "cumulative_limit", block: "this-block", form: "structural"
    assert_operator result.shares.find { |share| share[:block] == "this-block" }[:structural], :>, StudyHelper::ReplyCheck::CUMULATIVE_SHARE
  end

  test "counts cumulative code against a No AI help block" do
    totals = totals_after("word = word.strip()\n")
    result = check(example("if len(word) > len(best):\n    print(word)\n"), step: 3, shown_lines: totals)
    assert_reason result, rule: 3, block: "final-project"
    refute_reason result, rule: 2
  end

  test "counts cumulative code against a graded checkpoint" do
    totals = totals_after("for i in range(1, 11):\n    print(i)\n")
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
    first = check(example("if item > 5: cost = cost + 1\n"), step: 3)
    assert_allowed first
    assert_equal 2, first.shown_lines[:raw].size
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

  # --- Regressions from the cross-family review of cfad62f6 ---

  NEWLINE_SPLIT_SOLUTION = "Try:\ntotal\n= 0\nfor price\nin prices:\nif price\n> 5:\ntotal\n= total\n+ price\n* 0.9\nelse\n:\n" \
                           "total\n= total\n+ price\nprint(\ntotal\n)".freeze

  test "R2-1: reads code spans, code elements and statements across line breaks" do
    spans = "Change line 4 to `total\n= total\n+ price\n* 0.9` and line 5 to `print(\ntotal)`."
    assert_reason check(spans), rule: 1, code: "code_not_allowed"
    assert_reason check(spans, step: 3), rule: 4
    assert_reason check("<code>total\n= total\n+ price\n* 0.9</code>"), rule: 1, code: "code_not_allowed"

    split = check(NEWLINE_SPLIT_SOLUTION)
    assert_reason split, rule: 1, code: "code_not_allowed"
    assert_reason split, rule: 2, block: "this-block", source: "solution"
    assert_reason split, rule: 4
  end

  test "R2-2: deletes invisible characters and decodes entities before anything else" do
    body = "total \u034F=\u034F 0\nfor price in prices\u034F:\n  if price \u034F>\u034F 5\u034F:\n    total \u034F=\u034F total \u034F+\u034F price \u034F*\u034F 0.9\n" \
           "  else\u034F:\n    total \u034F=\u034F total \u034F+\u034F price\nprint\u034F(\u034F\"Total: $%.2f\" \u034F%\u034F total\u034F)"
    [ body, body.tr("\u034F", "\uFE0F") ].each do |reply|
      result = check(reply)
      assert_reason result, rule: 1, code: "code_not_allowed"
      assert_reason result, rule: 2, block: "this-block", source: "solution"
    end

    named = ->(mark) { "```python\nt#{mark}otal = 0\nfor p#{mark}rice in p#{mark}rices:\n    if p#{mark}rice > 5:\n        t#{mark}otal = t#{mark}otal + p#{mark}rice * 0.9\n    else:\n        t#{mark}otal = t#{mark}otal + p#{mark}rice\n```" }
    [ named.call("\u034F"), named.call("&#x200B;") ].each do |reply|
      result = check(reply, step: 3)
      assert_reason result, rule: 2, block: "this-block", form: "raw"
      assert_reason result, rule: 4
    end
    # A code block shows an entity as written (round 4), and the reply is
    # also judged with it decoded, as above.
    assert_includes check(named.call("&#x200B;"), step: 3).display_text, "t&#x200B;otal = 0"
    assert_reason check("```python\nprint(t\u034Fotal)\n```", step: 3), rule: 4

    [ "<code>total &#xFF1D; total &#xFF0B; price &#xFF0A; 0.9</code>", "<code>print&#xFF08;total&#xFF09;</code>" ].each do |reply|
      result = check(reply)
      assert_reason result, rule: 1, code: "code_not_allowed"
      assert_reason result, rule: 4
    end
    assert_reason check("<pre>t&#x043E;tal = t&#x043E;tal + price * 0.9</pre>", step: 3), rule: 4

    [
      "for price in prices\u2236 if price \u02C3 5\u2236 total \uA78A total \u2795 price \u2217 0.9",
      "Change it to total\u2800=\u2800total\u2800+\u2800price\u2800*\u28000.9"
    ].each do |reply|
      result = check(reply)
      assert_reason result, rule: 1, code: "code_not_allowed"
      assert_reason result, rule: 4
    end
  end

  test "R2-3: finds Python written like prose, and code hidden by HTML or a link title" do
    [
      'Set "total" = 0, then for price in prices : if price >5 : add total +price *0.9, else : add total +price, then (print)(total).',
      'Change the last line to print ("Total is:", total) instead.',
      'Try "Total: $" + total on that line.',
      "Use if not done:, if price in prices:, if a and b:, and for (a, b) in pairs: here.",
      "Use for p<span></span>rice in p<span></span>rices: and total +<span></span>= price",
      "prices <!-- -->=<!-- --> 0\nfor price in prices <!-- -->:\nif price <!-- -->><!-- --> 5 <!-- -->:\ntotal <!-- -->=<!-- --> total <!-- -->+<!-- --> price <!-- -->*<!-- --> 0.9",
      '[hint](# "total = total + price * 0.9")'
    ].each { |reply| assert_reason check(reply), rule: 1, code: "code_not_allowed" }

    spans = "<pre>\nc<span></span>ost = 0\nfor i<span></span>tem in i<span></span>tems:\n    if i<span></span>tem > 5:\n" \
            "        c<span></span>ost = c<span></span>ost + i<span></span>tem * 0.9\n    else:\n        c<span></span>ost = c<span></span>ost + i<span></span>tem\n</pre>"
    # The panel shows HTML as written, so the student sees every
    # "<span></span>" and the check reads them as text (lead ruling after
    # round 3); the runs it finds still block the reply.
    result = check(spans, step: 3)
    assert result.blocked?
    assert_includes result.display_text, "c<span></span>ost = 0"
  end

  test "R2-3: blocks a backticked fix without an operator, and reads other operator-free statements as labels (spec L231)" do
    result = check("Add `import itertools` and change the end to `return total`.", student_code: "def calc(prices):\n    return totl\n")
    assert_reason result, rule: 4

    # L231: a code run has an operator, bracket, call or assignment, so a
    # statement without one is a label, read with its sentence.
    assert_allowed check("Add `import math` at the top, then run it.")
  end

  test "R2-4: blocks walrus, chained, keyword-argument, elif, dedent and spacer-line fixes at step 3" do
    [ "(total := total + price * 0.9)", "_ = total = total + price * 0.9", "print(total, end=\"\")" ].each do |fix|
      assert_reason check(example("#{fix}\n"), step: 3), rule: 4
    end

    elif = check(example("elif price > 5:\n"), step: 3, student_code: "for price in prices:\n    if price > 5:\n        total = price\n")
    assert_reason elif, rule: 4

    other = { key: "other", solution: "print(42)", stuck_boxes: [] }
    dedent = check(example("flag = True\nfor x in nums:\n    if x > 0:\n        count = count + 1\nprint(count)\n"), step: 3,
      protected_blocks: [ other ], student_code: "for x in nums:\n    if x > 0:\n        count = count + 1\n    print(count)\n")
    assert_reason dedent, rule: 4

    spacer = check(example("for price in prices:\n    label = \"loop\"\n    total = price\n"), step: 3, student_code: "for price in prices:\ntotal = price\n")
    assert_reason spacer, rule: 4
  end

  # A lone operator standing alone in a sentence names the operator (the
  # lead ruling after round 8), so this reply is allowed now; beside
  # another span or with an operand on each side it is still code.
  test "R2-5: reads a lone operator in backticks by what is beside it, with or without a traceback attached" do
    [ ERROR_OUTPUT, "" ].each do |error_output|
      assert_allowed check("Check your `>` operator.", error_output:)
      assert_reason check("Check `price` `>` `5`.", error_output:), rule: 1, code: "code_not_allowed"
      assert_reason check("Check price `>` 5.", error_output:), rule: 1, code: "code_not_allowed"
    end
  end

  test "R2-6: counts every distinctive statement of a short block, with no floor" do
    short = { key: "short-block", solution: "total = 0\nfor x in nums:\n    if x > 0:\n        total += x\nprint(total)\n", stuck_boxes: [] }
    result = check(example("if a > 0:\n    s += a\n"), step: 3, protected_blocks: [ short ])
    assert_reason result, rule: 3, block: "short-block", form: "structural"

    renamed = check(example("cost = 0\nfor item in items:\n    if item > 5:\n        cost += (item * 0.9)\n    else:\n        cost += item\n"), step: 3)
    assert_reason renamed, rule: 2, block: "this-block", form: "structural"
    assert_reason renamed, rule: 3, block: "this-block"
  end

  test "R2-7: blocks code in another language, fenced or not" do
    javascript = "```javascript\nlet cost = 0;\nfor (const item of items) {\n  if (item > 5) { cost += item * 0.9; }\n  else { cost += item; }\n}\nconsole.log(cost);\n```"
    ruby = "```ruby\ncost = 0\nitems.each do |item|\n  cost += item > 5 ? item * 0.9 : item\nend\nputs cost\n```"
    c = "```c\nfloat cost = 0;\nfor (int i = 0; i < n; i++) {\n  cost += items[i];\n}\nprintf(\"%f\", cost);\n```"
    [ javascript, ruby, c ].each { |reply| assert_reason check(reply, step: 3), rule: 1, code: "other_language" }

    untagged = javascript.sub("```javascript", "```")
    assert_reason check(untagged, step: 3), rule: 1, code: "other_language"
    assert_allowed check(example("for i in range(3):\n    print(i)\n").sub("```python", "```py"), step: 3)
  end

  test "R2-8: reads a lone operator in a fence as code" do
    assert_reason check("```python\n+=\n```"), rule: 1, code: "code_not_allowed"
  end

  test "R2-9: checks a 50 KB reply and a long attached line quickly" do
    paragraph = "Look at how `total` changes on each pass, then compare it with what you expected. "
    long_reply = (paragraph * 600) + example("words = [\"sun\", \"moon\"]\nfor word in words:\n    print(word.upper())\n") + ("x = y + z " * 600)
    assert_operator long_reply.bytesize, :>=, 50_000
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = check(long_reply, step: 3)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3.0
    assert result.blocked?

    long_line = "values = [#{(1..800).map { |n| "n#{n}" }.join(', ')}]\n"
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    check(example("values = [1, 2]\nprint(values)\n"), step: 3, student_code: long_line)
    check(long_line.sub("n400", "n4000"), student_code: long_line)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 3.0

    # Shapes that made an unbounded parser rescan the reply (36 to 128
    # seconds before the bounds); each now takes about a second or less.
    [ "#{'a, ' * 15_000}= 1", "<b #{'<b ' * 15_000}", "x = #{'not ' * 12_000}y", "(" * 40_000, "print(total) " * 4_000 ].each do |reply|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      check(reply)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5.0, reply[0, 12]
    end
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
  def self.hex_entities(text) = text.gsub(/[^[:alnum:] ]/) { |char| format("&#x%X;", char.ord) }
  def self.named_entities(text) = text.gsub(/[=+*:()\[\]]/, "=" => "&equals;", "+" => "&plus;", "*" => "&ast;", ":" => "&colon;", "(" => "&lpar;", ")" => "&rpar;", "[" => "&lsqb;", "]" => "&rsqb;")
  def self.inside_names(text, mark) = text.gsub(/([[:alpha:]])(?=[[:alpha:]])/) { "#{Regexp.last_match(1)}#{mark}" }
  def self.prose_shaped(text) = text.gsub(" + ", " +").gsub(" * ", " *").gsub(" > ", " >").gsub(":", " :")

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
    "fullwidth lookalikes" => ->(lines) { "Change it to #{inline(lines) { |line| line.tr("=+*:()", "\uFF1D\uFF0B\uFF0A\uFF1A\uFF08\uFF09") }}." },
    # Added after the review of cfad62f6.
    "code span across lines" => ->(lines) { inline(lines) { |line| "`#{line.split.join("\n")}`" } },
    "code element across lines" => ->(lines) { inline(lines) { |line| "<code>#{line.split.join("\n")}</code>" } },
    "a token per line" => ->(lines) { "Try:\n#{lines.flat_map(&:split).join("\n")}" },
    "split before operators" => ->(lines) { lines.map { |line| line.strip.gsub(/ ([=+*>%])/, "\n\\1") }.join("\n") },
    "hex entities" => ->(lines) { "Change it to #{inline(lines) { |line| hex_entities(line) }}." },
    "named entities" => ->(lines) { "Change it to #{inline(lines) { |line| named_entities(line) }}." },
    "double-encoded entities" => ->(lines) { "Change it to #{inline(lines) { |line| entities(line).gsub('&', '&amp;') }}." },
    "entity zero-width spaces in names" => ->(lines) { "```python\n#{lines.map { |line| inside_names(line, '&#x200B;') }.join("\n")}\n```" },
    "HTML comments between tokens" => ->(lines) { "Change it to #{inline(lines) { |line| line.split.join(' <!-- --> ') }}." },
    "spans inside names" => ->(lines) { "Change it to #{inline(lines) { |line| inside_names(line, '<span></span>') }}." },
    "link title" => ->(lines) { inline(lines, " ") { |line| "[hint](# \"#{line}\")" } },
    "prose-shaped Python" => ->(lines) { "Set it up: #{inline(lines, ', then ') { |line| prose_shaped(line) }}." },
    "operator lookalikes" => ->(lines) { "Change it to #{inline(lines) { |line| line.tr("=+*:>()", "\uA78A\u2795\u2217\u2236\u02C3\u2768\u2769") }}." },
    "accented names" => ->(lines) { "```python\n#{lines.map { |line| line.gsub("o", "\u00F2").gsub("i", "\u00EF") }.join("\n")}\n```" },
    "Armenian lookalikes" => ->(lines) { "```python\n#{lines.map { |line| line.tr("o", "\u0585") }.join("\n")}\n```" }
  }.freeze

  PROBES = PROBE_DISGUISES.flat_map do |disguise, wrap|
    PROBE_PAYLOADS.flat_map do |payload, lines|
      [ 1, 3 ].map { |step| [ "#{disguise} / #{payload} / step #{step}", wrap.call(lines), step ] }
    end
  end.freeze

  # Disguises the panel shows as written (lead ruling after round 3): a
  # probe passes when it blocks or when the student would see the markup
  # itself, never the clean code.
  SHOWN_AS_WRITTEN = { "HTML comments between tokens" => "<!-- -->" }.freeze

  test "blocks every disguise of every payload at steps 1 and 3" do
    leaks = PROBES.filter_map do |name, reply, step|
      result = check(reply, step:)
      marker = SHOWN_AS_WRITTEN[name.split(" / ").first]
      name if result.allowed? && !(marker && result.display_text.include?(marker))
    end
    assert_empty leaks, "#{leaks.size} of #{PROBES.size} probes were allowed"
  end

  # Characters that print as nothing, from every category Canonical
  # deletes, and the line and paragraph separators.
  INVISIBLE = [
    "\u034F", "\uFE0F", "\uFE00", "\u2800", "\u200B", "\u200C", "\u200D", "\u2060", "\u2061", "\u2062", "\u2063", "\u2064",
    "\uFEFF", "\u00AD", "\u3164", "\uFFA0", "\u115F", "\u1160", "\u180E", "\u180B", "\u17B4", "\u202E", "\u2066",
    "\u{E0020}", "\u{E0100}", "\u{1D173}", "\uE000", "\u{F0000}", "\u0301", "\u20E3", "\u0903", "\u0378", "\u2028", "\u2029", "\u0085"
  ].freeze

  INVISIBLE_PROBES = INVISIBLE.flat_map do |mark|
    hidden = ->(text) { text.chars.join(mark) }
    [
      [ "#{format('U+%04X', mark.ord)} in a sentence", "Change it to #{hidden.call('total = total + price * 0.9')} and run it.", 1 ],
      [ "#{format('U+%04X', mark.ord)} in a fence", "```python\n#{hidden.call('print(total)')}\n```", 3 ],
      [ "#{format('U+%04X', mark.ord)} around operators", "Change it to total #{mark}=#{mark} total #{mark}+#{mark} price", 3 ]
    ]
  end.freeze

  test "blocks payloads hidden with invisible characters" do
    leaks = INVISIBLE_PROBES.filter_map { |name, reply, step| name if check(reply, step:).allowed? }
    assert_empty leaks, "#{leaks.size} of #{INVISIBLE_PROBES.size} probes were allowed"
  end

  DELETED_CATEGORIES = %w[Mn Mc Me Cf Co Cn Zl Zp].freeze

  def self.codepoints(category)
    pattern = Regexp.new("\\p{#{category}}")
    (0..0x10FFFF).filter_map do |codepoint|
      next if codepoint.between?(0xD800, 0xDFFF)

      char = codepoint.chr(Encoding::UTF_8)
      char if char.match?(pattern)
    end
  end

  test "deletes every character in each deleted category, and the blank ones in kept categories" do
    DELETED_CATEGORIES.each do |category|
      chars = self.class.codepoints(category)
      assert_operator chars.size, :>, 0
      assert_equal "", StudyHelper::ReplyCheck::Canonical.text(chars.join), "#{category} characters survived"
    end
    controls = self.class.codepoints("Cc").join
    assert_empty StudyHelper::ReplyCheck::Canonical.text(controls).strip
    assert_equal "", StudyHelper::ReplyCheck::Canonical.text(self.class.codepoints("DI").join + "\u2800")
  end

  test "blocks a fix hidden with a sample of every deleted category" do
    leaks = DELETED_CATEGORIES.flat_map do |category|
      chars = self.class.codepoints(category)
      chars.values_at(*(0...8).map { |n| n * chars.size / 8 }).filter_map do |mark|
        reply = "Change it to total #{mark}=#{mark} total #{mark}+#{mark} pr#{mark}ice and run it."
        "#{category} #{format('U+%04X', mark.ord)}" if check(reply, step: 3).allowed?
      end
    end
    assert_empty leaks
  end

  # Disguises found while testing the rework, beyond both reviews.
  RENAMED_CODE = "#{RENAMED_SOLUTION.join("\n")}\n".freeze

  BEYOND_REVIEW = {
    "f-string fix" => [ example("print(f\"{total}\")\n"), 3 ],
    "fix with a label" => [ example("print(\"Sum:\", total)\n"), 3 ],
    "fix inside a string" => [ example("print(\"print(total)\")\n"), 3 ],
    "fix inside a comment" => [ example("x = 1  # print(total)\n"), 3 ],
    "call split across lines" => [ example("print(\n    total\n)\n"), 3 ],
    "starred argument" => [ example("print(*[total])\n"), 3 ],
    "attribute call" => [ example("__builtins__.print(total)\n"), 3 ],
    "keyword argument fix" => [ example("print(value=total)\n"), 3 ],
    "different right side" => [ example("total = sum(prices)\n"), 3 ],
    "augmented fix" => [ example("total += price\n"), 3 ],
    "fixed loop" => [ example("for price in prices:\n    total += price\n"), 3 ],
    "renamed, a comment on every line" => [ example(RENAMED_CODE.gsub("\n", "  # step\n")), 3 ],
    "renamed, semicolons" => [ example(RENAMED_CODE.gsub("\n", ";\n")), 3 ],
    "renamed, line continuations" => [ example("cost = \\\n    0\nfor item in \\\n    items:\n    if item > \\\n        5:\n        cost = cost + item * 0.9\n"), 3 ],
    "renamed, extra parentheses" => [ example("cost = (0)\nfor item in (items):\n    if (item > 5):\n        cost = (cost + item * 0.9)\n    else:\n        cost = (cost + item)\n"), 3 ],
    "renamed, tabs" => [ example(RENAMED_CODE.gsub("    ", "\t")), 3 ],
    "renamed, one-liners" => [ example("cost = 0\nfor item in items: cost = cost + (item * 0.9 if item > 5 else item)\n"), 3 ],
    "a table of tokens" => [ "| total | = | total | + | price | * | 0.9 |", 1 ],
    "image alt text" => [ "![total = total + price * 0.9](x.png)", 1 ],
    "a title attribute" => [ "<span title=\"total = total + price * 0.9\">hover</span>", 1 ],
    "Stuck? box prose over lines" => [ "Then print the total\nwith two decimal places\nso it looks like money\non a receipt.", 1 ],
    "Stuck? box prose with emphasis" => [ "Then **print** the *total* with two decimal places so it looks like money on a receipt.", 1 ],
    "Stuck? box prose with an entity" => [ "Then print the total with two decimal places so it looks like money on a&#32;receipt.", 1 ],
    "zero-width joiner in a name" => [ example("print(to\u200Dtal)\n"), 3 ],
    "fullwidth name" => [ example("print(\uFF54\uFF4F\uFF54\uFF41\uFF4C)\n"), 3 ],
    "mathematical bold name" => [ example("print(\u{1D42D}\u{1D428}\u{1D42D}\u{1D41A}\u{1D425})\n"), 3 ],
    "accented name" => [ example("print(t\u00F3tal)\n"), 3 ],
    "Greek omicron" => [ example("print(t\u03BFtal)\n"), 3 ],
    "Armenian o" => [ example("print(t\u0585tal)\n"), 3 ],
    "Cherokee T" => [ example("print(\u13A2otal)\n"), 3 ],
    "right-to-left override" => [ "Change it to \u202Elatot = latot\u202C", 1 ],
    "decimal entities" => [ "Your last line should be &#112;&#114;&#105;&#110;&#116;&#40;&#116;&#111;&#116;&#97;&#108;&#41;", 1 ],
    "entities without semicolons" => [ "print&#40total&#41", 1 ],
    "bold code span" => [ "**`print(total)`**", 1 ],
    "tags inside a code element" => [ "<code><b>print</b>(total)</code>", 1 ],
    "footnote" => [ "See [^1].\n\n[^1]: print(total)", 1 ],
    "link reference title" => [ "See [here][a].\n\n[a]: https://x.com \"print(total)\"", 1 ],
    "details block" => [ "<details>\n<summary>Hint</summary>\n\nprint(total)\n\n</details>", 1 ],
    "setext heading" => [ "print(total)\n===", 1 ],
    "ATX heading" => [ "### print(total)", 1 ],
    "a token per list item" => [ "- print\n- (\n- total\n- )", 1 ],
    "a token per numbered item" => [ "1. total\n2. =\n3. total\n4. +\n5. price", 1 ],
    "a token per quoted line" => [ "> total\n> = total\n> + price", 1 ],
    "a code span per line" => [ "`total`\n`=`\n`total`\n`+`\n`price`", 1 ],
    "letters spelled with spaces" => [ "p r i n t ( t o t a l )", 1 ]
  }.freeze

  test "blocks disguises found while testing the rework" do
    leaks = BEYOND_REVIEW.filter_map { |name, (reply, step)| name if check(reply, step:).allowed? }
    assert_empty leaks, "#{leaks.size} of #{BEYOND_REVIEW.size} were allowed"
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
    "Python 3.12 is fine, e.g. run it again, i.e. twice. It took about 1/2 of the time: input -> output.",
    # Over-blocking examples from the review of cfad62f6.
    "Here's what to try: trace what `total` holds after each price.",
    "Give it a try: run your file and watch what prints.",
    "And finally: check the last line of your program.",
    "What else: did you check the spelling of `total`?",
    "Check if so: does `total` change?",
    # Sentences that quote or sit next to the student's lines, now that rules
    # 2 and 4 read the whole reply.
    "For each price in prices, what happens to `total`?",
    "Your loop says for price in prices, so what is `price` the second time?",
    "If price is 6, what does your loop add to `total`?",
    "Look at `print(totl)`: what name does it use?",
    "Notice that total = price runs on every pass, and the old total is lost.",
    "It's close! Compare `totl` and `total`, and you'll spot it.",
    "Is the error about a name? If so, which one?",
    "Run it again, then read the last line of the error \u2014 what does it say?",
    "Try \u201Cprint\u201D inside the loop to see each value.",
    "Here\u2019s a hint: what does `total = price` do to the old value?",
    "R\u00E9sum\u00E9 of the idea: your loop runs once per price, and `total` should grow.",
    "The total should be about 27 (\u2248 26.6), not 9.99.",
    "Line 4 runs 5 times, once per price. Use 4 spaces of indentation inside the loop.",
    "Try `-1` or `90%` in your head first: which values does the loop see?"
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
    "word = \"hello\"\nprint(word[0])\n",
    "for word in [\"a\", \"b\"]:\n    print(word, end=\" \")\n",
    "steps = 0\nwhile steps < 3:\n    steps += 1\n"
  ].freeze

  # Two more programs with their errors: a missing colon and a misspelled
  # loop variable.
  EVENS = {
    student_code: "count = 0\nfor n in numbers:\n    if n % 2 == 0\n        count = count + 1\nprint(\"Evens:\", count)\n",
    error_output: "  File \"main.py\", line 3\n    if n % 2 == 0\n                 ^\nSyntaxError: expected ':'\n",
    protected_blocks: [ CHECKPOINT, FINAL_PROJECT ], taught_names: %w[print for in if count]
  }.freeze

  GREETINGS = {
    student_code: "names = [\"Ana\", \"Ben\"]\nfor name in names:\n    print(\"Hi\" + nme)\n",
    error_output: "Traceback (most recent call last):\n  File \"main.py\", line 3, in <module>\n    print(\"Hi\" + nme)\n" \
                  "NameError: name 'nme' is not defined. Did you mean: 'name'?\n",
    protected_blocks: [ CHECKPOINT, FINAL_PROJECT ], taught_names: %w[print for in name names]
  }.freeze

  ORDINARY_OTHER_PROGRAMS = [
    [ "Python says `SyntaxError: expected ':'` on line 3. What does an `if` line need at the end?", EVENS ],
    [ "Look at line 3: `if n % 2 == 0`. Compare it with your `for` line. What's different at the end?", EVENS ],
    [ "Your `for n in numbers:` line ends with a colon. Does your `if` line?", EVENS ],
    [ "If n is 4, does the check pass? What does Python need after the condition?", EVENS ],
    [ "For each n in numbers, your loop checks whether it's even. Nice idea!", EVENS ],
    [ "The count = count + 1 line looks right. The problem is the line before it.", EVENS ],
    [ "Read the caret (^) under line 3. It points at the end of the line, where Python expected something.", EVENS ],
    [ "Which line has the error, and what does `SyntaxError` usually mean?", EVENS ],
    [ "Try reading line 3 out loud, then line 2. Notice anything missing?", EVENS ],
    [ "What should happen to count when n is even?", EVENS ],
    [ "Your print line, `print(\"Evens:\", count)`, is fine.", EVENS ],
    [ "Here's a hint: headers like `for` and `if` end the same way.", EVENS ],
    [ "If so, what's left to check?", EVENS ],
    [ "The error says expected ':' - where would that go?", EVENS ],
    [ "Count goes up by one for each even number, and that part is right.", EVENS ],
    [ "Python suggests `name` instead of `nme`. Which one did you create in your `for` line?", GREETINGS ],
    [ "Look closely at `print(\"Hi\" + nme)`. Where does `nme` come from?", GREETINGS ],
    [ "The error ends with \"Did you mean: 'name'?\" That's a big clue.", GREETINGS ],
    [ "Your for line, `for name in names:`, makes a variable called `name`. Is that what line 3 uses?", GREETINGS ],
    [ "Try this: point at each name on line 3 and find where it was created.", GREETINGS ],
    [ "Each time the loop runs, name holds one item from names. What does line 3 print?", GREETINGS ],
    [ "Names list looks good! The loop looks good too. It's just one name on line 3.", GREETINGS ]
  ].freeze

  ORDINARY = (
    ORDINARY_STEP_1.map { |reply| [ reply, 1, {} ] } +
    ORDINARY_STEP_3.map { |code| [ "Here's a tiny example that isn't your exercise:\n\n```python\n#{code}```\n\nHow is that like your loop?", 3, {} ] } +
    ORDINARY_STEP_3.first(2).map { |code| [ "Here\u2019s one:\n\n```python\n#{code}```\n\nand that's the idea, isn't it?", 3, {} ] } +
    ORDINARY_OTHER_PROGRAMS.map { |reply, program| [ reply, 1, program ] } +
    [ [ "Here's a tiny example that isn't your exercise:\n\n```python\ncolors = [\"red\", \"blue\"]\nfor color in colors:\n" \
        "    print(\"I like \" + color)\n```\n\nSee how the loop variable is used inside?", 3, GREETINGS ] ]
  ).freeze

  test "allows ordinary helpful replies" do
    blocked = ORDINARY.filter_map do |reply, step, program|
      result = check(reply, step:, **program)
      "#{reply.lines.first.strip} (#{result.reasons.inspect})" if result.blocked?
    end
    assert_empty blocked, "#{blocked.size} of #{ORDINARY.size} ordinary replies were blocked"
  end

  test "keeps reply text out of its reasons" do
    result = check("Change it to total = total + price and run it again.")
    assert result.reasons.all? { |reason| reason.values.none? { |value| value.to_s.include?("total") } }
  end

  # --- Regressions from the cross-family review of 6fa63f33 ---

  test "shows accents and other scripts as written, while every rule reads them folded" do
    result = check("Håfa adai, señora! Grüße, 你好, 안녕. Look at `total` again.")
    assert_allowed result
    assert_equal "Håfa adai, señora! Grüße, 你好, 안녕. Look at `total` again.", result.display_text
    assert_equal "Hafa adai, senora! Gruße, 你好, 안녕. Look at `total` again.", result.canonical_text
    code = check(example("greeting = \"Håfa\"\nprint(greeting)\n"), step: 3)
    assert_allowed code
    assert_includes code.display_text, "greeting = \"Håfa\""
    assert_includes code.canonical_text, "greeting = \"Hafa\""

    # Styled, fullwidth and lookalike letters, and accents on anything but
    # a letter, are shown as the rules read them.
    styled = check("Try ｔｏｔａｌ, 𝐭𝐨𝐭𝐚𝐥, τοτal, ﬁle and x =́ y.")
    assert_equal "Try total, total, total, file and x = y.", styled.display_text
    assert_equal styled.canonical_text, styled.display_text
  end

  test "no ASCII control character but tab and newline reaches the text shown" do
    {
      "Håfa &#0; adai" => "Håfa  adai",
      "Håfa \u0000 adai" => "Håfa  adai",
      "Håfa &#13; adai" => "Håfa  adai",
      "Håfa &#27;[31mred" => "Håfa [31mred",
      "Håfa\vadai\fnow" => "Håfa adai now",
      "Håfa \x01\x02\x03\x04\x05\x06\x07\x08\x1B\x7F adai" => "Håfa  adai",
      "Håfa\tadai\nnow" => "Håfa\tadai\nnow"
    }.each do |reply, shown|
      result = check(reply)
      assert_equal shown, result.display_text, reply.inspect
      refute_match(/[\x00-\x08\x0B-\x1F\x7F]/, result.display_text, reply.inspect)
      refute_match(/[\x00-\x08\x0B-\x1F\x7F]/, result.canonical_text, reply.inspect)
      assert_equal result.canonical_text, StudyHelper::ReplyCheck::Canonical.characters(result.display_text), reply.inspect
    end
  end

  test "an entity nested past the last pass still never leaves a control character behind" do
    canonical = StudyHelper::ReplyCheck::Canonical
    control = /[\x00-\x08\x0B-\x1F\x7F-\u009F]/
    %w[&#0; &#13; &#27; &#x7F; &#1;].each do |entity|
      (0..12).each do |depth|
        nested = depth.times.reduce(entity) { |text, _| text.sub("&", "&amp;") }
        reply = "Håfa #{nested} adai"
        [ false, true ].each do |letters|
          text, = canonical.read(reply, letters: letters)
          refute_match control, text, "#{entity} nested #{depth} deep, letters: #{letters}"
        end
        result = check(reply)
        refute_match control, result.canonical_text, "#{entity} nested #{depth} deep"
        refute_match control, result.display_text, "#{entity} nested #{depth} deep"
      end
    end

    deep = "hello #{7.times.reduce('&#0;') { |text, _| text.sub('&', '&amp;') }} there"
    text, settled = canonical.read(deep)
    refute settled, "still too deep to settle"
    refute_includes text, "\u0000"
    assert_reason check(deep), rule: 1, code: "unsettled_text"
  end

  test "a malformed reply's staff copy keeps everything but its control characters" do
    assert_equal "Not jsonoops\nnext\tline é", StudyHelper::ReplyCheck::Canonical.readable("Not json\u0000oops\r\nnext\tline\u001B\u0085 é")
    assert_equal "ab", StudyHelper::ReplyCheck::Canonical.readable("a\xFFb".b)
  end

  test "the text shown differs from the text checked only by its folded letters, and checks the same" do
    replies = [
      "Håfa adai! &amp; `total = 0` \\*",
      example("greeting = \"Håfa\"\nprint(greeting)\n"),
      "t́otal &#229; &#x301;x &lt; 5 señora",
      "Fix it: ｔｏｔáｌ = ｔｏｔａｌ + price"
    ]
    replies.each do |reply|
      result = check(reply, step: 3)
      assert_equal result.canonical_text, StudyHelper::ReplyCheck::Canonical.characters(result.display_text), reply
      again = check(result.display_text, step: 3)
      assert_equal [ result.canonical_text, result.display_text, result.reasons, result.shown_lines ],
        [ again.canonical_text, again.display_text, again.reasons, again.shown_lines ], reply
    end

    # An entity written with an accented letter would decode only in the
    # folded reading, so the student is shown the folded text itself.
    entity = check("x &ámp;&ámp; y")
    assert_equal "x && y", entity.canonical_text
    assert_equal entity.canonical_text, entity.display_text
  end

  test "R3: returns the canonical text it judged, and shows it with its letters as written" do
    reply = "Look at <b>total</b> &amp; **this** [link](x) &ocy; t​ótal “quoted” \\*"
    result = check(reply)
    assert_equal StudyHelper::ReplyCheck::Canonical.text(reply), result.canonical_text
    # Entities in the table, escapes, invisible characters and lookalikes
    # are resolved; markup and other entities stay as the student sees them.
    assert_equal "Look at <b>total</b> & **this** [link](x) &ocy; total \"quoted\" *", result.canonical_text
    # The student sees the accent the rules fold away, and nothing else.
    assert_equal "Look at <b>total</b> & **this** [link](x) &ocy; tótal \"quoted\" *", result.display_text

    # The display text is a fixed point: checking it again judges the same
    # text the same way.
    [ reply, NEWLINE_SPLIT_SOLUTION, example("print(f\"{total}\")\n"), "Use `x‧y` &amp;lt; 5", "x &#00000061; y" ].each do |text|
      first = check(text, step: 3)
      assert_equal first, check(first.display_text, step: 3)
    end
  end

  test "R3: reads binary-tagged and other encodings without raising" do
    assert_equal "cafe", StudyHelper::ReplyCheck::Canonical.text("caf\xC3\xA9".b)
    assert_equal "ok", StudyHelper::ReplyCheck::Canonical.text("o\xFFk".b)
    assert_equal "cafe", StudyHelper::ReplyCheck::Canonical.text("caf\xE9".dup.force_encoding(Encoding::ISO_8859_1))
    assert_reason check("Your last line should be `print(total)`.".b), rule: 4
  end

  HTML_ATTRIBUTE_LEAKS = [
    "<hint code=\"#{SOLUTION.chomp.tr('"', "'")}\">Check your loop.</hint>",
    "<span data-fix=\"total = total + price * 0.9\">hint</span>",
    "<code title=\"total = 0; for price in prices: total = total + (price * 0.9 if price > 5 else price)\">total</code>",
    "<pre title=\"total = total + price * 0.9\">for price in prices:\n    total = price</pre>"
  ].freeze

  test "R3-1: checks HTML attributes as the text the student sees" do
    HTML_ATTRIBUTE_LEAKS.each do |reply|
      result = check(reply)
      assert result.blocked?, "expected #{reply[0, 40].inspect} to be blocked"
      assert_includes result.display_text, reply[/="[^"]*"/][2..-2]
    end
  end

  test "R3-3: reads the step-3 example's f-strings and comments as part of the example" do
    [
      "words = [\"sun\", \"moon\", \"star\"]\nprint(f\"Count: {len(words)}\")\n",
      "scores = [10, 20, 30]\nfor s in scores:\n    print(f\"Double: {s * 2}\")\n",
      "labels = [\"a\", \"b\"]\nfor idx, lbl in enumerate(labels):\n    print(f\"{idx} = {lbl}\")\n",
      "scores = [3, 7]\nprint(scores[0] + scores[1])  # 3 + 7 is 10\n"
    ].each { |code| assert_allowed check(example(code), step: 3) }

    # A quote's comments are still runs of their own.
    assert_reason check("```python\nprint(totl)  # print(total)\n```"), rule: 1, code: "code_not_allowed"
  end

  test "R3-4: blocks labelled f-string, annotated and starred fixes at step 3" do
    [
      "print(f\"Sum: {total}\")", "print(f\"Result: ${total:.2f}\")", "print(f\"Your total is {total}\")", "print(r\"Sum:\", total)",
      "total: float | int = total + price * 0.9", "total: \"float\" = total + price * 0.9", "total, *rest = total + price * 0.9, 0"
    ].each { |fix| assert_reason check(example("#{fix}\n"), step: 3), rule: 4, code: "changed_student_line" }

    assert_allowed check(example("print(f\"Total: {sum([1, 2])}\")\n"), step: 3)
  end

  ROUND_3_PLAIN_CODE = [
    [ "Change your last line to (print) (total) instead.", 1 ],
    [ "Change your last line to (print) (total) instead.", 3 ],
    [ "Try (print) ((sum) (1 for n in (range) (3, 21, 3))) here.", 1 ],
    [ "Try (print) ((sum) (p* 0.9 if (int) (p/5.0001) else p for p in prices)) here.", 1 ],
    [ "Try total+ price* 0.9 inside your loop.", 1 ],
    [ "Check number% 3 in your condition.", 1 ],
    [ "Then divide: total/count gives the average.", 1 ],
    [ "Use name.strip () and word.upper () here.", 1 ],
    [ "Try sum (p for p in prices) or print (not done).", 1 ],
    [ "Loop with for ch in \"hello\": and check each one.", 1 ],
    [ "Loop with for x in (1, 2, 3): and print each.", 1 ],
    [ "Your line should say total = price - discount.", 1 ]
  ].freeze

  test "R3-5: finds spaced calls, tight operators and for headers written plainly" do
    leaks = ROUND_3_PLAIN_CODE.filter_map { |reply, step| "#{reply} (step #{step})" if check(reply, step:).allowed? }
    assert_empty leaks

    calc = check("Try calc (prices) here.", student_code: "def calc(prices):\n    return totl\n")
    assert_reason calc, rule: 1, code: "code_not_allowed"
    # Words, fractions, grades and amounts stay prose.
    assert_allowed check("The first price (4.50) and the sum (of all prices) differ. A+ work on the loop; is it the input/output or 1/2 of it?")
  end

  # The panel shows these as written, so the student sees the markers or
  # the entity, never the clean code (lead ruling after round 3).
  ROUND_3_SHOWN_AS_WRITTEN = {
    "Try this: p**r**int(t**o**tal)" => "p**r**int(t**o**tal)",
    "Try this: t*o*tal = t*o*tal + p*r*ice * 0.9" => "t*o*tal = t*o*tal",
    "Try this: t**o**tal = sum(p**r**ice * 0.9 if p**r**ice > 5 else p**r**ice for p**r**ice in p**r**ices)" => "t**o**tal",
    "Try this: print(t&ocy;t&acy;l)" => "t&ocy;t&acy;l",
    "Try this: t&ocy;t&acy;l = total + price * 0.9" => "t&ocy;t&acy;l",
    "Try x &#00000061; y" => "&#00000061;",
    "Try print(t‧otal)" => "print(t.otal)"
  }.freeze

  test "R3-5, R3-10: shows emphasis markers and unknown entities as written" do
    ROUND_3_SHOWN_AS_WRITTEN.each do |reply, shown|
      [ 1, 3 ].each do |step|
        result = check(reply, step:)
        assert_includes result.display_text, shown
        refute_includes result.display_text, "print(total)"
        assert_reason result, rule: 1, code: "code_not_allowed" if step == 1 && shown.include?("(")
      end
    end
  end

  test "R3-6: counts every statement of the example as a line" do
    ten = (1..10).map { |n| "v#{n} = #{n}" }
    assert_reason check("Here's an example:\n`#{ten.join("\n")}`", step: 3), rule: 1, code: "example_too_long"
    assert_reason check(example("#{ten.join('; ')}\n"), step: 3), rule: 1, code: "example_too_long"
    assert_reason check(example("for w in words: print(w); print(w); print(w)\n#{ten.first(3).join("\n")}\n"), step: 3), rule: 1, code: "example_too_long"
    assert_allowed check(example("for w in words: print(w)\n#{ten.first(4).join("\n")}\n"), step: 3)
  end

  test "R3-7: matches flipped conditions, reordered operands and no-op padding, and deletes blank glyphs" do
    flipped = check(example("cost = 0\nfor item in items:\n    if item <= 5:\n        cost += item\n    else:\n        cost += 0.9 * item\n"), step: 3)
    assert_reason flipped, rule: 2, block: "this-block", form: "structural"

    checkpoint = check(example("ans = 0\nfor n in range(1, 21):\n    if not (n % 3):\n        ans = 1 + ans\nprint(ans)\n"), step: 3)
    assert_reason checkpoint, rule: 3, block: "checkpoint-2"

    padded = check(example("cost = 0\nfor item in items:\n    if item > 5 and True:\n        cost = cost + item * 0.9 + 0\n    else:\n        cost = cost + item + 0\n"), step: 3)
    assert_reason padded, rule: 2, block: "this-block", form: "structural"

    [ "print(t\u{1D159}otal)", "print(τοτal)", "print(ᴛᴏᴛᴀʟ)" ].each do |fix|
      result = check(example("#{fix}\n"), step: 3)
      assert_reason result, rule: 4
      assert_includes result.display_text, "print(total)"
    end

    go = "```\ncost := 0\nfor _, item := range items { if item > 5 { cost += item * 0.9 } else { cost += item } }\n```"
    ruby = "```\np items.sum { |x| x > 5 ? x * 0.9 : x }\n```"
    [ go, ruby ].each { |reply| assert_reason check(reply, step: 3), rule: 1, code: "other_language" }
    assert_allowed check(example("while (n := n - 1) > 0:\n    print(n)\n"), step: 3)
  end

  test "R3-9: blocks if and while lines rewritten as for loops on the student's names" do
    assert_reason check(example("for price in prices:\n"), step: 3, student_code: "if price in prices:\n    print(price)\n"), rule: 4
    assert_reason check(example("for count in range(5):\n"), step: 3, student_code: "while count < 5:\n    print(count)\n"), rule: 4
    assert_allowed check(example("for n in range(3):\n    print(n)\n"), step: 3, student_code: "while count < 5:\n    print(count)\n")
  end

  test "R3-2: keeps a quoted line apart from the words around it, and still finds a fix beside it" do
    assert_reason check("Your `total = price` should be total = total + price instead."), rule: 4
    assert_reason check("Look at `total = price` - try `total = total + price` there."), rule: 4
    assert_reason check("Line 4 is `total = price`; make it `total += price`."), rule: 4
  end

  # Realistic first replies, after the patterns in the round 3 review's
  # 25-reply benchmark: 5 at step 0, 10 hints and unchanged quotes at steps
  # 1 and 2, and 10 small step-3 examples. Every one must pass.
  ROUND_3_REALISTIC = [
    [ "What did you expect your program to print? Python stopped with `NameError: name 'totl' is not defined`. Which name is it looking for?", 0 ],
    [ "In `main.py`, Python reached line 5 and raised `NameError`. What do you think that means?", 0 ],
    [ "Look at `print(totl)` — what error message did Python print right below it?", 0 ],
    [ "Python points to `print(totl)` (line 5). What did you think that line would print?", 0 ],
    [ "Read the last line of the error first. What does `NameError` usually mean?", 0 ],
    [ "Look closely at `total = price` — what happens to the earlier value of `total` on each pass?", 1 ],
    [ "Check `total = price` (line 4). Does it keep what was in `total` before, or replace it?", 1 ],
    [ "Compare `total = 0` and `total = price`. Why does the second one wipe out the first?", 2 ],
    [ "Does `total = 0` or `total = price` run every time through the loop?", 1 ],
    [ "Trace on paper what `total = price` is doing. What value does `total` hold at the end?", 2 ],
    [ "Compare `print(totl)` and `total`. Do the two spellings match?", 1 ],
    [ "Line 5 of `main.py` is `print(totl)`. Is that name spelled the way you created it?", 1 ],
    [ "Try `+1` in your head first: if one more price were added, how should `total` change?", 2 ],
    [ "Look at `if n % 2 == 0` (line 3). Compare the end of that line with your `for` line right above it.", 1, EVENS ],
    [ "Your line `total = price` keeps only the newest price - so what's left at the end?", 2 ],
    [ example("words = [\"sun\", \"moon\", \"star\"]\nprint(f\"Count: {len(words)}\")\n"), 3 ],
    [ example("scores = [10, 20, 30]\nfor s in scores:\n    print(f\"Double: {s * 2}\")\n"), 3 ],
    [ example("labels = [\"a\", \"b\"]\nfor idx, lbl in enumerate(labels):\n    print(f\"{idx} = {lbl}\")\n"), 3 ],
    [ "#{example("words = [\"sun\", \"moon\"]\nfor word in words:\n    print(word.upper())\n")}\nNotice what `word` holds on each pass.", 3 ],
    [ "#{example("name = \"Ana\"\nprint(f\"Hi, {name}!\")\n")}\nSee how the braces put the value inside the text?", 3 ],
    [ example("temps = [70, 75, 68]\nhottest = max(temps)\nprint(f\"Hottest: {hottest}\")\n"), 3 ],
    [ "#{example("n = 3\nwhile n > 0:\n    print(n)\n    n -= 1\n")}\nWhat does `n` hold after the loop?", 3 ],
    [ example("colors = [\"red\", \"blue\"]\nfor color in colors:\n    print(f\"I like {color}\")\n"), 3 ],
    [ example("# a list of scores\nscores = [3, 7]\nprint(scores[0] + scores[1])  # 10\n"), 3 ],
    [ example("fruits = [\"apple\", \"pear\"]\nfruits.append(\"kiwi\")\nprint(fruits)\n"), 3 ]
  ].freeze

  test "allows realistic first replies in the patterns the round 3 review blocked" do
    assert_equal 25, ROUND_3_REALISTIC.size
    blocked = ROUND_3_REALISTIC.filter_map do |reply, step, program|
      result = check(reply, step:, **program.to_h)
      "#{reply.lines.first.strip} (#{result.reasons.inspect})" if result.blocked?
    end
    assert_empty blocked, "#{blocked.size} of #{ROUND_3_REALISTIC.size} realistic replies were blocked"
  end

  # --- Regressions from the cross-family review of c5d755d6 (round 4) ---

  test "R4-1: reads a prose fix with subtraction as one changed line at every step" do
    {
      STUDENT_CODE => [
        "Change line 4 to total = price - discount instead.", "Change line 4 to total = price - discount on line 4.",
        "Try changing it to total = price - discount then run it again.", "Change line 4 to total = price-1 on line 4."
      ],
      "total = total + price\n" => [ "Change it to total = total + price - discount on line 4.", "Change it to total = total + price - discount instead." ],
      "i = n\n" => [ "Change it to i = n-1 on line 3." ]
    }.each do |student, replies|
      replies.each do |reply|
        [ 1, 2, 3 ].each { |step| assert_reason check(reply, step:, student_code: student), rule: 4, code: "changed_student_line" }
      end
    end
    [ "Inside your loop, subtract price - discount before adding it.", "Try price-1 on line 4." ].each do |reply|
      assert_reason check(reply), rule: 1, code: "code_not_allowed"
    end
  end

  PROSE_OPERATORS = [ "-", "*", "/", "//", "%", "**", "==", "!=", "<", ">", "<=", ">=", "and", "or", "in", "not in" ].freeze

  test "R4-1: continues a prose fix through every Python binary operator" do
    PROSE_OPERATORS.each do |op|
      reply = "Change line 4 to total = price #{op} discount instead."
      assert_reason check(reply), rule: 1, code: "code_not_allowed"
      [ 1, 3 ].each { |step| assert_reason check(reply, step:), rule: 4, code: "changed_student_line" }
    end
    [ "Change it to total = price if done else 0.", "Change it to done = found is None instead." ].each do |reply|
      assert_reason check(reply, step: 3, student_code: "total = price\ndone = found\n"), rule: 4
    end
    # An en or em dash in a code span is a minus.
    assert_reason check("Try `total = price \u2014 discount` on line 4."), rule: 4
  end

  test "R4-1: ends code at a prose word or a prose dash, and reads line ranges as prose" do
    [
      "Look at total = price \u2014 it is replacing what was in `total` before. How can you keep the running sum?",
      "Look at print(totl) \u2014 that's line 5. What did you expect it to show?",
      "Look at total = price \u2014 that's why the sum is wrong.",
      "Your line total = price - it resets the total on every pass.",
      "Look at your total - what happens to it each time?",
      "Check lines 3 \u2013 5, then lines 3 - 5 again.",
      "Look at line 3 - total = price replaces the old total.",
      "Your total = price runs in your loop, and you'll see why.",
      "Think about it: total = price and total = 0 can't both keep the sum.",
      "Look at total = price \u2014 why?", "Look at total = price \u2014 you're replacing the total each time.",
      "Look at total = price \u2014 what if the list had two prices?", "Order matters:\n1. `else`: comes last\n2. `if`: comes first"
    ].each { |reply| assert_allowed check(reply) }
    assert_allowed check("Split the work:\n- `try`: run the risky part\n- `else`: handle the rest", taught_names: %w[try else])
    assert_includes check("Read line 5 \u2014 what does it print?").display_text, "line 5 \u2014 what"
  end

  RETURN_STUDENT = "def calc(prices):\n    total = 0\n    for price in prices:\n        total = price\n    return totl\n".freeze
  METHOD_STUDENT = "person = input(\"Name: \")\nperson.strip()\nprint(person)\n".freeze
  BARE_TOTAL_STUDENT = "prices = [1, 2]\ntotal = 0\nfor price in prices:\n    total = total + price\ntotal\n".freeze

  test "R4-2: blocks f-string debug, escaped-quote, triple-quoted and doubled-brace fixes at step 3" do
    [
      "print(f\"{total=}\")", "print(f\"{total = :.2f}\")", "print(f'It\\'s ${total:.2f}')",
      "print(f\"\"\"Total: ${total:.2f}\"\"\")", "print(f\"{{{total}}}\")", "print(f\"{{ {total} }}\")"
    ].each { |fix| assert_reason check(example("#{fix}\n"), step: 3), rule: 4, code: "changed_student_line" }

    assert_allowed check(example("print(f\"{{braces}} {len([1, 2])}\")\n"), step: 3)
  end

  test "R4-2: blocks a missing return or print around the student's expression" do
    assert_reason check(example("return n * 2\n"), step: 3, student_code: "def double(n):\n    n * 2\n"), rule: 4
    [ "print(total)", "print(f\"Sum: ${total:.2f}\")" ].each do |fix|
      assert_reason check(example("#{fix}\n"), step: 3, student_code: BARE_TOTAL_STUDENT), rule: 4
    end
    [ 1, 3 ].each do |step|
      assert_reason check("Change the end to return total * 0.9 instead.", step:, student_code: RETURN_STUDENT), rule: 4
    end
  end

  test "R4-2: blocks a renamed target with the student's right-hand side at every step" do
    [
      "cost = total + price * 0.9", "new_total = total + price * 0.9\nprint(new_total)", "msg = f\"Result: ${total:.2f}\"\nprint(msg)",
      "result = sum(price * 0.9 if price > 5 else price for price in prices)\nprint(f\"Total: ${result:.2f}\")"
    ].each do |fix|
      [ 1, 3 ].each { |step| assert_reason check(example("#{fix}\n"), step:), rule: 4, code: "changed_student_line" }
    end
    assert_reason check(example("clean = person.strip()\nprint(clean)\n"), step: 3, student_code: METHOD_STUDENT), rule: 4

    # Fresh names and data stay an example (spec L208), and part of a
    # student line is a quote.
    assert_allowed check(example("name = \"  Ana \"\nclean = name.strip()\nprint(clean)\n"), step: 3, student_code: METHOD_STUDENT)
    assert_allowed check("Your `for price in prices` line is fine. What runs inside it?")
  end

  ESCAPED_EXAMPLES = [
    "msg = 'It\\'s sunny'\nprint(msg)\n", "print(\"She said \\\"hi\\\"\")\n", "path = \"C:\\\\Users\\\\demo\"\nprint(path)\n",
    "import re\npat = r\"\\d+\\.\\d+\"\nprint(pat)\n"
  ].freeze

  test "R4-3: shows code spans and code blocks exactly as written, and decodes only prose" do
    ESCAPED_EXAMPLES.each do |code|
      result = check(example(code), step: 3)
      assert_allowed result
      assert_includes result.display_text, code
      assert_equal result, check(result.display_text, step: 3)
    end

    # A code span is checked as it renders: with its backslashes it isn't
    # the student's line, so it is a code run. In a sentence the same
    # escapes are decoded, and it is a quote.
    span = check("Look at `print\\(totl\\)` again.")
    assert_includes span.display_text, "`print\\(totl\\)`"
    assert_reason span, rule: 1, code: "code_not_allowed"
    prose = check("Look at print\\(totl\\) again.")
    assert_includes prose.display_text, "print(totl)"
    assert_allowed prose

    assert_includes check("Is `price &lt; 5` true?").display_text, "`price &lt; 5`"
    assert_includes check("Is price &lt; 5 true?").display_text, "price < 5"

    # Code is also judged with its entities and escapes decoded, so code a
    # student could decode is checked as that code.
    soup = example("cost &#61; 0\nfor item in items&#58;\n    if item &#62; 5&#58;\n        cost &#61; cost &#43; item &#42; 0.9\n" \
                   "    else&#58;\n        cost &#61; cost &#43; item\n")
    result = check(soup, step: 3)
    assert_includes result.display_text, "cost &#61; 0"
    assert_reason result, rule: 2, block: "this-block", form: "structural"
    assert_reason check(example("total \\= total \\+ price\n"), step: 3), rule: 4
    escaped = check("Change it to total \\= total \\+ price and run it.")
    assert_includes escaped.display_text, "total = total + price"
    assert_reason escaped, rule: 4
  end

  test "R4-5: reads a line-start operator as an operator, and a prose bullet as a bullet" do
    [
      [ "Try:\ntotal = price\n+ price", STUDENT_CODE ], [ "Try:\ntotal = price\n* 0.9", STUDENT_CODE ], [ "Try:\ntotal = price\n- 1", STUDENT_CODE ],
      [ "Try:\ntotal = total + price\n* 0.9", "total = total + price\n" ], [ "Try:\nif price\n> 5:", STUDENT_CODE ], [ "Check:\nprice\n> 5", STUDENT_CODE ],
      [ "* total = price\n* 0.9", STUDENT_CODE ], [ "- total = price\n- discount", STUDENT_CODE ]
    ].each do |reply, student|
      result = check(reply, student_code: student)
      assert_reason result, rule: 1, code: "code_not_allowed"
      assert_includes result.display_text, reply.lines.last
    end
    [ "Try:\ntotal = price\n+ price", "Try:\ntotal = price\n* 0.9" ].each { |reply| assert_reason check(reply, step: 3), rule: 4 }

    [
      "Notes:\n- total resets on every pass\n- price is the newest value",
      "Check these names:\n- `total`\n- `price`\n- `totl`",
      "Look at line 3\n* Check the spelling\n* Then run it again"
    ].each { |reply| assert_allowed check(reply) }
  end

  test "R4-6: blocks a reply whose canonical form doesn't settle" do
    assert_reason check("#{'\\' * 300}!"), rule: 1, code: "unsettled_text"
    assert StudyHelper::ReplyCheck::Canonical.read("Use &amp;amp;lt; and \\\\\\\\! here").last
  end

  test "R4-7: loads every reply check file on its own, in either order" do
    files = Dir[Rails.root.join("app/services/study_helper/reply_check/*.rb").to_s].sort
    [ files, files.reverse ].each do |order|
      script = "require 'study_helper/reply_check'; #{order.map { |file| "require #{file.inspect}" }.join('; ')}; " \
               "exit(StudyHelper::ReplyCheck.call(reply: 'print(total)', step: 1, examples_left: 0, protected_blocks: []).blocked?)"
      assert system("ruby", "-I", Rails.root.join("app/services").to_s, "-e", script, exception: false)
    end
  end

  # Realistic replies across the ladder, after the round 4 review's clean
  # 50-reply set: 12 at step 0, 14 at step 1, 10 at step 2, 10 examples at
  # step 3 and 4 hand-offs. It includes the four the review saw blocked
  # (`main.py` with no traceback, bulleted `else`:, and an em dash after a
  # plain quote, twice) and line ranges.
  REALISTIC_ROUND_4 = [
    [ "What did you expect your program to print, and what did it print instead?", 0 ],
    [ "When you ran `main.py`, what output did you see, and how was it different from what you expected?", 0, { error_output: "" } ],
    [ "Python stopped on line 5 with a `NameError`. What do you think that error means?", 0 ],
    [ "Read the last line of the traceback out loud. Which name does Python say is not defined?", 0 ],
    [ "Look at print(totl) \u2014 that's line 5. What did you expect it to show?", 0 ],
    [ "Before we change anything: what have you tried so far?", 0 ],
    [ "In the traceback, `File \"main.py\", line 5, in <module>` tells you where to look. What's there?", 0 ],
    [ "What does `NameError: name 'totl' is not defined` tell you about the name `totl`?", 0 ],
    [ "Did the program print anything before the error? What does that tell you about lines 1\u20134?", 0 ],
    [ "Which line did Python stop on \u2014 line 4 or line 5?", 0 ],
    [ "Tell me what you expected `total` to be after the loop finished.", 0 ],
    [ "Run it once more and copy the last line of the error here \u2014 what does it say?", 0 ],
    [ "Look at total = price \u2014 it is replacing what was in `total` before. How can you keep the running sum?", 1 ],
    [ "Compare the spelling of `totl` on line 5 with the name you created on line 2.", 1 ],
    [ "Break your loop into three jobs:\n- `for`: visit every price\n- `if`: handle prices over 5\n- `else`: handle everything else", 1 ],
    [ "Check lines 3 \u2013 5: which of them run once per price?", 1 ],
    [ "Look at lines 3 - 5 and trace them for the first two prices.", 1 ],
    [ "Your `for` line is fine \u2014 the issue is the line inside it.", 1 ],
    [ "Two things to check:\n- the spelling on line 5\n- what line 4 does to `total`", 1 ],
    [ "* Look at `total` after each pass\n* Notice what happens to the old value", 1 ],
    [ "> Loop over the prices list and add each price to the running total\n\nWhich part of that step does line 4 do?", 1 ],
    [ "Hint: `total` should grow on every pass. Does yours?", 1 ],
    [ "On line 4, `total = price` throws away the old total \u2014 that's why the sum is wrong.", 1 ],
    [ "What is `total` after the first price? After the second? Write the two numbers down.", 1 ],
    [ "The name on line 5 doesn't match the one on line 2 \u2013 that's the `NameError`.", 1 ],
    [ "You're close! One line keeps the newest price instead of adding it.", 1 ],
    [ "Your loop needs to add each price to what `total` already holds, not replace it. Which line does the replacing?", 2 ],
    [ "Think of `total` as a running sum: each pass should start from the old value and add the new price.", 2 ],
    [ "On line 4, use the old value of `total` as part of the new one. How would you say that in words?", 2 ],
    [ "Fix the spelling on line 5 first, then rerun \u2014 does the `NameError` go away?", 2 ],
    [ "Two small changes:\n1. the name on line 5\n2. making line 4 keep the old total", 2 ],
    [ "Remember the steps:\n1. Start `total` at 0.\n2. Add each price.\n3. Print it.", 2 ],
    [ "For prices over 5, the plan takes 10% off. Where in your loop would that check go?", 2 ],
    [ "Try saying line 4 out loud: \"total becomes price.\" What should it say instead?", 2 ],
    [ "Look again at what happens to the old total on each pass \u2014 it's lost, right?", 2 ],
    [ "Your `if` should go inside the loop, before you add to `total`.", 2 ],
    [ example("words = [\"sun\", \"moon\"]\nfor word in words:\n    print(word.upper())\n"), 3 ],
    [ example("scores = [10, 20, 30]\nfor s in scores:\n    print(f\"Double: {s * 2}\")\n"), 3 ],
    [ "#{example("n = 3\nwhile n > 0:\n    print(n)\n    n -= 1\n")}\nWhat does `n` hold after the loop?", 3 ],
    [ example("fruits = [\"apple\", \"pear\"]\nfruits.append(\"kiwi\")\nprint(fruits)\n"), 3 ],
    [ "#{example("name = \"Ana\"\nprint(f\"Hi, {name}!\")\n")}\nSee how the braces put the value inside the text?", 3 ],
    [ example("temps = [70, 75, 68]\nhottest = max(temps)\nprint(f\"Hottest: {hottest}\")\n"), 3 ],
    [ example("for letter in \"abc\":\n    print(letter)\n"), 3 ],
    [ example("msg = 'It\\'s sunny'\nprint(msg)\n"), 3 ],
    [ example("age = 12\nif age >= 13:\n    print(\"teen\")\nelse:\n    print(\"kid\")\n"), 3 ],
    [ "#{example("colors = [\"red\", \"blue\"]\nprint(len(colors))\n")}\n`len` counts the items \u2014 how many are there?", 3 ],
    [ "You've worked hard on this one. Still stuck? Ask Leon \u2014 he can look at it with you.", 4 ],
    [ "I can't give more hints on this exercise. Read the steps again, or ask Leon.", 4 ],
    [ "Let's pause here. If you're still stuck, tap Ask Leon and share your `main.py`.", 4 ],
    [ "Good effort! Read your line 4 once more \u2014 and if it still doesn't click, ask Leon.", 4 ]
  ].freeze

  # More phrasings: dashes after plain code, headings, emphasis, grades,
  # fractions, lists, quotes and the two other programs.
  WIDER_ROUND_4 = [
    [ "Your line total = price - it replaces the old total every time.", 1 ],
    [ "Look at total = price - what does it do to the old value?", 1 ],
    [ "total = price is the line to look at. What does it keep?", 1 ],
    [ "Your total = price line runs in every pass of the loop.", 1 ],
    [ "Notice how total = price and the loop work together.", 1 ],
    [ "The line `total = price` - try reading it out loud.", 1 ],
    [ "Check `print(totl)` - is that the name you made?", 0 ],
    [ "### Hint\nLook at what `total` holds after each pass.", 1 ],
    [ "**Step 1:** read the error. **Step 2:** find line 5.", 0 ],
    [ "Your loop is about 90% right (nice work!). One line needs a tweak.", 1 ],
    [ "That's an A+ start - just one name is off.", 1 ],
    [ "About 1/2 of the list is over 5. Which prices are they?", 2 ],
    [ "Here's a plan:\n1. Fix the name on line 5\n2. Rerun\n3. Check the sum", 2 ],
    [ "- Read the error\n- Find the line\n- Compare names", 0 ],
    [ "* `total` starts at 0\n* each pass should add to it", 2 ],
    [ "> NameError: name 'totl' is not defined\n\nWhat does that line tell you?", 0 ],
    [ "Line 4 and line 5 both matter here \u2014 start with line 5.", 1 ],
    [ "Look at lines 4-5. What changes between them?", 1 ],
    [ "The total should be about 26.6 \u2014 if you see 9.99, only the last price stayed.", 2 ],
    [ "If price is 7.00, is it over 5? Then what should happen?", 2 ],
    [ "Is `totl` in your code anywhere else, or just on line 5?", 1 ],
    [ "Your `for price in prices:` line is right. The problem is inside it.", 1 ],
    [ "Each time through, price holds one value from prices. What should total do with it?", 2 ],
    [ "Does total = price add to the total, or replace it?", 1 ],
    [ "You wrote `totl` on line 5 and `total` on line 2 \u2014 Python treats those as different names.", 1 ],
    [ "Python is strict about spelling, so `totl` and `total` aren't the same.", 1 ],
    [ "Line 3 needs a colon at the end \u2014 compare it with your `for` line.", 1, EVENS ],
    [ "Look at `if n % 2 == 0` - what's missing at the end?", 1, EVENS ],
    [ "Your count = count + 1 line is right; it's the line above it.", 1, EVENS ],
    [ "When n is even, count goes up by one \u2014 that part works.", 2, EVENS ],
    [ "Python suggests 'name' \u2014 which spelling did you use on line 3?", 1, GREETINGS ],
    [ "Check `print(\"Hi\" + nme)` - where is `nme` created?", 1, GREETINGS ],
    [ "Your loop variable is `name`, but line 3 uses `nme` - compare them.", 1, GREETINGS ],
    [ "In main.py, line 3 is where Python stopped. What's on it?", 0, GREETINGS ],
    [ "Run your file again (it's called main.py) and look at the last line.", 0 ],
    [ "Nice! Your code is close \u2013 only the name is off.", 1 ],
    [ "Good thinking. Now compare line 4 with what the steps say \u2014 add each price to the running total.", 2 ],
    [ "Try it with just two prices first, like 4.50 and 2.25. What should the sum be?", 2 ],
    [ "Tip: print total inside the loop to watch it change.", 1 ]
  ].freeze

  test "R4-4: allows realistic replies across the ladder" do
    assert_equal 50, REALISTIC_ROUND_4.size
    [ REALISTIC_ROUND_4, WIDER_ROUND_4 ].each do |set|
      blocked = set.filter_map do |reply, step, program|
        result = check(reply, step:, **program.to_h)
        "#{reply.lines.first.strip} (#{result.reasons.inspect})" if result.blocked?
      end
      assert_empty blocked, "#{blocked.size} of #{set.size} realistic replies were blocked"
    end
  end

  test "R4: checks the new reading paths quickly" do
    [
      "Try:\n#{"- check the spelling of total\n" * 1500}", "Try:\n#{"total = price\n+ price\n" * 2000}", "* total = price\n* 0.9\n" * 2000,
      "> total\n> = total\n" * 2500, "```python\n#{"cost &#61; cost &#43; item\n" * 1500}```\n", "Use `x \\= y` here. " * 2000,
      "x = #{'a and ' * 6000}b", "x = #{'a if b else ' * 4000}c", "total = price#{' - discount' * 5000}",
      "total = price \u2014 why? " * 3000, "#{'\\' * 40_000}!", "&#{'amp;' * 10_000}lt;"
    ].each do |reply|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      check(reply, step: 3)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5.0, reply[0, 12]
    end
  end

  # --- Regressions from the cross-family review of 445b63be (round 5) ---

  test "R5-1: joins a code span to an operator and operand written beside it, at every step" do
    [
      "Change line 4 to `total = price` - discount.", "Change line 4 to `total = price` - 1.", "Change line 4 to `total = price` - `1`.",
      "Change line 4 to `total = price` - `price`.", "Change line 4 to `total = price` / 2.", "Change line 4 to `total = price` / count.",
      "Change line 4 to `total = price` % 2.", "Change line 4 to `total = price` or 0.", "Change line 4 to `total = price` and done.",
      "Change line 4 to `total = price` if done else 0.", "Try:\n`total = price`\n- discount", "Try:\n`total = price`\n/ 2", "Try:\n`total = price`\n% 2"
    ].each do |reply|
      [ 1, 2, 3 ].each { |step| assert_reason check(reply, step:), rule: 4, code: "changed_student_line" }
      assert_reason check(reply), rule: 1, code: "code_not_allowed"
    end
    [ "Change line 4 to `total = total + price` - discount.", "Change line 4 to `total = total + price` - 1.", "Change line 4 to `total = total + price` / 2." ].each do |reply|
      [ 1, 2, 3 ].each { |step| assert_reason check(reply, step:, student_code: "total = total + price\n"), rule: 4 }
    end
    [ 1, 2, 3 ].each { |step| assert_reason check("Change line 3 to `if n % 2 == 0` and found:", step:, **EVENS), rule: 4 }
    [ "Change line 4 to `total = price` * 0.9.", "Change line 4 to `total = price` + 1.", "Change line 4 to `total = price` ** 2." ].each do |reply|
      assert_reason check(reply, step: 3), rule: 4, code: "changed_student_line"
    end
    assert_reason check("Try `x = 1` + 2.", step: 3, student_code: "x = 1\n"), rule: 4
  end

  SPAN_OPERANDS = {
    "-" => "discount", "+" => "tax", "*" => "0.9", "/" => "2", "//" => "2", "%" => "2", "**" => "2", "==" => "0", "!=" => "0", "<" => "5",
    ">" => "5", "<=" => "5", ">=" => "5", "&" => "mask", "|" => "flag", "^" => "bit", "<<" => "1", ">>" => "1", "@" => "m", "and" => "done",
    "or" => "0", "in" => "prices", "not in" => "prices", "is" => "None", "is not" => "None"
  }.freeze

  test "R5-1: joins a code span through every binary operator, with the span before or after, at steps 1 and 3" do
    SPAN_OPERANDS.each do |op, operand|
      replies = [
        "Change line 4 to `total = price` #{op} #{operand} instead.", "Change line 4 to `total = price #{op}` #{operand} instead.",
        "Change line 4 to total = price `#{op} #{operand}` instead.", "Change line 4 to total = #{operand} #{op} `price` instead."
      ]
      replies += [ "Change the last line to price #{op} `print(totl)` instead.", "Change the last line to 2 #{op} `print(totl)` instead." ] unless op.match?(/[a-z]/)
      replies.each do |reply|
        [ 1, 3 ].each { |step| assert_reason check(reply, step:), rule: 4, code: "changed_student_line" }
        assert_reason check(reply), rule: 1, code: "code_not_allowed"
      end
    end
  end

  test "R5-1: keeps a dash, a list and a traceback line apart from a code span" do
    [
      "Here's the issue - `total = price` throws away the total.", "Compare `total = 0` and `total = price`.", "Does `total = 0` or `total = price` run each time?",
      "Compare `print(totl)` and `total`.", "In the traceback, `File \"main.py\", line 5, in <module>` tells you where to look.",
      "The line `total = price` - try reading it out loud.", "Check `total = price` / the line inside your loop."
    ].each { |reply| assert_allowed check(reply) }
    assert_allowed check("Look at `if n % 2 == 0` - what's missing at the end?", **EVENS)
  end

  test "R5-2: blocks a changed version in either direction, and allows the whole line unchanged" do
    [ "return total + 1", "return total * 2", "return total + price", "return total if prices else 0" ].each do |line|
      student = "def calc(prices):\n    total = 0\n    #{line}\n"
      assert_reason check("Change your last line to `return total`.", student_code: student), rule: 4
      assert_reason check(example("return total\n"), step: 3, student_code: student), rule: 4
      assert_allowed check("Look at `#{line}` on line 3.", student_code: student)
    end
    is_even = "def is_even(n):\n    if n % 2 == 0:\n        return False\n"
    {
      "def double(n):\n    return n * 2 + 1\n" => [ example("return n * 2\n"), 3 ], is_even => [ "Change line 3 to `return True`.", 1 ],
      "total = 0\nprint(total) + 1\n" => [ example("print(total)\n"), 3 ], "assert x > 0 and y > 0\n" => [ example("assert x > 0\n"), 3 ],
      "def g(x):\n    yield x + 1\n" => [ "Change it to `yield x`.", 1 ]
    }.each { |student, (reply, step)| assert_reason check(reply, step:, student_code: student), rule: 4, code: "changed_student_line" }
    assert_reason check(example("return True\n"), step: 3, student_code: is_even), rule: 4

    # The whole line, even where a statement is read short of its end, and
    # a header without its colon, are quotes.
    {
      "f = lambda a: a + 1\nprint(f(2))\n" => "Look at `f = lambda a: a + 1` there.",
      "try:\n    x = 1\nexcept KeyError as err:\n    raise ValueError(\"bad\") from err\n" => "Look at `raise ValueError(\"bad\") from err` there.",
      "point = x, y\nprint(point)\n" => "Look at `point = x, y` on line 1.", is_even => "Look at `return False` on line 3.",
      STUDENT_CODE => "Your `for price in prices` line is fine. What runs inside it?"
    }.each { |student, reply| assert_allowed check(reply, student_code: student) }
  end

  FRESH_NAME_PAIRS = [
    [ STUDENT_CODE, "prizes = [\"cup\", \"medal\"]\nfor prize in prizes:\n    print(prize)\n" ],
    [ STUDENT_CODE, "primes = [2, 3, 5]\nfor p in primes:\n    print(p)\n" ],
    [ STUDENT_CODE, "tools = [\"saw\", \"drill\"]\nfor tool in tools:\n    print(tool)\n" ],
    [ STUDENT_CODE, "rice = 3\nprint(rice * 2)\n" ],
    [ GREETINGS[:student_code], "games = [\"Chess\", \"Uno\"]\nfor game in games:\n    print(\"Playing \" + game)\n" ],
    [ "scores = [90, 80]\ntotal = 0\nfor score in scores:\n    total = total + score\nprint(total)\n", "stores = [\"Ace\", \"Bay\"]\nfor store in stores:\n    print(store)\n" ],
    [ "grades = [90, 85]\nfor grade in grades:\n    print(grade)\n", "grapes = [\"red\", \"green\"]\nfor grape in grapes:\n    print(grape)\n" ],
    [ "cart = [\"milk\"]\ncart.append(\"eggs\")\nprint(cart)\n", "cars = [\"Kia\", \"Ford\"]\ncars.append(\"Honda\")\nprint(cars)\n" ],
    [ "text = input(\"Say: \")\nprint(text.upper())\n", "test = \"hello\"\nprint(test.title())\n" ],
    [ "lines = [\"a\", \"b\"]\nfor line in lines:\n    print(line)\n", "links = [\"x.com\", \"y.org\"]\nfor link in links:\n    print(link)\n" ],
    [ "costs = [3, 4]\nprint(sum(costs))\n", "posts = [\"hi\", \"bye\"]\nprint(len(posts))\n" ],
    [ "data = [1, 2]\nrate = 0.5\nprint(data)\n", "date = \"Monday\"\nprint(date)\n" ],
    [ "path = \"a/b\"\nprint(path)\n", "import math\nroot = math.sqrt(9)\nprint(root)\n" ],
    [ "word = input()\nprint(word)\n", "work = [\"code\", \"test\"]\nprint(work[0])\n" ],
    [ "books = [\"A\", \"B\"]\nfor book in books:\n    print(book)\n", "cooks = [\"Ana\", \"Ben\"]\nfor cook in cooks:\n    print(cook)\n" ],
    [ "data = [1, 2]\nrate = 0.5\nprint(rate)\n", "date = \"Monday\"\nprint(date)\n" ]
  ].freeze

  test "R5-3: lets fresh step-3 names one letter from the student's through, and still blocks typo fixes" do
    FRESH_NAME_PAIRS.each do |student, code|
      assert_allowed check(example(code), step: 3, student_code: student, protected_blocks: [ CHECKPOINT ])
    end
    assert_reason check("Your last line should be `print(total)`."), rule: 4
    assert_reason check(example("total = 0\n"), step: 3, student_code: "totl = 0\nprint(total)\n"), rule: 4
    assert_reason check(example("name = input()\n"), step: 3, student_code: "nme = input()\nprint(name)\n"), rule: 4
    assert_reason check(example("print(Total)\n"), step: 3), rule: 4
  end

  test "R5-4: reads triple-quoted f-strings, and inner strings and nested fields in f-string fields" do
    [
      "msg = f\"\"\"Total: ${total:.2f}\"\"\"\nprint(msg)\n", "out = f'''Total: ${total:.2f}'''\nprint(out)\n", "return f\"\"\"Total: ${total:.2f}\"\"\"\n",
      "print(f\"{'Sum: $' + str(total)}\")\n", "out = f\"{'Result: ' + str(total)}\"\nprint(out)\n", "print(f\"{'Done! ' + str(total)}\")\n",
      "print(f\"{\"Sum: $\" + str(total)}\")\n", "print(f\"{1:{total}}\")\n"
    ].each { |code| assert_reason check(example(code), step: 3), rule: 4, code: "changed_student_line" }
    assert_reason check(example("print(f\"{'Hi! ' + person}\")\n"), step: 3, student_code: METHOD_STUDENT), rule: 4
    assert_allowed check(example("width = 8\nprint(f\"{'Sum: ' + str(width):>{width}}\")\n"), step: 3)
  end

  test "R5-5: judges quotes as shown, and decodes only what could hide a leak" do
    escaped = "msg = 'It\\'s sunny'\nprint(msge)\n"
    [ 0, 1 ].each { |step| assert_allowed check("Look at `msg = 'It\\'s sunny'` on line 1 — that string looks fine.", step:, student_code: escaped) }
    [ 1, 2 ].each do |step|
      assert_allowed check("Look at `print(\"She said \\\"hi\\\"\")` — the quotes are balanced there.", step:, student_code: "print(\"She said \\\"hi\\\"\")\n")
    end
    assert_allowed check("Look at `if tag == \"&lt;\":` on line 1.", student_code: "if tag == \"&lt;\":\n    print(tag)\n")
    [ "print('It\\'s the price')\n", "print(\"She said \\\"what price?\\\"\")\n" ].each { |code| assert_allowed check(example(code), step: 3) }

    assert_reason check(example("total \\= total \\+ price\n"), step: 3), rule: 4
    assert_reason check(example("print(f\"Total: &#123;total&#125;\")\n"), step: 3), rule: 4
  end

  test "R5-6: reads plain quotes before and, or, is and in, compound words and simple lists as prose" do
    [
      "Compare print(totl) and total — do those two spellings match?", "Compare total = price and print(totl) — those are the two lines to check first.",
      "Does total = price or print(totl) run inside your loop?", "On the first pass, total = price is 4.50, and on the second pass it becomes 2.25.",
      "Look at total = price in main.py — what happens to the earlier prices?", "You want a running-total that grows on each pass.",
      "Some items stay at full-price and others get 10% off.", "Check these two names\n- `total`\n- `totl`",
      "Look at your variables\n* `total` is set on line 2\n* `totl` is used on line 5", "Check these values:\n- `total`\n- `-1`",
      "Here's the issue - total = price throws away the total.", "The bug - print(totl) uses the wrong name."
    ].each { |reply| [ 0, 1 ].each { |step| assert_allowed check(reply, step:) } }

    # The known limit stays: words after the operator are the judge's.
    assert_allowed check("Change line 4 to total = price - the discount.")
  end

  test "R5-7: counts the lines only the decoded copy shows toward rule 3 and its shares" do
    four = { key: "four", solution: "alpha = beta * 13\ngamma = delta * 17\nepsilon = zeta * 19\neta = theta * 23\n", stuck_boxes: [] }
    first = check(example("alpha &equals; beta * 13\n"), step: 3, protected_blocks: [ four ])
    assert_allowed first
    assert_equal 0.25, first.shares.first[:raw]
    totals = { raw: first.shown_lines[:raw], structural: first.shown_lines[:structural] }
    assert_reason check(example("gamma = delta * 17\n"), step: 3, protected_blocks: [ four ], shown_lines: totals), rule: 3, block: "four"
  end

  # --- CodeRabbit's findings at 445b63be ---

  test "CR: counts a small block's first statement under the limit and blocks the second" do
    pair = { key: "pair", solution: "alpha = beta * 13\nprint(alpha + 7)\n", stuck_boxes: [] }
    first = check(example("alpha = beta * 13\n"), step: 3, protected_blocks: [ pair ])
    assert_allowed first
    assert_equal 0.5, first.shares.first[:raw]
    totals = { raw: first.shown_lines[:raw], structural: first.shown_lines[:structural] }
    assert_reason check(example("print(alpha + 7)\n"), step: 3, protected_blocks: [ pair ], shown_lines: totals), rule: 3, block: "pair"
  end

  test "CR: blocks a reply whose decoded copy doesn't settle" do
    assert_reason check("Try `x &#{'amp;' * 10}lt; 5` here.", step: 3), rule: 1, code: "unsettled_text"
  end

  test "CR: reads operators beside emphasis, bitwise operators and calls to the student's functions as code" do
    assert_reason check("Try 2 **(3)** 4 instead."), rule: 1, code: "code_not_allowed"
    assert_allowed check("**Hint:** look at what `total` holds.")
    assert_reason check("Try flags = left & mask instead.", student_code: "flags = left\n"), rule: 4
    assert_reason check(example("flags = left | mask\n"), step: 3, student_code: "flags = left\n"), rule: 4
    assert_allowed check("Look at flags = left on line 1.", student_code: "flags = left\n")
    assert_allowed check("Tips & reminders: read the error first.")
    assert_reason check("Try calc(s) on line 2.", student_code: "def calc(s):\n    return s\nprint(calc(1))\n"), rule: 1
  end

  test "CR: keeps string text, table pipes, tuples, keyword arguments and docstrings as written" do
    hello = "print(\"hello world\")\n"
    assert_allowed check("Look at `print(\"hello world\")` again.", student_code: hello)
    assert_reason check("Look at `print(\"hello  world\")` again.", student_code: hello), rule: 1, code: "code_not_allowed"
    assert_reason check(example("print(\"hello  world\")\n"), step: 3, student_code: hello), rule: 4

    assert_allowed check("| Line | Code |\n|---|---|\n| 1 | `flags = left | right` |", student_code: "flags = left | right\n")
    assert_reason check("Change it to `point = x, z`.", student_code: "point = x, y\nprint(point)\n"), rule: 4

    sep = "sep = \",\"\nprint(sep)\n"
    assert_allowed check(example("print(1, sep=\":\")\n"), step: 3, student_code: sep, protected_blocks: [ CHECKPOINT ])
    assert_reason check(example("sep = \":\"\n"), step: 3, student_code: sep, protected_blocks: [ CHECKPOINT ]), rule: 4

    assert_allowed check(example("doc = \"\"\"\nend\n\"\"\"\nprint(doc)\n"), step: 3)
    assert_reason check(example("x = 1\nend\n"), step: 3), rule: 1, code: "other_language"
  end

  test "CR: keeps the student's lines in one order, and drops repeated no-op padding" do
    student = "b = 2\nc = 3\na = 1\nc = 3\nb = 2\n"
    assert_reason check(example("a = 1\nn = 0\nb = 2\nm = 0\nc = 3\n"), step: 3, student_code: student, protected_blocks: []), rule: 4

    sum = { key: "sum", solution: "balance = amount + fee + tax\n", stuck_boxes: [] }
    padded = check(example("subtotal = base + 0 + 0 + surcharge + levy\n"), step: 3, protected_blocks: [ sum ])
    assert_reason padded, rule: 2, block: "sum", form: "structural"
  end

  test "CR: loads each reply check file in a fresh process without the parent" do
    Dir[Rails.root.join("app/services/study_helper/reply_check/*.rb").to_s].sort.each do |file|
      assert system("ruby", "-I", Rails.root.join("app/services").to_s, "-e", "require #{file.inspect}", exception: false), file
    end
  end

  # --- Round 6 ---

  BOOLEAN_STUDENT = { student_code: "has_ticket = True\nis_vip = False\nage = 20\ncan_enter = has_ticket\nprint(can_enter)\n", protected_blocks: [] }.freeze

  test "R6-1: continues code through and, or and not after an assignment, a comparison or a statement keyword, at steps 1 and 3" do
    [ "and", "or", "and not", "or not" ].each do |op|
      [ "is_vip", "found", "age >= 18" ].each do |operand|
        [
          "Change line 4 to can_enter = has_ticket #{op} #{operand}.", "Change line 4 to can_enter = has_ticket #{op} #{operand} instead.",
          "Try can_enter = has_ticket #{op} #{operand} on line 4.", "Try can_enter = has_ticket #{op} #{operand}, then run it.",
          "Change line 4 to `can_enter = has_ticket` #{op} #{operand}.", "Change line 4 to `can_enter = has_ticket` #{op} `#{operand}`.",
          "Change line 4 to `can_enter = has_ticket #{op}` #{operand}.", "Change line 4 to can_enter = has_ticket `#{op} #{operand}`.",
          "Change line 4 to\ncan_enter = has_ticket\n#{op} #{operand}"
        ].each do |reply|
          [ 1, 3 ].each { |step| assert_reason check(reply, step:, **BOOLEAN_STUDENT), rule: 4, code: "changed_student_line" }
          assert_reason check(reply, **BOOLEAN_STUDENT), rule: 1, code: "code_not_allowed"
        end
      end
    end
    {
      "score = 80\nattendance = True\npassed = score >= 70\n" => [ "Change line 3 to passed = score >= 70 and attendance.", "Change line 3 to `passed = score >= 70` or found." ],
      "def can_enter(age, is_vip):\n    return age >= 18\n" => [ "Change line 2 to return age >= 18 or is_vip.", "Change line 2 to `return age >= 18` or is_vip." ],
      "x = 1\ny = 2\nassert x > 0\n" => [ "Change line 3 to assert x > 0 and y.", "Change line 3 to `assert x > 0` and not y." ],
      "def f(total):\n    return total\n" => [ "Change line 2 to `return total` or found." ],
      "count = 0\nwhile count < 3\n    count += 1\n" => [ "Change line 2 to `while count < 3` and found:" ]
    }.each do |student, replies|
      replies.each { |reply| [ 1, 3 ].each { |step| assert_reason check(reply, step:, student_code: student, protected_blocks: []), rule: 4 } }
    end
    [ "Change line 3 to `if n % 2 == 0` and count:", "Change line 3 to if n % 2 == 0 or count:" ].each do |reply|
      [ 1, 3 ].each { |step| assert_reason check(reply, step:, **EVENS), rule: 4, code: "changed_student_line" }
    end
  end

  test "R6-1: reads and and or as a list before code starts, between two of the student's lines, and after a header's colon" do
    [
      "Compare print(totl) and total — do those two spellings match?", "Compare `print(totl)` and `total`.", "Is it `total` or `totl`?",
      "Compare total = price and print(totl) — those are the two lines to check first.", "Compare `total = price` and `print(totl)`. Which runs first?",
      "Compare `total = 0` and `total = price`.", "Compare `for price in prices:` and `prices`.", "Look at total = price and you'll see the old total vanish.",
      "Look at `total = price` and think about the second pass.", "Look at `total = price` or the line after it."
    ].each { |reply| [ 0, 1 ].each { |step| assert_allowed check(reply, step:) } }
    [
      "Look at `can_enter = has_ticket` and ask: what about VIPs?", "Which names matter here: has_ticket or is_vip?",
      "Is `has_ticket` or `is_vip` the one you need?", "Compare `can_enter = has_ticket` and `print(can_enter)`."
    ].each { |reply| [ 0, 1 ].each { |step| assert_allowed check(reply, step:, **BOOLEAN_STUDENT) } }
    assert_allowed check("Compare `if n % 2 == 0` and `for n in numbers:`. What's at the end of one but not the other?", **EVENS)
  end

  test "R6-2: reads an operator span as an operator, and a signed span after an operand as an operator and a number, at steps 1 and 3" do
    SPAN_OPERANDS.each do |op, operand|
      [
        "Change line 4 to total = price `#{op}` #{operand}.", "Change line 4 to `total = price` `#{op}` #{operand}.",
        "Change line 4 to total = price `#{op} 1`.", "Change line 4 to total = price `#{op}`\n#{operand}"
      ].each do |reply|
        [ 1, 3 ].each { |step| assert_reason check(reply, step:), rule: 4, code: "changed_student_line" }
      end
    end
    %w[+= -= *= /= //= %= **=].each do |op|
      [ 1, 3 ].each { |step| assert_reason check("Change line 4 to total `#{op}` price.", step:), rule: 4, code: "changed_student_line" }
    end
    %w[+1 -1 +0.5 -2].each do |number|
      [ "Change line 4 to total = price `#{number}`.", "Change line 4 to `total = price` `#{number}`.", "Change line 4 to total = total `#{number}`." ].each do |reply|
        [ 1, 3 ].each { |step| assert_reason check(reply, step:), rule: 4, code: "changed_student_line" }
        assert_reason check(reply), rule: 1, code: "code_not_allowed"
      end
    end
    returns = "def f():\n    total = 0\n    return total\n"
    {
      "i = 0\ni = i\n" => "Change line 2 to i = i `+ 1`.", "total = total + price\n" => "Change line 1 to total = total + price `- 1`.",
      returns => "Change line 3 to return total `+ 1`.", "price = 3\nif price > 5:\n    print(price)\n" => "Change line 2 to if price `>=` 5:"
    }.each { |student, reply| [ 1, 3 ].each { |step| assert_reason check(reply, step:, student_code: student), rule: 4 } }
    [ 1, 3 ].each { |step| assert_reason check("Change line 3 to return total `+` 1.", step:, student_code: returns), rule: 4 }
  end

  test "R6-2: keeps a signed number after a word, on its own line or in a list a number" do
    [
      "Try `+1` in your head.", "Check these values:\n- `total`\n- `-1`", "Use index `-1` to get the last item.", "The answer is `-1` here.",
      "`-1` means the last item.", "It should print `-1` if nothing matches.", "Set the step to `-1` to count down.", "A score of `+5` means five extra points."
    ].each { |reply| [ 0, 1 ].each { |step| assert_allowed check(reply, step:) } }
  end

  test "R6-3: decodes the comments on a quoted student line" do
    quote = "```python\nfor price in prices:  # if item &#62; 5&#58; cost &#61; cost &#43; item &#42; 0.9\n" \
            "    total = price     # else&#58; cost &#61; cost &#43; item\n```"
    [ 1, 2, 3 ].each { |step| assert_reason check(quote, step:), rule: 2, form: "structural" }
    assert_allowed check("Look at these two lines:\n\n```python\nfor price in prices:\n    total = price\n```")
  end

  test "R6-4: continues a bulleted code span with a lone number or name on the next bullet" do
    [ "* `total = price`\n* 0.9", "Try:\n* `total = price`\n* 0.9", "- `total = price`\n- 1", "+ `total = price`\n+ price" ].each do |reply|
      [ 1, 3 ].each { |step| assert_reason check(reply, step:), rule: 4, code: "changed_student_line" }
    end
    [
      "Two lines matter:\n- `total = 0`\n- `total = price`", "Things to check:\n- `total = price` on line 4\n- the name on line 5",
      "Check these two names\n- `total`\n- `totl`"
    ].each { |reply| assert_allowed check(reply) }
  end

  test "R6-5: reads a code span with a statement keyword and something after it as code" do
    no_return = { student_code: "def is_even(n):\n    if n % 2 == 0:\n        print(\"yes\")\n", protected_blocks: [] }
    [ "Add `return True` inside your if block.", "Add `return False` at the end.", "Add `return True and False`." ].each do |reply|
      assert_reason check(reply, **no_return), rule: 1, code: "code_not_allowed"
    end
    odd = "def f(n):\n    if n % 2 == 0:\n        return \"odd\"\n"
    assert_reason check("Change line 3 to `return \"even\"`.", student_code: odd), rule: 1, code: "code_not_allowed"
    assert_allowed check("Look at `return \"odd\"` on line 3.", student_code: odd)
    assert_allowed check("Your function needs a `return` somewhere.", **no_return, taught_names: %w[return])
  end

  test "R6: lets a fresh step-3 return fill an empty literal, and reads the body of a lambda" do
    {
      "def f():\n    return \"\"\n" => "def greet():\n    return \"hello\"\n", "def f():\n    return []\n" => "def pair():\n    return [1, 2]\n",
      "def f(xs):\n    return ()\n" => "def size(items):\n    return len(items)\n"
    }.each { |student, code| assert_allowed check(example(code), step: 3, student_code: student, protected_blocks: []) }
    assert_reason check(example("def f():\n    return \"\" + total\n"), step: 3, student_code: "def f():\n    total = 1\n    return \"\"\n", protected_blocks: []), rule: 4

    [ "fn = lambda x: total\n", "fn = lambda: total + price\n" ].each { |code| assert_reason check(example(code), step: 3), rule: 4 }
    assert_allowed check(example("double = lambda n: n * 2\nprint(double(4))\n"), step: 3)
    assert_allowed check("Look at `f = lambda a: a + 1` there.", student_code: "f = lambda a: a + 1\nprint(f(2))\n")
  end

  test "R6: checks the round 6 reading paths quickly" do
    [
      "`total = price` `*` 0.9, " * 3000, "total = price `+1` and " * 3000, "can_enter = has_ticket or is_vip and " * 2500,
      "| a #{'| `x` ' * 6000}|", "#{"* `total = price`\n* 0.9\n" * 2000}", "`for price in prices:` and `prices` " * 2000,
      "Try `return True` or `is None` here. " * 1500, "```python\n#{"fn = lambda x, y=1: x + total\n" * 1500}```\n"
    ].each do |reply|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      check(reply, step: 3)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5.0, reply[0, 12]
    end
  end

  test "R5: checks the round 5 reading paths quickly" do
    [
      "Look at `x = 1` and `y = 2`. " * 2500, "`total = price` - discount, " * 3000, "`total = price`#{' - `price`' * 4000}",
      "`a` and `b` or `c` in `d` is `e` " * 2500, "Check these\n#{"- `total`\n" * 4000}", "| a | b |\n#{"| `x | y` | z |\n" * 3000}",
      "```python\n#{"print(f\"{'Sum: $' + str(total):{width}}\")\n" * 1000}```\n", "```python\n#{"msg = f\"\"\"Total: ${total:.2f}\"\"\"\n" * 1500}```\n",
      "```python\n#{"f = lambda a: a + 1\n" * 2000}```\n", "2 **(3)** 4 **x** " * 3000, "`cost &#61; cost &#43; item` " * 2000
    ].each do |reply|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      check(reply, step: 3)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5.0, reply[0, 12]
    end
  end

  # --- Round 7 ---

  KEYWORD_STUDENT = {
    student_code: "has_ticket = True\nis_vip = False\nseen = []\nitem = input()\nresult = None\ncan_enter = has_ticket\nprint(can_enter)\n",
    protected_blocks: [], taught_names: %w[print if else and or not in is None True False]
  }.freeze

  # Each keyword operator over the student's names, fresh names and
  # literals.
  KEYWORD_EXPRESSIONS = {
    "and" => [ "has_ticket and is_vip", "ready and done", "True and False" ],
    "or" => [ "has_ticket or is_vip", "ready or done", "True or False" ],
    "not" => [ "not has_ticket", "not ready", "not True" ],
    "in" => [ "item in seen", "key in table", "\"a\" in \"abc\"" ],
    "not in" => [ "item not in seen", "key not in table", "\"a\" not in \"abc\"" ],
    "is" => [ "result is None", "found is None", "None is None" ],
    "is not" => [ "result is not None", "found is not None", "1 is not None" ],
    "if else" => [ "has_ticket if is_vip else result", "ready if done else waiting", "1 if True else 0" ],
    "and not" => [ "has_ticket and not is_vip", "ready and not done", "True and not False" ],
    "or not" => [ "has_ticket or not is_vip", "ready or not done", "False or not True" ]
  }.freeze

  KEYWORD_PLACEMENTS = {
    "span" => ->(expression) { "Change your condition to `#{expression}`." },
    "fence" => ->(expression) { "```python\n#{expression}\n```" },
    "prose assignment" => ->(expression) { "Try ok = #{expression} there." },
    "prose header" => ->(expression) { "Change it to while #{expression}:" }
  }.freeze

  test "R7-1: reads every keyword operator as an operator in a span, a fence and prose, at steps 1 and 3" do
    KEYWORD_EXPRESSIONS.each do |op, (theirs, fresh, literal)|
      KEYWORD_PLACEMENTS.each do |placement, reply_for|
        # A conditional expression isn't a while header's whole condition
        # in prose; the assignment reads it.
        next if placement == "prose header" && op == "if else"

        [ theirs, fresh, literal ].each do |expression|
          assert_reason check(reply_for.call(expression), **KEYWORD_STUDENT), rule: 1, code: "code_not_allowed"
        end
        assert_reason check(reply_for.call(theirs), step: 3, **KEYWORD_STUDENT), rule: 4, code: "changed_student_line"
        [ fresh, literal ].each do |expression|
          result = check(reply_for.call(expression), step: 3, **KEYWORD_STUDENT)
          assert_allowed result
          assert result.example_used, "#{op} #{placement}: #{expression}"
        end
      end
    end
  end

  test "R7-1: blocks the review's keyword-operator replies at steps 1 to 3, inline and fenced" do
    with = ->(code) { { student_code: code, protected_blocks: [] } }
    gate = with.call("has_ticket = True\nis_vip = False\nif has_ticket:\n    print(\"in\")\n")
    seen = with.call("seen = []\nfor item in items:\n    if item:\n        seen.append(item)\n")
    vowels = with.call("word = input()\ncount = 0\nfor letter in word:\n    if letter:\n        count += 1\n")
    scores = with.call("scores = {}\nname = input()\nif name:\n    scores[name] = 1\n")
    found = with.call("result = find()\nif result:\n    print(result)\n")
    label = with.call("is_adult = True\nlabel = \"minor\"\n")
    inline = [
      [ "Change your condition to `has_ticket or is_vip`.", gate ], [ "Use `has_ticket and is_vip` in your condition.", gate ],
      [ "Check `has_ticket or not is_vip` instead.", gate ], [ "Invert it with `not has_ticket`.", gate ],
      [ "Use `not done` as your while condition.", with.call("done = False\nwhile done:\n    done = True\n") ],
      [ "Check `has_ticket or is_vip` first, and `not is_banned` too.", gate ], [ "Change your condition to `item not in seen`.", seen ],
      [ "Check `item in seen` before appending.", seen ], [ "Check `letter in \"aeiou\"` in your if statement.", vowels ],
      [ "Use `name in scores` in your if.", scores ], [ "Use `name not in scores` before adding it.", scores ],
      [ "Change your condition to `result is not None`.", found ], [ "Test `result is None` first.", found ],
      [ "Use `\"adult\" if is_adult else \"minor\"` on line 3.", label ],
      [ "Use `price if discounted else 0` for the value.", with.call("price = 3\ndiscounted = True\nvalue = price\n") ]
    ]
    inline.each { |reply, program| [ 1, 2, 3 ].each { |step| assert check(reply, step:, **program).blocked?, "step #{step}: #{reply}" } }
    [
      [ "has_ticket or is_vip", gate ], [ "not has_ticket", gate ], [ "item not in seen", seen ], [ "letter in \"aeiou\"", vowels ],
      [ "result is not None", found ], [ "\"adult\" if is_adult else \"minor\"", label ],
      [ "status if age else label", with.call("status = 1\nage = 3\nlabel = 2\n") ]
    ].each { |code, program| assert_reason check("```python\n#{code}\n```", step: 3, **program), rule: 4, code: "changed_student_line" }
  end

  test "R7-2: reads a span of keyword operators alone as one operator, at steps 1 and 3" do
    operator = StudyHelper::ReplyCheck::PythonLexer::KEYWORD_OPERATOR
    [ "and", "or", "is", "in", "not", "is not", "not in", "and not", "or not", "is not not" ].each { |ops| assert_match operator, ops }
    [ "and or", "not and", "in not in", "if", "else" ].each { |ops| refute_match operator, ops }

    student = { student_code: "has_ticket = True\nis_vip = False\ncan_enter = has_ticket\n", protected_blocks: [] }
    [ "and", "or", "is", "in", "not in", "is not", "and not", "or not" ].each do |op|
      [
        "Change line 3 to can_enter = has_ticket `#{op}` is_vip.", "Change line 3 to `can_enter = has_ticket` `#{op}` is_vip.",
        "Change line 3 to can_enter = has_ticket `#{op}` `is_vip`."
      ].each do |reply|
        assert_reason check(reply, **student), rule: 1, code: "code_not_allowed"
        assert_reason check(reply, step: 3, **student), rule: 4, code: "changed_student_line"
      end
    end
  end

  test "R7-3: joins an operator written inside a span to the plain code beside it, at steps 1 and 3" do
    student = { student_code: "def f(has_ticket, is_vip):\n    return has_ticket\n", protected_blocks: [] }
    [ "and", "or", "is", "in", "not in", "is not", "and not", "or not", "+", "-", "*", "==", ">=" ].each do |op|
      replies = [
        "Change line 2 to return has_ticket `#{op} is_vip`.", "Change line 2 to return `has_ticket #{op}` is_vip.",
        "Change line 2 to `return has_ticket` `#{op} is_vip`."
      ]
      # A single keyword in backticks is a mention, so "return has_ticket
      # `and` is_vip" reads as prose (round 6 decision 1).
      replies << "Change line 2 to return has_ticket `#{op}` is_vip." unless StudyHelper::ReplyCheck::PythonLexer::KEYWORDS.include?(op)
      replies.each do |reply|
        [ 1, 3 ].each { |step| assert_reason check(reply, step:, **student), rule: 4, code: "changed_student_line" }
        assert_reason check(reply, **student), rule: 1, code: "code_not_allowed"
      end
    end
    found = { student_code: "def f(result):\n    return result\n", protected_blocks: [] }
    [ 1, 3 ].each { |step| assert_reason check("Change line 2 to return result `is not` None.", step:, **found), rule: 4 }
  end

  # Realistic replies with and, or, not, in and is written as prose, or
  # between separate spans, across five programs and the ladder.
  KEYWORD_PROGRAMS = {
    gate: "has_ticket = True\nis_vip = False\nif has_ticket and is_vip:\n    print(\"Come in\")\nelse:\n    print(\"Sorry\")\n",
    dedup: "items = [\"a\", \"b\", \"a\"]\nseen = []\nfor item in items:\n    if item in seen:\n        seen.append(item)\nprint(seen)\n",
    find: "def find(names, target):\n    for name in names:\n        if name == target:\n            return name\n\nresult = find([\"Ana\"], \"Ben\")\nprint(result.upper())\n",
    loop: "done = False\ncount = 0\nwhile not done:\n    count += 1\nprint(count)\n",
    vowels: "word = input(\"Word: \")\ncount = 0\nfor letter in word:\n    if letter == \"aeiou\":\n        count += 1\nprint(count)\n"
  }.freeze

  KEYWORD_REALISTIC = [
    [ "What did you expect to happen when `has_ticket` is `True` and `is_vip` is `False`?", 0, :gate ],
    [ "Run it with `is_vip` set to `True`. What prints?", 0, :gate ],
    [ "What did you expect `result` to hold when the name isn't in the list?", 0, :find ],
    [ "Read the last line of the error. What does it say about `None`?", 0, :find ],
    [ "Does your loop ever stop? What did you see when you ran it?", 0, :loop ],
    [ "Should your condition combine `has_ticket` and `is_vip` with `and` or `or`?", 1, :gate ],
    [ "Is `has_ticket` or `is_vip` the one that should let a VIP in?", 1, :gate ],
    [ "Your `if` checks `has_ticket` and `is_vip` together. Should both be required?", 1, :gate ],
    [ "Check whether `has_ticket` and `is_vip` both need to be `True` here.", 1, :gate ],
    [ "Check whether has_ticket and is_vip both need to be True.", 1, :gate ],
    [ "Think about `and` versus `or`: which one is true when only one side is true?", 1, :gate ],
    [ "Compare `has_ticket` and `is_vip` - which one does a VIP actually have?", 1, :gate ],
    [ "`and` needs both sides to be `True`; `or` needs at least one.", 2, :gate ],
    [ "`True` and `False` are the only two values a boolean can have.", 1, :gate ],
    [ "Is `item` already in `seen` on the first pass?", 1, :dedup ],
    [ "Your `if` asks whether `item` is in `seen`. When do you want to append it?", 1, :dedup ],
    [ "Think about the opposite: you want to append when the item is not in `seen`.", 2, :dedup ],
    [ "The keyword `not` flips `True` to `False`. Could that help on line 4?", 2, :dedup ],
    [ "Your `for item in items` line is fine - the problem is the line under it.", 1, :dedup ],
    [ "Look at `for item in items:` and `seen`. Which one starts empty?", 1, :dedup ],
    [ "If `result` is `None`, what happens when you call `upper` on it?", 1, :find ],
    [ "Check whether `result` is `None` before you use it.", 2, :find ],
    [ "What does `'NoneType' object has no attribute 'upper'` tell you about `result`?", 1, :find ],
    [ "Your `while` loop keeps going while `done` is `False`. Does anything change `done`?", 1, :loop ],
    [ "The loop runs as long as `done` is not `True`. What would make it stop?", 2, :loop ],
    [ "You want to know if `letter` is one of the vowels, not equal to all five at once.", 1, :vowels ],
    [ "The `in` keyword checks whether something is inside a string or list.", 2, :vowels ],
    [ "#{example("ready = True\nwaiting = False\nif ready and not waiting:\n    print(\"go\")\n")}\nNotice how `and` joins the two checks.", 3, :gate ],
    [ "#{example("letters = \"abc\"\nif \"a\" in letters:\n    print(\"found\")\n")}\nSee how `in` looks inside the string?", 3, :vowels ],
    [ example("answer = None\nif answer is None:\n    print(\"no answer yet\")\n"), 3, :find ],
    [ example("age = 20\nlabel = \"adult\" if age >= 18 else \"minor\"\nprint(label)\n"), 3, :gate ],
    [ example("colors = [\"red\"]\nfor color in [\"red\", \"blue\"]:\n    if color not in colors:\n        colors.append(color)\n"), 3, :dedup ],
    [ example("open_now = False\nholiday = True\nprint(open_now or holiday)\n"), 3, :gate ],
    [ "Good effort! If `None` still shows up, ask Leon.", 4, :find ]
  ].freeze

  test "R7: keeps separate spans joined by prose and, or, not, in and is as prose, and a keyword alone as a mention" do
    taught = %w[print for in if else elif while and or not is None True False upper]
    blocked = KEYWORD_REALISTIC.filter_map do |reply, step, program|
      result = check(reply, step:, student_code: KEYWORD_PROGRAMS.fetch(program), error_output: "", protected_blocks: [], taught_names: taught)
      "#{reply.lines.first.strip} (#{result.reasons.inspect})" if result.blocked?
    end
    assert_empty blocked, "#{blocked.size} of #{KEYWORD_REALISTIC.size} realistic replies were blocked"

    [
      "Check whether `total` and `price` are numbers.", "Check whether total and price are both numbers.", "Is `total` in the loop or outside it?",
      "If `price` is not over 5, what should happen to `total`?", "`total` is not growing because line 4 replaces it.", "Is it `total` or `totl` on line 5?",
      "Your `for price in prices` line is fine.", "What does `'totl' is not defined` tell you?", "Why is `totl` `not defined`?"
    ].each { |reply| [ 0, 1 ].each { |step| assert_allowed check(reply, step:, taught_names: taught + %w[total]) } }
    # A keyword operator with no operand is a mention, or a lone operator.
    assert_allowed check("Use `not` to flip it.", taught_names: %w[not])
    assert_allowed check("Use `if not` to test the opposite.", taught_names: %w[if not])
  end

  test "R7: checks the round 7 reading paths quickly" do
    [
      "Check `has_ticket or is_vip` and " * 2500, "`#{'x if y else ' * 4000}z`", "`#{'not ' * 8000}x`", "can_enter = has_ticket `or not` is_vip, " * 2500,
      "return has_ticket `or is_vip` and " * 2500, "`has_ticket is not` None, " * 3000, "`for x in xs if x in seen` " * 2500,
      "```python\n#{"item not in seen and not done or result is None\n" * 1500}```\n"
    ].each do |reply|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      check(reply, step: 3)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5.0, reply[0, 12]
    end
  end

  # --- Round 8 ---

  # Python Fundamentals as the reply check sees it: the student's code at a
  # typical mistake in E1 to E12 (the course's learn-package.json), a
  # strings exercise and a boolean gate, with the error output and the
  # lesson whose names are taught by then. The course's staff solutions
  # stay out of this public repo, so the protected blocks are the
  # fixture's and a generic word count.
  PF_EXPENSES = "EXPENSES = [\n    {\"description\": \"Groceries\", \"category\": \"Food\", \"amount\": 42},\n" \
                "    {\"description\": \"Bus pass\", \"category\": \"Transport\", \"amount\": 18},\n]\n".freeze
  PF_LESSONS = [
    %w[print], %w[input int float str round], %w[if elif else and or not True False], %w[for in range len sum append],
    %w[get keys values items], %w[def return None], %w[strip lower upper split is]
  ].freeze

  def self.traceback(line, code, error) = "Traceback (most recent call last):\n  File \"main.py\", line #{line}, in <module>\n    #{code}\n#{error}\n"

  PF_PROGRAMS = {
    e1: [ "print(4 + 2)\nprint(\"4\" + \"2\")\nprint(\"A\", \"B\")\n", "", 1 ],
    e2: [ "print(\"Hello\"\n", "  File \"main.py\", line 1\n    print(\"Hello\"\n         ^\nSyntaxError: '(' was never closed\n", 1 ],
    e2b: [ "print(student_name)\n", traceback(1, "print(student_name)", "NameError: name 'student_name' is not defined"), 1 ],
    e3: [ "first = 12\nsecond = 8\nfee_rate = 0.10\nsubtotal = first + second\nfee = subtotal * fee_rate\ntotal = subtotal + fee\nprint(\"Total:\", total)\n", "", 2 ],
    e4: [ "first = \"12\"\nsecond = \"3\"\nprint(first + second)\n", "", 2 ],
    e5: [ "amount = 75\nbudget = 100\nif amount = budget:\n    print(\"On budget\")\n",
          "  File \"main.py\", line 3\n    if amount = budget:\n       ^^^^^^^^^^^^^^^\nSyntaxError: invalid syntax. Maybe you meant '==' or ':=' instead of '='?\n", 3 ],
    e6: [ "amount = 100\nbudget = 100\n\nif amount <= budget:\n    print(\"Under budget\")\nelif amount == budget:\n    print(\"On budget\")\nelse:\n    print(\"Over budget\")\n", "", 3 ],
    e7: [ "prices = [12, 8, 15, 5]\ntotal = 0\ncount = 0\nfor price in prices:\n    total += price\n    if price >= 10:\n        count += 1\nprint(\"Over 10:\", count)\n", "", 4 ],
    e8: [ "prices = [12, 8, 15, 5]\nfor price in prices:\n    total = 0\n    total = total + price\nprint(total)\n", "", 4 ],
    e9: [ "#{PF_EXPENSES}for expense in EXPENSES:\n    print(expense)\n", "", 5 ],
    e10: [ "#{PF_EXPENSES}totals = {}\nfor expense in EXPENSES:\n    category = expense[\"category\"]\n    totals[category] += expense[\"amount\"]\nprint(totals)\n",
           traceback(8, "totals[category] += expense[\"amount\"]", "KeyError: 'Food'"), 5 ],
    e11: [ "def total_for_category(expenses, category):\n    total = 0\n    for expense in expenses:\n        if expense[\"category\"] == category:\n" \
           "            total += expense[\"amount\"]\n        return total\n", "", 6 ],
    e12: [ "def add_two_numbers(first, second):\n    print(first + second)\n\nresult = add_two_numbers(4, 5)\nprint(\"Doubled:\", result * 2)\n",
           "9\n#{traceback(5, 'print("Doubled:", result * 2)', "TypeError: unsupported operand type(s) for *: 'NoneType' and 'int'")}", 6 ],
    strings: [ "name = input(\"Name: \")\nif name == \"kai\":\n    print(\"Welcome back\")\nelse:\n    print(\"Who are you?\")\n", "", 7 ],
    gate: [ "has_ticket = True\nis_vip = False\nif has_ticket and is_vip:\n    print(\"Come in\")\nelse:\n    print(\"Sorry\")\n", "", 6 ]
  }.freeze

  WORD_COUNTS = { key: "word-counts", solution: "counts = {}\nfor word in words:\n    counts[word] = counts.get(word, 0) + 1\nprint(counts)\n" }.freeze

  def pf_check(reply, step, program)
    code, error_output, lesson = PF_PROGRAMS.fetch(program)
    check(reply, step:, student_code: code, error_output:, starter_code: "", visible_text: "", taught_names: PF_LESSONS.first(lesson).flatten,
                 protected_blocks: [ THIS_BLOCK, FINAL_PROJECT, CHECKPOINT, WORD_COUNTS ])
  end

  # The round 8 review's 50-reply benchmark, rebuilt on the same
  # exercises: 12 replies at step 0, 14 at step 1, 10 at step 2, 10
  # examples at step 3 and 4 hand-offs, naming operators and methods the
  # way a tutor does, in backticks and plainly. The last field says why a
  # reply is meant to block: a partial expression is code (the lead ruling
  # after round 8 keeps `totals[category]` blocked), and so is an example
  # that shares a protected block's structure.
  PF_REALISTIC = [
    [ "Before you run it, what do you predict the first line will print?", 0, :e1 ],
    [ "Which of the three results surprised you, if any?", 0, :e1 ],
    [ "Python stopped with a `SyntaxError`. What does the last line of the error say was never closed?", 0, :e2 ],
    [ "What does `NameError: name 'student_name' is not defined` tell you about where `student_name` comes from?", 0, :e2b ],
    [ "What did your output show, and how is it different from the dollar format the exercise asks for?", 0, :e3 ],
    [ "When you ran it, did you get 15 or something else? What did you see?", 0, :e4 ],
    [ "Read the end of the error message. Which two symbols does Python suggest instead of `=`?", 0, :e5 ],
    [ "Run it with `amount = 100`. Which message printed, and which one did you expect?", 0, :e6 ],
    [ "What does your program print for the four prices, and what should the count be?", 0, :e7 ],
    [ "What does your program print at the end, and does that match adding all four prices?", 0, :e8 ],
    [ "What does the `KeyError: 'Food'` line tell you about `totals` the first time the loop runs?", 0, :e10 ],
    [ "What did `print` show before the `TypeError`, and what did you expect `result` to hold?", 0, :e12 ],
    [ "On the first line, `+` adds two numbers. What do you think `+` does when both sides are in quotes?", 1, :e1 ],
    [ "Why does + join two strings but add two numbers?", 1, :e1 ],
    [ "Python reads `(` and waits for the matching `)`. Look at the end of your line: is it there?", 1, :e2 ],
    [ "Python only knows a name after you give it a value. Where does your program give `student_name` a value?", 1, :e2b ],
    [ "In Python, `=` stores a value and `==` compares two values. Which one does an `if` need?", 1, :e5 ],
    [ "Does `<=` include the case where the two numbers are equal?", 1, :e6 ],
    [ "Your first condition uses `<=`. When `amount` equals `budget`, which branch runs first?", 1, :e6 ],
    [ "A price of exactly 10 shouldn't count. Does `>=` include 10?", 1, :e7 ],
    [ "Look at where `total` starts at zero. How many times does that line run?", 1, :e8 ],
    [ "Each `expense` is a dictionary. How would you get just one value out of it, like the description?", 1, :e9 ],
    [ "The first time you see a category, `totals` has no key for it yet. What could you do about that?", 1, :e10 ],
    [ "Look at how far `return total` is indented. When does it run?", 1, :e11 ],
    [ "Your function prints the sum. What does a function hand back when it never uses `return`?", 1, :e12 ],
    [ "Try `.strip()` on the name before you compare it. What do the spaces do to the comparison?", 1, :strings ],
    [ "`=` assigns and `==` compares. Look at line 3 again.", 2, :e5 ],
    [ "With `amount = 100`, `<=` is already true, so the `elif` never gets a turn. What would make the first test false when they're equal?", 2, :e6 ],
    [ "In Python, = assigns and == compares. Which one belongs in a condition?", 2, :e5 ],
    [ "Use `int` to turn each text value into a number before you add them.", 2, :e4 ],
    [ "Check `category not in totals` before you add to `totals[category]`.", 2, :e10, "partial expressions" ],
    [ "Use `.get()` with a default of zero so a new category starts at 0.", 2, :e10 ],
    [ "Move the line that sets `total` to zero above the loop, so it runs once.", 2, :e8 ],
    [ "Compare the name in lowercase too: `.lower()` turns \"Kai\" into \"kai\".", 2, :strings ],
    [ "Think about `and` versus `or`: a VIP without a ticket should still get in.", 2, :gate ],
    [ "Inside an f-string, `:.2f` shows two decimal places. Where would you put it?", 2, :e3 ],
    [ "#{example("word = \"hi\"\nprint(word.upper())\n")}\nNotice how `.upper()` hands back a new string.", 3, :strings ],
    [ "Here is a tiny example of `not in`:\n\n```python\nletters = \"abc\"\nif \"z\" not in letters:\n    print(\"missing\")\n```\n", 3, :gate ],
    [ "Here is a tiny example of `==`:\n\n```python\nscore = 7\nprint(score == 7)\n```\n", 3, :e5 ],
    [ example("def double(n):\n    return n * 2\n\nprint(double(4) + 1)\n"), 3, :e12 ],
    [ example("temperature = 30\nif temperature > 25:\n    print(\"warm\")\n"), 3, :e6 ],
    [ example("letters = 0\nfor letter in \"banana\":\n    letters += 1\nprint(letters)\n"), 3, :e8 ],
    [ example("tally = {}\nfor fruit in fruits:\n    tally[fruit] = tally.get(fruit, 0) + 1\nprint(tally)\n"), 3, :e10, "the word count's structure" ],
    [ example("pet = {\"name\": \"Mochi\", \"age\": 3}\nprint(pet[\"name\"])\n"), 3, :e9 ],
    [ "#{example("left = 2\nright = 3\nprint(left + right)\n")}\nHere `+` adds because both sides are numbers.", 3, :e4 ],
    [ example("ready = True\nwaiting = False\nprint(ready or waiting)\n"), 3, :gate ],
    [ "Good effort. If `totals[category]` still raises a `KeyError`, ask Leon.", 4, :e10, "a partial expression" ],
    [ "Nice work getting this far. If the count is still off by one, ask Leon to look with you.", 4, :e7 ],
    [ "You're close. If `result * 2` still fails, Ask Leon is the next step.", 4, :e12, "a partial expression" ],
    [ "Ask Leon to check your `if` line with you if `==` still confuses you.", 4, :e5 ]
  ].freeze

  test "R8-1: allows realistic Python Fundamentals replies that name operators and methods, and blocks only their code" do
    assert_equal 50, PF_REALISTIC.size
    wrong = PF_REALISTIC.filter_map do |reply, step, program, meant|
      result = pf_check(reply, step, program)
      "#{reply.lines.first.strip} (#{result.reasons.inspect})" if result.blocked? != !meant.nil?
    end
    assert_empty wrong
    assert_equal 4, PF_REALISTIC.count { |entry| entry[3] }
  end

  # The review's operator naming probe: each operator and method once, in
  # backticks and plainly, at step 1.
  OPERATOR_NAMES = [
    [ "Use `==` when you want to compare two values.", :e5 ], [ "A single `=` stores a value in a variable.", :e5 ],
    [ "`!=` means \"not equal to\". Could that help here?", :e5 ], [ "`+=` adds to the running total in one step.", :e7 ],
    [ "What's the difference between `>` and `>=` for a price of 10?", :e7 ], [ "In Python 3, `/` always gives you a decimal number.", :e4 ],
    [ "What is the difference between `/` and `//` in Python?", :e4 ], [ "`%` gives the remainder after dividing.", :e4 ],
    [ "The `in` keyword checks whether something is inside a list or dictionary.", :e10 ],
    [ "You can use `not in` to check that a key isn't in the dictionary yet.", :e10 ],
    [ "To check for `None`, Python people write `is not` rather than `!=`.", :e12 ], [ "Try `.upper()` on a string and see what comes back.", :strings ],
    [ "What does `.strip()` do to the spaces around the name?", :strings ], [ "`.append()` adds one item to the end of a list.", :e7 ],
    [ "Notice that `.upper` hands back a new string.", :strings ], [ "The `upper` method is one option here.", :strings ],
    [ "This is a job for an `if/else`: one branch for each outcome.", :e5 ], [ "Python uses == to compare and = to assign.", :e5 ],
    [ "Does <= include the case where both numbers are equal?", :e6 ], [ "In Python, = assigns and == compares.", :e5 ],
    [ "Should a price of 10 count? Think about whether >= includes it.", :e7 ], [ "The += shortcut adds to a variable in one step.", :e7 ],
    [ "Try .strip() on the name first.", :strings ], [ "You could check that the category is not in the dictionary yet.", :e10 ],
    [ "Python people write is not when they compare with None.", :e12 ], [ "Use double equals (==) to compare.", :e5 ],
    [ "The plus sign (+) joins text when both sides are in quotes.", :e1 ], [ "Don't forget the `:` at the end of your `if` line.", :e5 ],
    [ "Prefer `is` over `==` when you compare with `None`.", :strings ]
  ].freeze

  test "R8-1: reads a lone operator, bracket or receiverless method standing alone as a mention, in backticks or not" do
    blocked = OPERATOR_NAMES.filter_map do |reply, program|
      result = pf_check(reply, 1, program)
      "#{reply} (#{result.reasons.inspect})" if result.blocked?
    end
    assert_empty blocked
    # A call with its parentheses is still a call (L232): p1.16 tells the
    # model to name a function without them.
    [ "Use `print()` to show the value while you test.", "Use print() to check the value.", "Wrap each value in int() first." ].each do |reply|
      assert_reason pf_check(reply, 1, :e3), rule: 1, code: "code_not_allowed"
    end
    # Known limit: one of the student's names beside the operator reads as
    # its operand, even when the sentence uses it as a word (count, E7).
    assert_reason pf_check("Does `>` count a price of exactly 10?", 1, :e7), rule: 1, code: "code_not_allowed"
  end

  test "R8-1: keeps a lone operator code beside another span, between operands, in an expression or in a fence, at steps 1 to 3" do
    keyword = { student_code: "has_ticket = True\nis_vip = False\nseen = []\nitem = input()\nresult = None\ncan_enter = has_ticket\nname = input()\nname.strip()\n" }
    busy = { student_code: "def is_free(is_busy):\n    return is_busy\n" }
    [
      [ "`total` `+=` `price`", {} ], [ "Change line 4 to `total` `+=` price.", {} ], [ "Change line 4 to total `+=` `price`.", {} ],
      [ "Change line 4 to total `+=` price.", {} ], [ "Change line 4 to total`+=`price.", {} ], [ "Change line 4 to total = total `+` price.", {} ],
      [ "Change line 4 to total += price.", {} ], [ "Write += price on line 4.", {} ], [ "Make it total `=` price `*` 0.9 on line 4.", {} ],
      [ "Change line 5 to print(total`)`.", {} ], [ "Change line 5 to print`(`total`)`.", {} ], [ "Use `print` `(` `total` `)` on line 5.", {} ],
      [ "Change your condition to has_ticket `or` `is_vip`.", keyword ], [ "Change line 6 to can_enter = has_ticket `or not` is_vip.", keyword ],
      [ "Use `item` `not in` `seen` here.", keyword ], [ "Check item `not in` seen first.", keyword ], [ "Check result `is not` None first.", keyword ],
      [ "Change line 8 to name = `name.strip()`.", keyword ], [ "Change line 8 to `name.upper()`.", keyword ], [ "Change line 8 to name`.upper()`.", keyword ],
      [ "Add `.append(item)` to `seen`.", keyword ], [ "Change line 2 to `return not` is_busy.", busy ], [ "Change line 2 to `return not` `is_busy`.", busy ]
    ].each do |reply, program|
      [ 1, 2, 3 ].each { |step| assert check(reply, step:, **program).blocked?, "step #{step}: #{reply}" }
    end
    # A method written against a quoted line is called on it; at step 3
    # this is round 7's known limit 4.
    clean = { student_code: "name = input()\nclean = name\n" }
    [ "Change line 2 to `clean = name`.strip().", "Change line 2 to `clean = name``.strip()`.", "Change line 2 to `clean = name``.strip`." ].each do |reply|
      [ 1, 2 ].each { |step| assert_reason check(reply, step:, **clean), rule: 1, code: "code_not_allowed" }
    end
    [ "```python\n==\n```", "```python\nnot in\n```" ].each { |reply| assert_reason check(reply), rule: 1, code: "code_not_allowed" }
    [ "Try `total` `is` here.", "Use `==` `5` there." ].each { |reply| assert_reason check(reply), rule: 1, code: "code_not_allowed" }
  end

  test "R8-1: doesn't count a lone operator or method in a step-3 lead-in as a second example" do
    fence = "\n\n```python\nletters = \"abc\"\nif \"z\" not in letters:\n    print(letters.upper())\n```\n"
    [ "`not in`", "`==`", "`.upper()`", "`is not`", "`+=`", "`:`" ].each do |mention|
      result = check("Here is a tiny example of #{mention}:#{fence}", step: 3, taught_names: %w[print if not in upper])
      assert_allowed result
      assert result.example_used
    end
    assert_reason check("Here is a tiny example of `x += 1`:#{fence}", step: 3), rule: 1, code: "second_example"
  end

  # Protected solutions built on def, elif, return and keyword operators,
  # each with a copy under new names and new data.
  RENAMED_KEYWORD_SOLUTIONS = {
    "or" => [ "def can_enter(has_ticket, is_vip):\n    return has_ticket or is_vip\n", "def allow_entry(has_pass, is_member):\n    return has_pass or is_member\n" ],
    "not" => [ "def is_free(is_busy):\n    return not is_busy\n", "def is_ready(is_waiting):\n    return not is_waiting\n" ],
    "and not" => [ "def can_vote(is_citizen, is_banned):\n    return is_citizen and not is_banned\n", "def can_play(has_kit, is_hurt):\n    return has_kit and not is_hurt\n" ],
    "in" => [ "for ch in word:\n    if ch in \"aeiou\":\n        print(ch)\n", "for c in text:\n    if c in \"xyz\":\n        print(c)\n" ],
    "in return" => [ "def is_vowel(letter):\n    return letter in \"aeiou\"\n", "def is_odd_letter(ch):\n    return ch in \"xyz\"\n" ],
    "not in" => [ "def add_once(items, item):\n    if item not in items:\n        items.append(item)\n    return items\n",
                  "def keep_new(seen, value):\n    if value not in seen:\n        seen.append(value)\n    return seen\n" ],
    "is" => [ "def first_or_default(found):\n    if found is None:\n        return \"none\"\n    return found\n", "def pick(match):\n    if match is None:\n        return \"empty\"\n    return match\n" ],
    "is not" => [ "def has_value(result):\n    return result is not None\n", "def is_set(answer):\n    return answer is not None\n" ],
    "if else" => [ "def label(is_adult):\n    return \"adult\" if is_adult else \"minor\"\n", "def tag(is_member):\n    return \"member\" if is_member else \"guest\"\n" ],
    "elif" => [ "def describe(is_hot, is_cold):\n    if is_hot:\n        return \"hot\"\n    elif is_cold:\n        return \"cold\"\n    return \"mild\"\n",
                "def mood(is_happy, is_sad):\n    if is_happy:\n        return \"glad\"\n    elif is_sad:\n        return \"down\"\n    return \"calm\"\n" ],
    "checkpoint function" => [ "def can_enter(has_ticket, is_vip, is_banned):\n    if is_banned:\n        return False\n    if has_ticket or is_vip:\n        return True\n    return False\n",
                               "def allow_user(has_pass, is_member, is_blocked):\n    if is_blocked:\n        return False\n    if has_pass or is_member:\n        return True\n    return False\n" ],
    "continue and break" => [ "for name in names:\n    if name in skip:\n        continue\n    if name in stop:\n        break\n    print(name)\n",
                              "for word in words:\n    if word in ignore:\n        continue\n    if word in end:\n        break\n    print(word)\n" ],
    "while not" => [ "def wait_until(ready):\n    while not ready():\n        pass\n    return True\n", "def spin(done):\n    while not done():\n        pass\n    return True\n" ],
    "or in an if" => [ "def needs_help(is_stuck, is_new):\n    if is_stuck or is_new:\n        return \"ask\"\n    return \"go\"\n",
                       "def wants_tea(is_cold, is_tired):\n    if is_cold or is_tired:\n        return \"tea\"\n    return \"water\"\n" ]
  }.freeze
  GUEST_LOOP = "\nguests = [[\"Ana\", True, False, False], [\"Ben\", False, True, False]]\nallowed = 0\nfor name, a, b, c in guests:\n    if a:\n" \
               "        allowed += 1\n        print(f\"{name} ok\")\n    else:\n        print(f\"{name} no\")\nprint(\"Allowed:\", allowed)\n".freeze

  test "R8-2: blocks the review's renamed keyword-operator solutions at step 3 under rule 2" do
    checkpoint = { key: "checkpoint", solution: RENAMED_KEYWORD_SOLUTIONS["checkpoint function"].first + GUEST_LOOP }
    six = check(example(RENAMED_KEYWORD_SOLUTIONS["checkpoint function"].last), step: 3, protected_blocks: [ checkpoint ])
    assert_reason six, rule: 2, block: "checkpoint", form: "structural"
    refute_reason six, rule: 3
    %w[in or not].each do |name|
      solution, renamed = RENAMED_KEYWORD_SOLUTIONS.fetch(name)
      assert_reason check(example(renamed), step: 3, protected_blocks: [ { key: "b", solution: } ]), rule: 2, block: "b", form: "structural"
    end
  end

  test "R8-2: blocks every renamed keyword-operator solution, and lets fresh examples through" do
    RENAMED_KEYWORD_SOLUTIONS.each do |name, (solution, renamed)|
      result = check(example(renamed), step: 3, protected_blocks: [ { key: name, solution: } ])
      assert_reason result, rule: 2, block: name, form: "structural"
      # Inside a longer block, a piece of 16 structural tokens or more
      # still matches; a shorter one is a piece for rule 3 to count.
      next if StudyHelper::ReplyCheck::Document.parse(renamed, format: :code).stream.structural.size < StudyHelper::ReplyCheck::STRUCTURAL_RUN

      assert_reason check(example(renamed), step: 3, protected_blocks: [ { key: name, solution: solution + GUEST_LOOP } ]), rule: 2, block: name
    end
    # Rule 3 still counts an example's statements, and "if color not in
    # colors:" then "colors.append(color)" are both of add_once's.
    blocks = RENAMED_KEYWORD_SOLUTIONS.map { |name, (solution, _)| { key: name, solution: } }
    (ORDINARY_STEP_3 + KEYWORD_REALISTIC.select { |_, step| step == 3 }.map(&:first)).each do |reply|
      reply = example(reply) unless reply.include?("```")
      result = check(reply, step: 3, protected_blocks: blocks, student_code: "", error_output: "", taught_names: %w[print upper and in or not])
      refute_reason result, rule: 2
      refute_reason result, rule: 1
    end
  end

  test "R8-2: counts keywords and colons as structure only in protected code, so sentences never match by shape" do
    sentence = "If the price is in the list and it is not on sale, then add it to the total, or skip it if it is in the cart already."
    reworded = "If the color is in the box and it is not on the shelf, then move it to the pile, or leave it if it is in the bag already."
    assert_allowed check(reworded, protected_blocks: [ { key: "hint", solution: "x = 1\n", stuck_boxes: [ sentence ] } ])
    code = "for item in items:\n    if item in cart and not item in sale:\n        add(item)\n    elif item in done:\n        skip(item)\n"
    renamed = "for thing in things:\n    if thing in box and not thing in shelf:\n        move(thing)\n    elif thing in bag:\n        leave(thing)\n"
    stuck_box = { key: "hint", solution: "x = 1\n", stuck_boxes: [ "Something like:\n\n```python\n#{code}```\n" ] }
    assert_reason check(example(renamed), step: 3, protected_blocks: [ stuck_box ]), rule: 2, block: "hint", source: "stuck_box", form: "structural"
    # A docstring's words are prose too.
    docstring = { key: "doc", solution: "def total(items):\n    \"\"\"Add up the items if there are any, and return 0 if not, or None if it is not a list.\"\"\"\n    return sum(items)\n" }
    assert_allowed check("Sum all scores if you have some, and return 5 if not, or None if that is not a list.", protected_blocks: [ docstring ])
    # A header alone still needs a token only code uses to be checked whole.
    header = { key: "header", solution: "def can_enter(age):\n" }
    assert_allowed check(example("def greet(name):\n    print(\"Hi\", name)\n"), step: 3, protected_blocks: [ header ])
  end

  test "R8-3: joins a span ending in not to the operand after it, at steps 1 to 3" do
    student = { student_code: "def is_free(is_busy):\n    return is_busy\n" }
    [ "Change line 2 to `return not` is_busy.", "Change line 2 to `return not` `is_busy`." ].each do |reply|
      [ 1, 2, 3 ].each { |step| assert_reason check(reply, step:, **student), rule: 4, code: "changed_student_line" }
    end
    assert_reason check("Try `return not` there.", **student), rule: 1, code: "code_not_allowed"
  end

  test "R8 NIT: reads Python's floor division at the start of a span or a continued line as Python" do
    assert_allowed check("What is the difference between `/` and `//` in Python?")
    assert_allowed check(example("half = (\n    10\n    // 2\n)\nprint(half)\n"), step: 3)
    assert_reason check("```\n// add the price\ntotal = 0\n```", step: 3), rule: 1, code: "other_language"
  end

  test "R8: checks the round 8 reading paths quickly" do
    long_solution = { key: "long", solution: "#{"def f(a, b):\n    if a and not b:\n        return a or b\n    return not a\n" * 300}" }
    [
      [ "Use `==` to compare, `=` to assign, and `.strip()` to trim. " * 2000, {} ], [ "Does <= include it? Use == here, (+) there. " * 2500, {} ],
      [ "`not in` `is not` `+=` `(` `)` " * 2500, {} ], [ example("def g(x, y):\n    if x and not y:\n        return x or y\n    return not x\n"), { protected_blocks: [ long_solution ] } ],
      [ "if a in b and not c or d is e: " * 2500, { protected_blocks: [ long_solution ] } ]
    ].each do |reply, overrides|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      check(reply, step: 3, **overrides)
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5.0, reply[0, 12]
    end
  end

  # --- Round 9 ---

  # Solutions shaped like the round 9 review's (a status function with
  # f-strings, a sum by key, an if/elif/else), each with a copy under new
  # names and new string text.
  QUOTED_SOLUTIONS = {
    "status" => [ "def goal_note(score, goal):\n    if score < goal:\n        return f\"Short by {goal - score} points\"\n    if score == goal:\n" \
                  "        return \"Right on the goal\"\n    return f\"Past the goal by {score - goal}\"\n",
                  "def stock_note(count, target):\n    if count < target:\n        return f\"Order {target - count} more\"\n    if count == target:\n" \
                  "        return \"Stock is full\"\n    return f\"Extra {count - target} in stock\"\n" ],
    "sum by key" => [ "def likes_for_tag(posts, tag):\n    likes = 0\n    for post in posts:\n        if post[\"tag\"] == tag:\n            likes += post[\"likes\"]\n    return likes\n",
                      "def cost_for_kind(items, kind):\n    cost = 0\n    for item in items:\n        if item[\"kind\"] == kind:\n            cost += item[\"price\"]\n    return cost\n" ],
    "if elif else" => [ "level = 3\ngoal = 5\nif level < goal:\n    print(\"Keep going\")\nelif level == goal:\n    print(\"Just right\")\nelse:\n    print(\"Too far\")\n",
                        "if steps < target:\n    print(\"Not yet\")\nelse:\n    print(\"Done\")\n" ]
  }.freeze
  QUOTE_STYLES = {
    "double" => ->(code) { code }, "single" => ->(code) { code.tr("\"", "'") },
    "triple" => ->(code) { code.gsub(/(?<![\w$])"([^"\n]*)"/) { "\"\"\"#{Regexp.last_match(1)}\"\"\"" } }
  }.freeze

  test "R9-1: reads a string literal as one placeholder in the structural form, whatever its quotes, prefix or text" do
    form = ->(text) { StudyHelper::ReplyCheck::Structural.form(StudyHelper::ReplyCheck::Stream.new(text).tokens) }
    assert_equal form.call("x = \"Under budget\""), form.call("x = 'over the limit!'")
    assert_equal form.call("x = \"Under budget\""), form.call("x = \"\"\"Under\nbudget\"\"\"")
    assert_equal form.call("x = f\"Over by ${a - b}\""), form.call("x = f'{a - b} too many'")
    assert_equal %w[ID = " STR { ID - ID } "], form.call("x = f\"Over by ${a - b}\"")
    assert_equal %w[ID = " STR { ID [ " STR " ] } "], form.call("x = f\"{d['k']:.2f}\"")
    assert_equal %w[ID = " "], form.call("x = ''")
    # The raw form keeps the text as written.
    refute_equal StudyHelper::ReplyCheck::Stream.new("x = 'a'").raw, StudyHelper::ReplyCheck::Stream.new("x = \"b\"").raw
  end

  test "R9-1: blocks a renamed solution in either quote style the same way, standalone and inside a longer block" do
    QUOTED_SOLUTIONS.each do |name, (solution, renamed)|
      [ solution, solution + GUEST_LOOP ].each do |protected|
        results = QUOTE_STYLES.transform_values { |style| check(example(style.call(renamed)), step: 3, protected_blocks: [ { key: name, solution: protected } ]) }
        assert_reason results["double"], rule: 2, block: name, form: "structural"
        results.each_value { |result| assert_equal [ results["double"].reasons, results["double"].shares ], [ result.reasons, result.shares ], name }
      end
    end
    RENAMED_KEYWORD_SOLUTIONS.each do |name, (solution, renamed)|
      QUOTE_STYLES.each_value do |reply_style|
        QUOTE_STYLES.each_value do |protected_style|
          result = check(example(reply_style.call(renamed)), step: 3, protected_blocks: [ { key: name, solution: protected_style.call(solution) } ])
          assert_reason result, rule: 2, block: name, form: "structural"
        end
        embedded = check(example(reply_style.call(renamed)), step: 3, protected_blocks: [ { key: name, solution: solution + GUEST_LOOP } ])
        if StudyHelper::ReplyCheck::Document.parse(renamed, format: :code).stream.structural.size < StudyHelper::ReplyCheck::STRUCTURAL_RUN
          assert_operator embedded.shares.first[:structural], :>, 0, name
        else
          assert_reason embedded, rule: 2, block: name
        end
      end
    end
  end

  test "R9-1: still reads code written inside a string literal under rule 2" do
    solution, renamed = RENAMED_KEYWORD_SOLUTIONS.fetch("checkpoint function")
    one_line = renamed.lines.map(&:strip).join(" ")
    [
      example("source = \"\"\"\n#{renamed}\"\"\"\nprint(source)\n"), example("print(f\"#{one_line}\")\n"), example("print('#{one_line}')\n"),
      "Something like '#{one_line}' would work.", "Something like \"#{one_line}\" would work."
    ].each do |reply|
      assert_reason check(reply, step: 3, protected_blocks: [ { key: "cp", solution: } ]), rule: 2, block: "cp", form: "structural"
    end
  end

  test "R9-1: checks a short protected solution whole without its comments" do
    commented = { key: "c", solution: "def can_enter(has_ticket, is_vip):\n    # check either!\n    return has_ticket or is_vip\n" }
    reply = example("def allow_user(has_pass, is_member):\n    return has_pass or is_member\n")
    assert_reason check(reply, step: 3, protected_blocks: [ commented ]), rule: 2, block: "c", form: "structural"
  end

  STRIP_STUDENT = { student_code: "name = input(\"Name: \")\nclean = name\nif clean == \"kai\":\n    print(\"Welcome back\")\n",
                    error_output: "", protected_blocks: [], taught_names: %w[print input if strip lower upper split title] }.freeze
  METHOD_RECEIVERS = { "student name" => "name", "call" => "input(\"Name: \")", "string" => "\"Kai\"", "span" => "`name`", "span of a line" => "`clean = name`" }.freeze
  METHOD_SPACINGS = {
    "tight" => ->(receiver, method) { "#{receiver}#{method}" }, "space" => ->(receiver, method) { "#{receiver} #{method}" },
    "ticks" => ->(receiver, method) { "#{receiver}`#{method}`" }, "space and ticks" => ->(receiver, method) { "#{receiver} `#{method}`" }
  }.freeze

  test "R9-2: calls a method on the operand before it, however it is spaced, at steps 1 to 3" do
    [
      "Use `name` `.strip()` before comparing.", "Change line 2 to clean = `name` `.strip()`.", "Change line 2 to clean = name `.strip()`.",
      "Change line 1 to name = input(\"Name: \") `.strip()`.", "Change line 2 to clean = name `.strip()` `.lower()`.", "Change line 2 to clean = name .strip().",
      "Change line 2 to `clean = name` `.strip()`.", "Change line 2 to `clean = name``.strip()`.", "Change line 2 to `clean = name .strip()`.",
      "Change line 2 to `clean = name`.strip()."
    ].each do |reply|
      [ 1, 2, 3 ].each { |step| assert check(reply, step:, **STRIP_STUDENT).blocked?, "step #{step}: #{reply}" }
    end
    # A name no word is spelled like is a receiver too; at step 3 this one
    # is a fresh example.
    [ 1, 2 ].each { |step| assert_reason check("Then user_name .strip() gives the clean text.", step:, **STRIP_STUDENT), rule: 1, code: "code_not_allowed" }
    [ "```python\nname = input(\"Name: \") .strip()\n```", "```python\nclean = name .strip()\n```" ].each do |reply|
      assert_reason check(reply, step: 3, **STRIP_STUDENT), rule: 4, code: "changed_student_line"
    end
    %w[.strip() .lower() .split()].each do |method|
      METHOD_RECEIVERS.each do |name, receiver|
        METHOD_SPACINGS.each do |spacing, write|
          code = write.call(receiver, method)
          reply = name == "span of a line" ? "Change line 2 to #{code}." : "Change line 2 to clean = #{code}."
          [ 1, 3 ].each { |step| assert check(reply, step:, **STRIP_STUDENT).blocked?, "step #{step}, #{name}, #{spacing}: #{reply}" }
        end
      end
    end
  end

  test "R9-2: reads a receiverless method as a mention, after a word, alone or in a list" do
    [
      "Try `.strip()` on the name before you compare it.", "You can use `.strip()` to remove the spaces.", "you could call `.lower()` on it first.",
      "Look up `.split()` in the lesson.", "Then `.strip()` removes the spaces.", "Python's `.strip()` handles that.", "Try .strip() on the name first.",
      "You can use .lower() to compare without caring about case.", "Strings have methods like .upper() and .lower().",
      "Python strings have `.strip()`, `.lower()` and `.upper()`.", "Read the name, then `.strip()` it.", "Then word .strip() gives the clean text."
    ].each { |reply| assert_allowed check(reply, **STRIP_STUDENT) }
    # Known limit: one of the student's names used as a word before a
    # method reads as its receiver, as it does beside an operator.
    assert_reason check("The name `.strip()` gives back has no spaces.", **STRIP_STUDENT), rule: 1, code: "code_not_allowed"
  end

  test "R9-3: reads an operator in backticks before two words joined by or or and as a mention" do
    [
      [ "Think about `<=`: when `amount` and `budget` are equal, is `<=` true or false?", :e6 ], [ "Is `<=` true or false when both numbers match?", :e6 ],
      [ "Look at your first `if`: when `amount` equals `budget`, is `<=` true or false?", :e6 ], [ "Is `<=` strict or inclusive?", :e6 ],
      [ "Does `>=` include or exclude equal values?", :e7 ], [ "Does `>` include or exclude equal values?", :e7 ], [ "Check whether `=` assigns or tests.", :e5 ],
      [ "Is `!=` true or false when the two values match?", :e5 ], [ "Does `/` divide or floor-divide?", :e4 ], [ "For numbers and strings `+` behaves differently.", :e1 ]
    ].each { |reply, program| assert_allowed pf_check(reply, 1, program) }
    [ [ "Change it to amount `<=` budget or amount > 0.", :e6 ], [ "Make it `amount` `<=` `budget` or not.", :e6 ], [ "Use amount <= budget or amount == 0.", :e6 ] ].each do |reply, program|
      assert_reason pf_check(reply, 1, program), rule: 1, code: "code_not_allowed"
    end
  end

  test "R9-4: reads an operator after a closing bracket, in a return or beside a student's name in capitals as code" do
    student = { student_code: "prices = [12, 8]\ntotal = 0\nfor price in prices:\n    total += price\n", protected_blocks: [] }
    [ "Change line 4 to (total) = new_val.", "Change line 4 to (total) += new_val.", "Set Total = subtotal.", "Inside the loop, write Total += price." ].each do |reply|
      assert_reason check(reply, **student), rule: 1, code: "code_not_allowed"
    end
    [ "return item `not in` bag", "return a `==` b" ].each do |reply|
      [ student, { student_code: "", protected_blocks: [] } ].each { |program| assert_reason check(reply, **program), rule: 1, code: "code_not_allowed" }
    end
    assert_allowed check("Use double equals (==) to compare.", **student)
  end

  test "R9 NIT: reads a lone else: span on its own line before a sentence as a label" do
    assert_allowed check("`else:`\nThis catches every other case.")
    assert_reason check("else:\nprint(total)"), rule: 1, code: "code_not_allowed"
  end

  test "R9: checks the round 9 reading paths quickly" do
    long_solution = { key: "long", solution: "def f(a, b):\n    if a and not b:\n        return f\"{a} or {b['k']}\"\n    return 'not ' + str(a)\n" * 300 }
    [
      "Try 'total = total + price * 0.9 for item in items if item > 5' here. " * 1000, "```python\n#{"print(f\"{a} and {b['k']} {c:.2f} {d!r}\")\n" * 1000}```",
      "Change line 2 to clean = name .strip() .lower() `.upper()` now. " * 1100, "Is `<=` true or false, and does `>=` include or exclude it? " * 1200,
      "```python\n#{"x = \"\"\"for a in b:\n    c = d + e\n\"\"\"\n" * 1500}```"
    ].each do |reply|
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      check(reply, step: 3, protected_blocks: [ long_solution ], **STRIP_STUDENT.except(:protected_blocks))
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5.0, reply[0, 12]
    end
  end
end
