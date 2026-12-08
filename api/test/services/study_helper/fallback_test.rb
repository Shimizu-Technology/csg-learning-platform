require "test_helper"

# The fallback is served without the reply check, so what guards it is that
# it can only ever be one of the fixed texts.
class StudyHelper::FallbackTest < ActiveSupport::TestCase
  test "every step's fallback is one of the frozen fixed texts, chosen by the step alone" do
    texts = StudyHelper::Fallback::TEXTS
    assert texts.frozen?
    assert_equal (StudyHelper::Ladder::ASK..StudyHelper::Ladder::HAND_OFF).to_a, texts.keys
    texts.each do |step, text|
      assert text.frozen?, "step #{step}"
      assert_same text, StudyHelper::Fallback.text(step), "step #{step} serves the constant itself"
      assert_includes text, "Ask for help", "step #{step} offers the support option"
      refute_match(/```|`/, text, "step #{step} shows no code")
    end
    assert_equal [ %i[req step] ], StudyHelper::Fallback.method(:text).parameters, "nothing but the step goes in"
    assert_same texts.fetch(StudyHelper::Ladder::HAND_OFF), StudyHelper::Fallback.text(9)
    assert_same texts.fetch(StudyHelper::Ladder::ASK), StudyHelper::Fallback.text(-1)
  end
end
