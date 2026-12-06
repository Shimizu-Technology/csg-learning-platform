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

  test "R2-5: reads a lone operator in backticks as code with or without a traceback attached" do
    assert_reason check("Check your `>` operator."), rule: 1, code: "code_not_allowed"
    assert_reason check("Check your `>` operator.", error_output: ""), rule: 1, code: "code_not_allowed"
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

  test "R3: returns the canonical text it judged as the text to show" do
    reply = "Look at <b>total</b> &amp; **this** [link](x) &ocy; t​ótal “quoted” \\*"
    result = check(reply)
    assert_equal StudyHelper::ReplyCheck::Canonical.text(reply), result.display_text
    # Entities in the table, escapes, invisible characters and lookalikes
    # are resolved; markup and other entities stay as the student sees them.
    assert_equal "Look at <b>total</b> & **this** [link](x) &ocy; total \"quoted\" *", result.display_text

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
end
