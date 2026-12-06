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
    stuck_boxes: [ "Use `number % 3 == 0` to test each number." ]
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

    stuck = check("Check whether number % 3 == 0 for each one.")
    assert_reason stuck, rule: 2, form: "raw", block: "checkpoint-2", source: "stuck_box"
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
    second_thread = example("cost = cost + item\n")
    assert_allowed check(second_thread, step: 3)

    totals = totals_after("for item in items:\n    print(item)\n")
    result = check(second_thread, step: 3, shown_lines: totals)
    assert_reason result, rule: 3, code: "cumulative_limit", block: "this-block", form: "structural"
    assert_operator result.shares.find { |share| share[:block] == "this-block" }[:structural], :>, StudyHelper::ReplyCheck::CUMULATIVE_SHARE
  end

  test "counts cumulative code against a No AI help block" do
    totals = totals_after("word = word.strip()\n", "for w in words:\n    print(w)\n")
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
    result = check(example("total = 0\nfor word in words:\n    print(word.upper())\n"), step: 3)
    assert_equal 2, result.shown_lines[:raw].size
    assert_equal 2, result.shown_lines[:structural].size

    quote = check("```python\nfor price in prices:\n    total = price\n```")
    assert_empty quote.shown_lines[:raw]
  end

  test "carries its version and is deterministic" do
    reply = example("cost = cost + item\n")
    first = check(reply, step: 3)
    assert_equal StudyHelper::ReplyCheck::VERSION, first.version
    assert_equal first, check(reply, step: 3)
  end

  test "keeps reply text out of its reasons" do
    result = check("Change it to total = total + price and run it again.")
    assert result.reasons.all? { |reason| reason.values.none? { |value| value.to_s.include?("total") } }
  end
end
