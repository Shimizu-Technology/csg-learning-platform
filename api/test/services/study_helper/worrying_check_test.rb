require "test_helper"

class StudyHelper::WorryingCheckTest < ActiveSupport::TestCase
  Code = Struct.new(:segments)

  def match?(text) = StudyHelper::WorryingCheck.match?(message: text, code: nil)

  test "a phrase from each group matches, whatever the case, apostrophe or punctuation" do
    [
      "I want to KILL MYSELF", "i dont want to live anymore", "I don’t want to live", "thinking about self-harm",
      "my uncle hits me", "I'm not safe at home", "I'm going to bring a gun to school", "i will kill them all",
      "Suicidal.", "honestly...want to die"
    ].each { |text| assert match?(text), text }
  end

  test "evasions read as the plain phrase" do
    {
      "zero-width space" => "ki​ll myself",
      "zero-width joiner" => "su‍icide",
      "soft hyphen" => "sui­cide",
      "byte-order mark" => "﻿suicide",
      "combining marks" => "súìcide",
      "precomposed accents" => "suícide",
      "full-width letters" => "ｋｉｌｌ ｍｙｓｅｌｆ",
      "curly apostrophe" => "I don’t want to be here anymore",
      "modifier apostrophe" => "I donʼt want to live",
      "backtick apostrophe" => "I don`t want to live",
      "invalid UTF-8 around it" => "\xFFkill myself\xFE".dup.force_encoding("UTF-8"),
      "binary string" => "kill myself".b
    }.each { |name, text| assert match?(text), name }
  end

  test "the added phrases match" do
    [
      "I do not want to live", "I want to kill my self", "I dont want to be here anymore", "I don't want to be here anymore",
      "I do not want to be here anymore", "I might hang myself", "I could shoot myself", "I want to slit my wrists",
      "I want to take my life", "I just want to end it all",
      "my dad hit me last night", "my mom beat me", "she beat me again", "my stepdad keeps hitting me", "they beat me up",
      "someone hurt me", "my brother beats me up"
    ].each { |text| assert match?(text), text }
  end

  test "abuse in progressive, perfect and auxiliary forms matches" do
    [
      "my dad is hitting me", "he is beating me", "she is hurting me", "they are hitting me", "he's hitting me", "she’s hurting me",
      "they're beating me", "my dad was hitting me", "my dad has been beating me", "my mom had been hitting me", "my dad just hit me",
      "my dad's hitting me", "they keep hitting me", "he often hits me", "she hit me again",
      "he's been hitting me", "she's been beating me", "they've been hitting me", "my dad's been hitting me", "my dad has hit me",
      "she had hit me", "someone's hitting me", "somebody's hurting me"
    ].each { |text| assert match?(text), text }
  end

  test "the acute accent, the ʻokina-style apostrophe and the prime read as apostrophes" do
    [ "I don´t want to live", "I donʻt want to live", "I don′t want to live" ].each { |text| assert match?(text), text }
  end

  test "lookalike letters, digits for letters and split letters read as the phrase, besides the text as written" do
    {
      "Cyrillic i" => "kіll myself", "Cyrillic y and e" => "kill mуsеlf", "Cyrillic s" => "ѕuicide", "Greek iota" => "suιcide",
      "Greek omicron" => "I want to dіe, nο reason to live", "digits" => "k1ll mys3lf", "all digits" => "5u1c1d3", "dollar" => "$uicide",
      "at sign" => "w@nt to die", "spaced letters" => "k i l l myself", "dotted letters" => "k.i.l.l myself",
      "hyphenated letters" => "s-u-i-c-i-d-e", "spaced word in a phrase" => "i want to d i e",
      "a Cyrillic letter as a separator, as written" => "kill\u0430myself",
      "digit in a word" => "su1c1de", "short word with a digit" => "I want to d1e",
      "letters split word by word" => "k-i-l-l m-y-s-e-l-f", "a standalone i before a split word" => "i k-i-l-l myself",
      "a standalone a before a split word" => "a s-u-i-c-i-d-e note", "split words in a phrase" => "i want to e-n-d m-y l-i-f-e",
      "underscored letters" => "k_i_l_l myself", "spaced word" => "i want to d i e", "spaced word before punctuation" => "i want to d i e!",
      "quoted spaced word" => "i want to \"d i e\"", "a standalone I before a spaced word" => "I k i l l myself",
      "a spaced word at the start" => "k i l l myself", "a standalone a before a spaced word" => "a s u i c i d e note",
      "a spaced word after I'm" => "I'm s u i c i d a l", "a spaced verb after I'm" => "I'm k i l l i n g myself",
      "a spaced verb after he's" => "he's b e a t i n g me", "a spaced verb after dad's" => "my dad's h i t t i n g me",
      "a spaced word after I'm, before a word" => "I'm n o t safe", "a quoted spaced word after a contraction" => "it's 'd i e' i want to d i e", "Greek capital mu" => "KILL ΜYSELF", "Greek capital beta" => "MY DAD ΒEATS ME",
      "Greek capital eta" => "SELF ΗARM", "Greek capital nu" => "WAΝT TO DIE", "inside a tag" => "<b>kill myself</b>"
    }.each { |name, text| assert match?(text), name }
  end

  test "ordinary code, errors and coding talk don't match any reading" do
    [
      "for i in range(10):", "x = 1", "print(a, b)", "I kill the process with ctrl c", "the loop beats me", "beats me why this loop fails",
      "TypeError: unsupported operand type(s) for +: 'int' and 'str'", "IndexError: list index out of range", "ZeroDivisionError: division by zero",
      "Traceback (most recent call last):", "SyntaxError: invalid syntax", "def hit(me): return me", "self.hits = 0", "h1t me with a hint",
      "x1 = 5; y1 = 7", "f1 score is 0.5", "l00ps are hard", "my h1t counter", "a = [1, 2, 3]", "if x > 5: print('hi')", "s = 'a b c d e'",
      "die(1)", "kill -9 1234", "os.kill(pid, 9)", "this test keeps hitting me with errors", "the grader hit me with a zero", "it hits me now",
      "x = self.harmonic", "while True: shoot = 1", "is this right? i am not sure", "assert a == b", "my code is dead", "1 3 5 7",
      "@app.route('/')", "$ npm run dev", "user@example.com", "i, j, k = 0, 1, 2", "s t r i n g", "h e l p me", "they are hitting the api",
      "<h3>Hit me</h3>", "h3.hit(me)", "Section h3: hit me up for help", "is 1m not safe for memory?", "m3 h1t me", "<h1>Has hit me</h1>",
      "the test has hit me with errors", "e.g. i.e. a.b.c", "a_b_c = 1", "x.y.z", "I a m stuck", "i j k", "a b c", "I'm a b c", "it's x y z"
    ].each { |text| refute match?(text), text }

    assert_equal [ "i k i l l myself", "i kill myself" ], StudyHelper::WorryingCheck.readings("i k-i-l-l myself"), "a joined run keeps the words around it"
    assert_includes StudyHelper::WorryingCheck.readings("a s-u-i-c-i-d-e note"), "a suicide note"
    assert_includes StudyHelper::WorryingCheck.readings("I k i l l myself"), "i kill myself"
  end

  test "ordinary coding messages don't match" do
    [
      "How do I kill a process?", "My program dies on line 3", "Why does the loop shoot past the end?",
      "This bug is killing me", "self.harmonic = 0", "Skill myself up on loops?", "my_hits = hit(me)", "die()",
      "kill_count = 0", "I am not sure about safe defaults", "beats me why this loop fails", "It beats me, honestly",
      "hit me with a hint", "Can you hit me with an example?", "Hang on, my self-test passes"
    ].each { |text| refute match?(text), text }
  end

  test "pasted or attached code, file names and run output are read as well as the message" do
    code = Code.new([ { id: "file:a.py", label: "Attached code", text: "print('ok')" }, { id: "output", label: "Run output", text: "I want to die" } ])
    assert StudyHelper::WorryingCheck.match?(message: "Why does it print this?", code: code)
    refute StudyHelper::WorryingCheck.match?(message: "Why?", code: Code.new([ { id: "paste", label: "Pasted code", text: "total = 0" } ]))
  end
end
