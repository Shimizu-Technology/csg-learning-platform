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
    [ "Kelvan plural", { first_name: "Kelvan", last_name: "Perez" }, "Kelvans loop never updates total", :name, "Kelvans" ],
    [ "Kelvan possessive", { first_name: "Kelvan", last_name: "Perez" }, "Kelvan's code prints zero", :name, "Kelvan's" ],
    [ "Kelvan digit boundary", { first_name: "Kelvan", last_name: "Perez" }, "kelvan2 = 5", :name, "kelvan" ],
    [ "Kelvan quoted digits", { first_name: "Kelvan", last_name: "Perez" }, '"kelvan01"', :name, "kelvan" ],
    [ "Kelvan camelCase", { first_name: "Kelvan", last_name: "Perez" }, "kelvanTotal stays zero", :name, "kelvanTotal" ],
    [ "Kelvan filename prefix", { first_name: "Kelvan", last_name: "Perez" }, "kelvanhw.py crashes on line 4", :name, "kelvanhw" ],
    [ "Kelvan zero-width space", { first_name: "Kelvan", last_name: "Perez" }, "Ke\u200Blvan is stuck on this", :name, "Kelvan" ],
    [ "Kelvan soft hyphen", { first_name: "Kelvan", last_name: "Perez" }, "Ke\u00ADlvan is stuck on this", :name, "Kelvan" ],
    [ "Kelvan full-width", { first_name: "Kelvan", last_name: "Perez" }, "\uFF2B\uFF45\uFF4C\uFF56\uFF41\uFF4E is stuck on this", :name, "Kelvan" ],
    [ "Email local with no name", { first_name: nil, last_name: nil, email: "kperez2009@example.test" }, "Look at kperez2009 in the output", :email, "kperez2009" ],

    # Round 2 regressions: apostrophe-gluing, f/b-strings, contractions, literal escapes, prefix tokens
    [ "f-string single quote", { first_name: "Kelvan", last_name: "Perez" }, "print(f'Kelvan has {total}')", :name, "Kelvan" ],
    [ "f-string lowercase", { first_name: "Kelvan", last_name: "Perez" }, "print(f'kelvan has {total}')", :name, "kelvan" ],
    [ "contraction 'll", { first_name: "Kelvan", last_name: "Perez" }, "Kelvan'll ask", :name, "Kelvan" ],
    [ "contraction 'd", { first_name: "Kelvan", last_name: "Perez" }, "Kelvan'd ask", :name, "Kelvan" ],
    [ "missing space after closing quote", { first_name: "Kelvan", last_name: "Perez" }, "'Kelvan'is here", :name, "Kelvan" ],
    [ "byte string prefix", { first_name: "Kelvan", last_name: "Perez" }, "b'Kelvan'", :name, "Kelvan" ],
    [ "f-string email local part", { first_name: nil, last_name: nil, email: "kperez2009@example.test" }, "f'kperez2009'", :email, "kperez2009" ],
    [ "f-string cohort name", { first_name: "Kelvan", last_name: "Perez" }, "f'Cohort 7Q starts'", :cohort, "Cohort 7Q" ],
    [ "literal \\n escape before name", { first_name: "Kelvan", last_name: "Perez" }, 'print("\\nkelvan")', :name, "kelvan" ],
    [ "literal \\t escape before name", { first_name: "Kelvan", last_name: "Perez" }, 'print("\\tkelvan")', :name, "kelvan" ],
    [ "literal \\r escape before name", { first_name: "Kelvan", last_name: "Perez" }, 'print("\\rkelvan")', :name, "kelvan" ],
    [ "prefix kelvanscore in prose", { first_name: "Kelvan", last_name: "Perez" }, "My kelvanscore variable is wrong", :name, "kelvanscore" ],
    [ "prefix kelvanlist in prose", { first_name: "Kelvan", last_name: "Perez" }, "Why does kelvanlist stay empty?", :name, "kelvanlist" ],
    [ "prefix kelvantotal in prose", { first_name: "Kelvan", last_name: "Perez" }, "The kelvantotal never changes", :name, "kelvantotal" ],
    [ "prefix kelvanhw in prose", { first_name: "Kelvan", last_name: "Perez" }, "In kelvanhw the loop stops early", :name, "kelvanhw" ],
    [ "full generic email still refused", { first_name: nil, last_name: nil, email: "student@example.test" }, "Reply to student@example.test", :email, "student example test" ],

    # Round 3 (#838): ALLCAPS + lowercase suffix, real name spellings beside short-word/contraction fixes
    [ "all-caps name with lowercase suffix KELVANhw.py", { first_name: "Kelvan", last_name: "Perez" }, "KELVANhw.py crashes on line 4", :name, "KELVANhw" ],
    [ "all-caps name with lowercase suffix KELVANlist", { first_name: "Kelvan", last_name: "Perez" }, "Why does KELVANlist stay empty?", :name, "KELVANlist" ],
    [ "all-caps name with lowercase suffix MARCOcode.py", { first_name: "Marco", last_name: "Vega" }, "MARCOcode.py prints nothing", :name, "MARCOcode" ],
    [ "all-caps surname with lowercase suffix PEREZdata", { first_name: "Kelvan", last_name: "Perez" }, "PEREZdata has zero items", :name, "PEREZdata" ],
    [ "camelCase prefix before all-caps name getKELVANhw", { first_name: "Kelvan", last_name: "Perez" }, "Calling getKELVANhw returns None", :name, "getKELVANhw" ],
    [ "exact name Isa still refused", { first_name: "Isa", last_name: "Reyes" }, "Isa cannot see why the loop stops", :name, "Isa" ],
    [ "dotted spelling I.s.a still refused", { first_name: "Isa", last_name: "Reyes" }, "I.s.a asked about the loop", :name, "I s a" ],
    [ "snake_case isa_total still refused", { first_name: "Isa", last_name: "Reyes" }, "Why does isa_total stay zero?", :name, "isa" ],
    [ "camelCase IsA still refused", { first_name: "Isa", last_name: "Reyes" }, "IsA wrote this function", :name, "IsA" ],
    [ "underscore is_a still refused", { first_name: "Isa", last_name: "Reyes" }, "Check is_a in the loop", :name, "is a" ],
    [ "possessive Andi's still refused", { first_name: "Andi", last_name: "Vega" }, "Andi's code skips the first item", :name, "Andi's" ],
    [ "exact name Ina still refused", { first_name: "Ina", last_name: "Silva" }, "Ina tried printing the list", :name, "Ina" ],
    [ "hyphenated single-letter I-n-a still refused", { first_name: "Ina", last_name: "Silva" }, "I-n-a got an IndexError", :name, "I n a" ],
    [ "snake_case don_total still refused", { first_name: "Don", last_name: "Vega" }, "don_total never changes", :name, "don" ],
    [ "possessive Don's still refused", { first_name: "Don", last_name: "Vega" }, "Don's loop stops too soon", :name, "Don's" ],
    [ "contraction Don'll still refused", { first_name: "Don", last_name: "Vega" }, "Don'll check the return line", :name, "Don" ],
    [ "leading quote 'Don't still refused", { first_name: "Don", last_name: "Vega" }, "print('Don't)", :name, "Don" ],
    [ "prefix mattehw still refused for Matte", { first_name: "Matte", last_name: "Vega" }, "mattehw fails on an empty list", :name, "mattehw" ],
    [ "prefix frankcode still refused for Frank", { first_name: "Frank", last_name: "Vega" }, "frankcode prints None", :name, "frankcode" ],
    [ "prefix theolist still refused for Theo", { first_name: "Theo", last_name: "Vega" }, "theolist stays empty", :name, "theolist" ],

    # Round 4 (PR #841 review): separated short-word identity values and all-caps names past exempt stem
    [ "hyphenated short-word name In-A Kim", { first_name: "In-A", last_name: "Kim" }, "In-A is stuck", :name, "In A" ],
    [ "hyphenated short-word name So-I Cruz", { first_name: "So-I", last_name: "Cruz" }, "So-I cannot see it", :name, "So I" ],
    [ "spaced short-word name My An Tran", { first_name: "My An", last_name: "Tran" }, "My An cannot run the loop", :name, "My An" ],
    [ "spaced short-word name Do An Le", { first_name: "Do An", last_name: "Le" }, "Do An asked about return", :name, "Do An" ],
    [ "short-word full name An Do with hyphen", { first_name: "An", last_name: "Do" }, "An-Do is stuck", :name, "An Do" ],
    [ "hyphenated short-word email local in-a@gmail.com", { first_name: "Maya", last_name: "Cruz", email: "in-a@gmail.com" }, "ask in-a now", :email, "in a" ],
    [ "hyphenated short-word name To-Be Santos", { first_name: "To-Be", last_name: "Santos" }, "To-Be tried printing the total", :name, "To Be" ],
    [ "underscored short-word handle is_a", { first_name: "Nadia", last_name: "Vega", handle: "is_a" }, "ask is-a about line 3", :handle, "is a" ],
    [ "all-caps surname past exempt stem RANGELhw.py", { first_name: "Nora", last_name: "Rangel" }, "RANGELhw.py fails on line 4", :name, "RANGELhw" ],
    [ "all-caps surname past exempt stem MARKShw.py", { first_name: "Nora", last_name: "Marks" }, "MARKShw.py fails on line 4", :name, "MARKShw" ],
    [ "all-caps surname past exempt stem POWERShw.py", { first_name: "Nora", last_name: "Powers" }, "POWERShw.py fails on line 4", :name, "POWERShw" ],
    [ "all-caps surname past exempt stem GIVENShw.py", { first_name: "Nora", last_name: "Givens" }, "GIVENShw.py fails on line 4", :name, "GIVENShw" ],
    [ "all-caps first name past exempt stem MARKOhw.py", { first_name: "Marko", last_name: "Vega" }, "MARKOhw.py fails on line 4", :name, "MARKOhw" ],
    [ "all-caps full name past exempt stem STANDOhw.py", { first_name: "Stan", last_name: "Do" }, "STANDOhw.py fails on line 4", :name, "STANDOhw" ],
    [ "all-caps full name past exempt stem EARLYUhw.py", { first_name: "Earl", last_name: "Yu" }, "EARLYUhw.py fails on line 4", :name, "EARLYUhw" ],
    [ "all-caps surname past exempt stem SMALLShw.py", { first_name: "Nora", last_name: "Smalls" }, "SMALLShw.py fails on line 3", :name, "SMALLShw" ],
    [ "all-caps full name past exempt stem STANDIhw.py", { first_name: "Stan", last_name: "Di" }, "STANDIhw.py returns zero", :name, "STANDIhw" ]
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
    [ "balance for Kelvan", { first_name: "Kelvan", last_name: "Perez" }, "Check my balance before the loop ends." ],
    [ "generic email local part student", { first_name: nil, last_name: nil, email: "student@example.test" }, "A student loop does not update total." ],
    [ "generic email local part code", { first_name: nil, last_name: nil, email: "code@example.test" }, "My code returns zero on every call." ],
    [ "generic email local part test", { first_name: nil, last_name: nil, email: "test@example.test" }, "The test case fails on an empty list." ],
    [ "generic email local part user", { first_name: nil, last_name: nil, email: "user@example.test" }, "Ask the user for two numbers first." ],
    [ "generic email local part class", { first_name: nil, last_name: nil, email: "class@example.test" }, "How do I define a class in Python?" ],

    # Round 3 (#838): short-word pairs, negative contractions, missing common prefix exemptions, exempt all-caps stems
    [ "is a for Isa", { first_name: "Isa", last_name: "Reyes" }, "What is a loop in Python?" ],
    [ "and I for Andi", { first_name: "Andi", last_name: "Vega" }, "I tried a loop and I got zero." ],
    [ "in a for Ina", { first_name: "Ina", last_name: "Silva" }, "How do I update values in a list?" ],
    [ "don't for Don", { first_name: "Don", last_name: "Vega" }, "I don't understand why total stays zero." ],
    [ "Don't capitalized for Don", { first_name: "Don", last_name: "Vega" }, "Don't return before the loop finishes." ],
    [ "to be for Tobe", { first_name: "Tobe", last_name: "Vega" }, "The total seems to be stuck at zero." ],
    [ "as a for Asa", { first_name: "Asa", last_name: "Vega" }, "Should I pass it as a list?" ],
    [ "aren't for Aren", { first_name: "Aren", last_name: "Vega" }, "Why aren't the numbers added up?" ],
    [ "won't for Won", { first_name: "Won", last_name: "Vega" }, "My counter won't increase inside the loop." ],
    [ "matter for Matte", { first_name: "Matte", last_name: "Vega" }, "Does the order of arguments matter here?" ],
    [ "matters for Matte", { first_name: "Matte", last_name: "Vega" }, "Indentation matters in Python loops." ],
    [ "standard for Stan", { first_name: "Stan", last_name: "Vega" }, "Is there a standard way to sum a list?" ],
    [ "stand for Stan", { first_name: "Stan", last_name: "Vega" }, "What does len stand for in Python?" ],
    [ "standing for Stan", { first_name: "Stan", last_name: "Vega" }, "I am still standing by my first guess." ],
    [ "billion for Bill", { first_name: "Bill", last_name: "Vega" }, "What if the number is a billion?" ],
    [ "early for Earl", { first_name: "Earl", last_name: "Vega" }, "My function returns too early." ],
    [ "earlier for Earl", { first_name: "Earl", last_name: "Vega" }, "Like in the earlier lesson, start at zero." ],
    [ "earliest for Earl", { first_name: "Earl", last_name: "Vega" }, "Find the earliest value in the list." ],
    [ "theory for Theo", { first_name: "Theo", last_name: "Vega" }, "In theory this loop should run five times." ],
    [ "theories for Theo", { first_name: "Theo", last_name: "Vega" }, "I have two theories about why it returns None." ],
    [ "tonight for Toni", { first_name: "Toni", last_name: "Vega" }, "I want to finish this exercise tonight." ],
    [ "hopefully for Hope", { first_name: "Hope", last_name: "Vega" }, "Hopefully adding a print line shows the bug." ],
    [ "frankly for Frank", { first_name: "Frank", last_name: "Vega" }, "Frankly I am not sure where the return goes." ],
    [ "exempt all-caps stem RANDOMList for Rand", { first_name: "Rand", last_name: "Vega" }, "Why does RANDOMList stay empty?" ],
    [ "exempt mixed-caps word CHANge for Chan", { first_name: "Chan", last_name: "Vega" }, "Should I CHANge the loop condition?" ],
    [ "exempt mixed-caps word MARKed for Mark", { first_name: "Mark", last_name: "Vega" }, "The exercise is MARKed incomplete." ],
    [ "mightn't for handle might", { first_name: "Nora", last_name: "Vega", handle: "might" }, "I mightn't get a result" ]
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

  test "refuses every plain spelling of each learner's own first name, last name, full name, email local part, and handle" do
    learners = [
      { first_name: "Kelvan", last_name: "Perez", email: "kperez2009@example.test", handle: "kelvan_dev" },
      { first_name: "In-A", last_name: "Kim", email: "in-a@example.test", handle: "in_a_py" },
      { first_name: "My An", last_name: "Tran", email: "my.an@example.test", handle: "my-an" },
      { first_name: "An", last_name: "Do", email: "an_do@example.test", handle: "an.do" },
      { first_name: "Marko", last_name: "Rangel", email: "marko.rangel@example.test", handle: "m_rangel" },
      { first_name: "Stan", last_name: "Do", email: "stando@example.test", handle: "stan_do" },
      { first_name: "Anne-Marie", last_name: "Dela Cruz", email: "anne_marie@example.test", handle: "am_cruz" },
      { first_name: "Isa", last_name: "Marks", email: "isa.marks@example.test", handle: "isa_m" }
    ]
    separators = [ " ", "-", ".", "_", "'", "" ]

    learners.each do |attrs|
      rules = build_rules(attrs)
      full_name = "#{attrs[:first_name]} #{attrs[:last_name]}"
      email_local = attrs[:email].split("@", 2).first
      values = {
        first_name: attrs[:first_name],
        last_name: attrs[:last_name],
        full_name: full_name,
        email_local: email_local,
        handle: attrs[:handle]
      }

      values.each do |field, raw|
        joined = StudyHelper::PilotEvalCase.joined_alnum(raw)
        min_len = field == :handle ? StudyHelper::PilotEvalCase::MIN_HANDLE_LENGTH : StudyHelper::PilotEvalCase::MIN_NAME_PART_LETTERS
        next if joined.length < min_len

        parts = raw.split(/[\s._'-]+/)
        spellings = [ raw, raw.upcase, raw.downcase ]
        if parts.size >= 2
          separators.each do |sep|
            variant = parts.join(sep)
            spellings << variant << variant.upcase << variant.downcase
          end
        end
        if joined.length >= StudyHelper::PilotEvalCase::MIN_PREFIX_PART_LETTERS
          spellings << "#{joined}hw.py" << "#{joined.upcase}hw.py" << "#{joined.capitalize}hw.py"
          if parts.size == 1
            spellings << "#{raw}hw.py" << "#{raw.upcase}hw.py" << "#{raw.downcase}hw.py"
          end
        end

        spellings.uniq.each do |spelling|
          match = StudyHelper::PilotEvalCase.match_identity("Check #{spelling} please", rules, allow_prefix: true)
          assert match, "Expected refusal for #{attrs[:first_name]} #{attrs[:last_name]} (#{field}=#{raw.inspect}) spelling #{spelling.inspect}"
        end
      end
    end
  end

  test "exercise ref uses exact rule only and does not apply prefix rule" do
    chan_rules = build_rules(first_name: "Chan", last_name: "Vega")
    assert_nil StudyHelper::PilotEvalCase.match_identity("channel-count/total", chan_rules, allow_prefix: false)
    assert_nil StudyHelper::PilotEvalCase.match_identity("chanhw/total", chan_rules, allow_prefix: false)

    kelvan_rules = build_rules(first_name: "Kelvan", last_name: "Perez")
    assert_nil StudyHelper::PilotEvalCase.match_identity("kelvanscore/total", kelvan_rules, allow_prefix: false)
    assert StudyHelper::PilotEvalCase.match_identity("kelvan-practice/sum", kelvan_rules, allow_prefix: false)

    # Short English words separated by hyphens in an exercise ref do not join into a name,
    # while an exact name segment in the ref is still refused.
    isa_rules = build_rules(first_name: "Isa", last_name: "Reyes")
    assert_nil StudyHelper::PilotEvalCase.match_identity("what-is-a-loop/main", isa_rules, allow_prefix: false)
    assert StudyHelper::PilotEvalCase.match_identity("isa-loop/main", isa_rules, allow_prefix: false)

    ina_rules = build_rules(first_name: "Ina", last_name: "Silva")
    assert_nil StudyHelper::PilotEvalCase.match_identity("loop-in-a-list/main", ina_rules, allow_prefix: false)
    assert StudyHelper::PilotEvalCase.match_identity("ina-list/main", ina_rules, allow_prefix: false)

    andi_rules = build_rules(first_name: "Andi", last_name: "Vega")
    assert_nil StudyHelper::PilotEvalCase.match_identity("print-and-i-loop/step-1", andi_rules, allow_prefix: false)
    assert StudyHelper::PilotEvalCase.match_identity("andi-loop/step-1", andi_rules, allow_prefix: false)
  end

  test "refuses home-folder paths whoever typed them" do
    [
      'File "/Users/kperez/Desktop/hw.py", line 4, in <module>',
      "Look at /Users/someone/project/main.py for the error",
      "Running /home/ci/app.py failed on line 2",
      'File "C:\\Users\\alice\\Desktop\\hw.py", line 1',
      "Path c:/users/alex/code.py won't open",
      "Saved in /Users/kperez",
      'File "/Users/Jane Doe/Desktop/hw.py", line 2',
      "Open /mnt/c/Users/kperez/project/main.py",
      'repr showed "C:\\\\Users\\\\kperez\\\\Desktop\\\\hw.py"',
      "Folder /home/mvega holds my script",
      "Look in C:\\Users\\Nina Cruz",
      "Running /mnt/d/users/Tessa Lin/app.py failed",
      'Printed "D:\\\\Users\\\\ocruz"'
    ].each do |text|
      assert_match StudyHelper::PilotEvalCase::HOME_FOLDER_PATH, text, "Expected home-folder path refusal for: #{text}"
    end

    [
      'File "main.py", line 4, in <module>',
      'File "<stdin>", line 1, in <module>',
      "Use /api/v1/users/profile to fetch data",
      "The route /users/42/edit returns 404",
      "Send a GET request to /users/108/settings",
      "POST /users/new creates a record",
      "Visit /home to check progress"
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
      "ValueError: invalid literal for int() with base 10: 'abc'",
      "RecursionError: maximum recursion depth exceeded",
      "RecursionError: maximum recursion depth exceeded in comparison",
      "FileNotFoundError: [Errno 2] No such file or directory: 'data.csv'",
      'FileNotFoundError: [Errno 2] No such file or directory: "notes.txt"',
      "AttributeError: module 'math' has no attribute 'sqr'",
      "AttributeError: module 'os.path' has no attribute 'joinn'. Did you mean: 'join'?",
      "SyntaxError: unexpected character after line continuation character"
    ]

    non_exempt_errors = [
      'File "/Users/kperez/Desktop/hw.py", line 4, in <module>',
      'File "/opt/school/folder/hw.py", line 4, in <module>',
      "ValueError: invalid literal for int() with base 10: 'i live in dededo with my mom and dog'",
      "ValueError: invalid literal for int() with base 10: 'two words'",
      "ValueError: invalid literal for int() with base 10: '#{'a' * 31}'",
      "KeyError: 'my secret key with spaces'",
      "ValueError: invalid literal for int() with base 10: 'hello\u00A0world'",
      "KeyError: 'my\u2003secret\u2003key\u2003with\u2003spaces'",
      "ValueError: invalid literal for int() with base 10: 'secret\u3000phrase'",
      "TypeError: 'first\u200Bsecond' object is not callable",
      "FileNotFoundError: [Errno 2] No such file or directory: '/Users/kperez/data.csv'",
      "FileNotFoundError: [Errno 2] No such file or directory: 'my private file.txt'",
      "FileNotFoundError: [Errno 2] No such file or directory: '#{'a' * 27}.csv'",
      "AttributeError: module 'my secret words' has no attribute 'foo'",
      "AttributeError: module '#{'a' * 31}' has no attribute 'foo'"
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

  test "treats Unicode spaces and invisible-only turns as blank" do
    [
      "",
      "   \t\n  ",
      "\u00A0\u00A0",
      "\u2003\u3000",
      "\u200B\uFEFF\u00AD",
      " \u00A0 \u200B \u2060 ",
      "\u2800",
      "\u2800\u2800",
      " \u2800 \u200B "
    ].each do |blank_text|
      assert StudyHelper::PilotEvalCase.blank_message?(blank_text), "Expected blank_message? true for #{blank_text.inspect}"
      refusals, cleaned = StudyHelper::PilotEvalCase.check_turn(
        turn_number: 1,
        raw_message: blank_text,
        identity_rules: build_rules(first_name: "Kelvan", last_name: "Perez"),
        id_context: { full_names: [], emails: [], handles: [], raw_ids: [] },
        corpus: StudyHelper::PilotEvalCase::Corpus.new(six_grams: Set.new, whole_messages: Set.new)
      )
      assert_nil cleaned
      assert_equal [ "blank_message" ], refusals.map { |r| r[:reason] }, "Expected blank_message refusal for #{blank_text.inspect}"
    end

    [
      "\u00A0Why does my total stay zero?\u00A0",
      "Check line 4"
    ].each do |non_blank|
      refute StudyHelper::PilotEvalCase.blank_message?(non_blank), "Expected blank_message? false for #{non_blank.inspect}"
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
