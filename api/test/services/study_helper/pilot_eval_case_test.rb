require "test_helper"

# Table-driven unit tests for StudyHelper::PilotEvalCase identity token rules,
# home-folder path blocking, and tightened Python error copy exemptions.
class StudyHelper::PilotEvalCaseTest < ActiveSupport::TestCase
  FakeUser = Struct.new(:first_name, :last_name, :full_name, :email, :handle, :github_username, :github_verified_login, keyword_init: true) do
    def try(method_name)
      respond_to?(method_name) ? public_send(method_name) : nil
    end
  end
  FakeNamed = Struct.new(:name, :short_name, keyword_init: true)
  FakeThread = Struct.new(:user, :cohort, :school, keyword_init: true)
  FakeMessage = Struct.new(:body, :code_card, keyword_init: true)

  DEFAULT_COHORT = FakeNamed.new(name: "Cohort 7Q")
  DEFAULT_SCHOOL = FakeNamed.new(name: "Coral Reef Academy", short_name: "CRA")

  # [ description, learner_attrs, text, expected_kind, expected_word_substring ]
  REFUSED_IDENTITY = [
    # Round 1 table: accents, apostrophes/okina/backtick, joined forms, invisibles, email local
    [ "José Muña accent-stripped first", { first_name: "José", last_name: "Muña" }, "My name is Jose and the loop fails", :name, "Jose" ],
    [ "José Muña accent-stripped last", { first_name: "José", last_name: "Muña" }, "Muna here", :name, "Muna" ],
    [ "Jose accented spelling", { first_name: "Jose", last_name: "Reyes" }, "José is stuck", :name, "José" ],
    [ "Håle' stripped", { first_name: "Håle'", last_name: "Ta'itano" }, "Hale cannot see why the loop resets", :name, "Hale" ],
    [ "Ta'itano stripped", { first_name: "Håle'", last_name: "Ta'itano" }, "Taitano tried printing total", :name, "Taitano" ],
    [ "Ta'itano ASCII apostrophe", { first_name: "Håle'", last_name: "Ta'itano" }, "Ta'itano asked about return", :name, "Ta'itano" ],
    [ "Ta'itano right curly apostrophe", { first_name: "Håle'", last_name: "Ta'itano" }, "Ta\u2019itano asked about return", :name, "Ta\u2019itano" ],
    [ "Ta'itano left curly apostrophe", { first_name: "Håle'", last_name: "Ta'itano" }, "Ta\u2018itano asked about return", :name, "Ta\u2018itano" ],
    [ "Ta'itano modifier apostrophe", { first_name: "Håle'", last_name: "Ta'itano" }, "Ta\u02BCitano asked about return", :name, "Ta\u02BCitano" ],
    [ "Ta'itano Hawaiian okina", { first_name: "Håle'", last_name: "Ta'itano" }, "Ta\u02BBitano asked about return", :name, "Ta\u02BBitano" ],
    [ "Ta'itano backtick", { first_name: "Håle'", last_name: "Ta'itano" }, "Ta`itano asked about return", :name, "Ta`itano" ],
    [ "Ka'u exact joined 3-letter", { first_name: "Ka'u", last_name: "Ta'i" }, "Ka'u cannot finish the loop", :name, "Ka'u" ],
    [ "Ta'i exact joined 3-letter", { first_name: "Ka'u", last_name: "Ta'i" }, "Ta'i got the wrong sum", :name, "Ta'i" ],
    [ "Anne-Marie joined", { first_name: "Anne-Marie", last_name: "Dela Cruz" }, "Annemarie got stuck on line 3", :name, "Annemarie" ],
    [ "Dela Cruz joined", { first_name: "Anne-Marie", last_name: "Dela Cruz" }, "Delacruz tried adding a counter", :name, "Delacruz" ],
    [ "D'Angelo joined", { first_name: "Marco", last_name: "D'Angelo" }, "Dangelo asked for a hint", :name, "Dangelo" ],
    [ "Lance plural", { first_name: "Lance", last_name: "Perez" }, "Lances loop never updates total", :name, "Lances" ],
    [ "Lance possessive", { first_name: "Lance", last_name: "Perez" }, "Lance's code prints zero", :name, "Lance's" ],
    [ "Lance digit boundary", { first_name: "Lance", last_name: "Perez" }, "lance2 = 5", :name, "lance" ],
    [ "Lance quoted digits", { first_name: "Lance", last_name: "Perez" }, '"lance01"', :name, "lance" ],
    [ "Lance camelCase", { first_name: "Lance", last_name: "Perez" }, "lanceTotal stays zero", :name, "lanceTotal" ],
    [ "Lance filename prefix", { first_name: "Lance", last_name: "Perez" }, "lancehw.py crashes on line 4", :name, "lancehw" ],
    [ "Lance zero-width space", { first_name: "Lance", last_name: "Perez" }, "La\u200Bnce is stuck on this", :name, "Lance" ],
    [ "Lance soft hyphen", { first_name: "Lance", last_name: "Perez" }, "La\u00ADnce is stuck on this", :name, "Lance" ],
    [ "Lance full-width", { first_name: "Lance", last_name: "Perez" }, "\uFF2C\uFF41\uFF4E\uFF43\uFF45 is stuck on this", :name, "Lance" ],
    [ "Email local with no name", { first_name: nil, last_name: nil, email: "lperez2009@gmail.com" }, "Look at lperez2009 in the output", :email, "lperez2009" ],

    # Round 2 regressions: apostrophe-gluing, f/b-strings, contractions, literal escapes, prefix tokens
    [ "f-string single quote", { first_name: "Lance", last_name: "Perez" }, "print(f'Lance has {total}')", :name, "Lance" ],
    [ "f-string lowercase", { first_name: "Lance", last_name: "Perez" }, "print(f'lance has {total}')", :name, "lance" ],
    [ "contraction 'll", { first_name: "Lance", last_name: "Perez" }, "Lance'll ask", :name, "Lance" ],
    [ "contraction 'd", { first_name: "Lance", last_name: "Perez" }, "Lance'd ask", :name, "Lance" ],
    [ "missing space after closing quote", { first_name: "Lance", last_name: "Perez" }, "'Lance'is here", :name, "Lance" ],
    [ "byte string prefix", { first_name: "Lance", last_name: "Perez" }, "b'Lance'", :name, "Lance" ],
    [ "f-string email local part", { first_name: nil, last_name: nil, email: "lperez2009@gmail.com" }, "f'lperez2009'", :email, "lperez2009" ],
    [ "f-string cohort name", { first_name: "Lance", last_name: "Perez" }, "f'Cohort 7Q starts'", :cohort, "Cohort 7Q" ],
    [ "literal \\n escape before name", { first_name: "Lance", last_name: "Perez" }, 'print("\\nlance")', :name, "lance" ],
    [ "literal \\t escape before name", { first_name: "Lance", last_name: "Perez" }, 'print("\\tlance")', :name, "lance" ],
    [ "literal \\r escape before name", { first_name: "Lance", last_name: "Perez" }, 'print("\\rlance")', :name, "lance" ],
    [ "prefix lancescore in prose", { first_name: "Lance", last_name: "Perez" }, "My lancescore variable is wrong", :name, "lancescore" ],
    [ "prefix lancelist in prose", { first_name: "Lance", last_name: "Perez" }, "Why does lancelist stay empty?", :name, "lancelist" ],
    [ "prefix lancetotal in prose", { first_name: "Lance", last_name: "Perez" }, "The lancetotal never changes", :name, "lancetotal" ],
    [ "prefix lancehw in prose", { first_name: "Lance", last_name: "Perez" }, "In lancehw the loop stops early", :name, "lancehw" ],
    [ "full generic email still refused", { first_name: nil, last_name: nil, email: "student@example.test" }, "Reply to student@example.test", :email, "student example test" ]
  ].freeze

  # [ description, learner_attrs, text ]
  ACCEPTED_IDENTITY = [
    [ "start for Art", { first_name: "Art", last_name: "Vega" }, "Where should I start on this exercise?" ],
    [ "manner for Ann", { first_name: "Ann", last_name: "Silva" }, "Handle the edge case in the same manner." ],
    [ "danger for Dan", { first_name: "Dan", last_name: "Vega" }, "Is there any danger of an infinite loop?" ],
    [ "same for Sam", { first_name: "Sam", last_name: "Vega" }, "The total stays the same every time." ],
    [ "princess for Chris", { first_name: "Chris", last_name: "Vega" }, "My game prints princess instead of knight." ],
    [ "change prose for Chan", { first_name: "Chan", last_name: "Vega" }, "I tried to change (swap) the two values." ],
    [ "change code for Chan", { first_name: "Chan", last_name: "Vega" }, "change = paid - cost" ],
    [ "translate for Tran", { first_name: "Tran", last_name: "Vega" }, "translate(text)" ],
    [ "generate for Gene", { first_name: "Gene", last_name: "Vega" }, "generate(5)" ],
    [ "length for Leng", { first_name: "Leng", last_name: "Vega" }, "length = len(items)" ],
    [ "random for Rand", { first_name: "Rand", last_name: "Vega" }, "import random" ],
    [ "balance for Lance", { first_name: "Lance", last_name: "Perez" }, "Check my balance before the loop ends." ],
    [ "generic email local part student", { first_name: nil, last_name: nil, email: "student@example.test" }, "A student loop does not update total." ],
    [ "generic email local part code", { first_name: nil, last_name: nil, email: "code@example.test" }, "My code returns zero on every call." ],
    [ "generic email local part test", { first_name: nil, last_name: nil, email: "test@example.test" }, "The test case fails on an empty list." ],
    [ "generic email local part user", { first_name: nil, last_name: nil, email: "user@example.test" }, "Ask the user for two numbers first." ],
    [ "generic email local part class", { first_name: nil, last_name: nil, email: "class@example.test" }, "How do I define a class in Python?" ]
  ].freeze

  test "identity token rule refuses all refused cases with staff word and accepts all accepted cases" do
    REFUSED_IDENTITY.each do |label, attrs, text, expected_kind, expected_word|
      rules = build_rules(attrs)
      match = StudyHelper::PilotEvalCase.match_identity(text, rules, allow_prefix: true)
      assert match, "Expected refusal for [#{label}]: #{text.inspect}"
      assert_equal expected_kind, match.kind, "Wrong kind for [#{label}]: #{text.inspect}"
      message = StudyHelper::PilotEvalCase.identity_message(match.kind, match.word)
      assert_includes message, "(\"#{expected_word}\")", "Expected message to name staff word #{expected_word.inspect} for [#{label}], got: #{message}"
    end

    ACCEPTED_IDENTITY.each do |label, attrs, text|
      rules = build_rules(attrs)
      match = StudyHelper::PilotEvalCase.match_identity(text, rules, allow_prefix: true)
      assert_nil match, "Expected acceptance for [#{label}]: #{text.inspect}, but matched #{match.inspect}"
    end
  end

  test "exercise ref uses exact rule only and does not apply prefix rule" do
    chan_rules = build_rules(first_name: "Chan", last_name: "Vega")
    assert_nil StudyHelper::PilotEvalCase.match_identity("channel-count/total", chan_rules, allow_prefix: false)
    assert_nil StudyHelper::PilotEvalCase.match_identity("chanhw/total", chan_rules, allow_prefix: false)

    lance_rules = build_rules(first_name: "Lance", last_name: "Perez")
    assert_nil StudyHelper::PilotEvalCase.match_identity("lancescore/total", lance_rules, allow_prefix: false)
    assert StudyHelper::PilotEvalCase.match_identity("lance-practice/sum", lance_rules, allow_prefix: false)
  end

  test "refuses home-folder paths whoever typed them" do
    [
      'File "/Users/lperez/Desktop/hw.py", line 4, in <module>',
      "Look at /Users/someone/project/main.py for the error",
      "Running /home/ci/app.py failed on line 2",
      'File "C:\\Users\\alice\\Desktop\\hw.py", line 1',
      "Path c:/users/alex/code.py won't open"
    ].each do |text|
      assert_match StudyHelper::PilotEvalCase::HOME_FOLDER_PATH, text, "Expected home-folder path refusal for: #{text}"
    end

    [
      'File "main.py", line 4, in <module>',
      'File "<stdin>", line 1, in <module>',
      "Use /api/v1/users/profile to fetch data"
    ].each do |text|
      refute_match StudyHelper::PilotEvalCase::HOME_FOLDER_PATH, text, "Did not expect home-folder path match for: #{text}"
    end
  end

  test "tightened Python error exemption allows fixed templates and refuses long/spaced quoted values and non-bare paths as copies" do
    exempt_errors = [
      'Traceback (most recent call last):\n  File "main.py", line 4, in <module>',
      "UnboundLocalError: cannot access local variable 'total' where it is not associated with a value",
      "UnboundLocalError: local variable 'total' referenced before assignment",
      "TabError: inconsistent use of tabs and spaces in indentation",
      "ModuleNotFoundError: No module named 'pandas'",
      "EOFError: EOF when reading a line",
      "SyntaxError: EOL while scanning string literal",
      "SyntaxError: invalid syntax. Maybe you meant '==' or ':=' instead of '='?",
      "SyntaxError: cannot assign to expression here. Maybe you meant '==' instead of '='?",
      "ValueError: invalid literal for int() with base 10: 'abc'"
    ]

    non_exempt_errors = [
      'File "/Users/lperez/Desktop/hw.py", line 4, in <module>',
      'File "/opt/school/folder/hw.py", line 4, in <module>',
      "ValueError: invalid literal for int() with base 10: 'i live in dededo with my mom and dog'",
      "ValueError: invalid literal for int() with base 10: 'two words'",
      "ValueError: invalid literal for int() with base 10: '#{'a' * 31}'",
      "KeyError: 'my secret key with spaces'"
    ]

    corpus = StudyHelper::PilotEvalCase.build_corpus([
      FakeMessage.new(
        body: "My code crashed with an error",
        code_card: {
          "source" => "handoff",
          "files" => [],
          "run" => { "status" => "error", "output" => (exempt_errors + non_exempt_errors).join("\n") }
        }
      )
    ])

    exempt_errors.each do |err|
      refute StudyHelper::PilotEvalCase.copies_learner?("I got:\n#{err}", corpus),
        "Expected standard Python error to be exempt from copy check: #{err}"
    end

    non_exempt_errors.each do |err|
      assert StudyHelper::PilotEvalCase.copies_learner?("I got:\n#{err}", corpus),
        "Expected non-exempt error to be refused as a copy: #{err}"
    end
  end

  private

  def build_rules(attrs)
    user = FakeUser.new(
      first_name: attrs[:first_name],
      last_name: attrs[:last_name],
      full_name: attrs[:full_name] || [ attrs[:first_name], attrs[:last_name] ].compact.join(" "),
      email: attrs[:email] || "neutral-99@example.test",
      handle: attrs[:handle],
      github_username: attrs[:github_username],
      github_verified_login: attrs[:github_verified_login]
    )
    thread = FakeThread.new(user: user, cohort: DEFAULT_COHORT, school: DEFAULT_SCHOOL)
    StudyHelper::PilotEvalCase.build_identity_rules(thread)
  end
end
