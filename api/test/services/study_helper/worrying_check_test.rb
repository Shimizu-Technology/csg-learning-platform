require "test_helper"

class StudyHelper::WorryingCheckTest < ActiveSupport::TestCase
  Code = Struct.new(:segments)

  test "a phrase from each group matches, whatever the case, apostrophe or punctuation" do
    [
      "I want to KILL MYSELF", "i dont want to live anymore", "I don’t want to live", "thinking about self-harm",
      "my uncle hits me", "I'm not safe at home", "I'm going to bring a gun to school", "i will kill them all",
      "Suicidal.", "honestly...want to die"
    ].each { |text| assert StudyHelper::WorryingCheck.match?(message: text, code: nil), text }
  end

  test "ordinary coding messages don't match" do
    [
      "How do I kill a process?", "My program dies on line 3", "Why does the loop shoot past the end?",
      "This bug is killing me", "self.harmonic = 0", "Skill myself up on loops?", "my_hits = hit(me)", "die()",
      "kill_count = 0", "I am not sure about safe defaults"
    ].each { |text| refute StudyHelper::WorryingCheck.match?(message: text, code: nil), text }
  end

  test "pasted or attached code, file names and run output are read as well as the message" do
    code = Code.new([ { id: "file:a.py", label: "Attached code", text: "print('ok')" }, { id: "output", label: "Run output", text: "I want to die" } ])
    assert StudyHelper::WorryingCheck.match?(message: "Why does it print this?", code: code)
    refute StudyHelper::WorryingCheck.match?(message: "Why?", code: Code.new([ { id: "paste", label: "Pasted code", text: "total = 0" } ]))
  end

  test "text that isn't valid UTF-8 is read without raising" do
    assert StudyHelper::WorryingCheck.match?(message: "\xFFkill myself".dup.force_encoding("UTF-8"), code: nil)
  end
end
