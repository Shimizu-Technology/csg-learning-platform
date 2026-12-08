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
