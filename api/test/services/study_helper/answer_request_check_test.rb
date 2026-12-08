require "test_helper"

class StudyHelper::AnswerRequestCheckTest < ActiveSupport::TestCase
  test "reads a request for the answer however it's written" do
    [
      "Just give me the answer", "can u just GIVE ME THE ANSWER??", "What's the answer?", "what’s the answer", "whats the answer",
      "Please write the code for me", "Can you do it for me", "show me the solution", "give me the full code"
    ].each { |message| assert StudyHelper::AnswerRequestCheck.match?(message), message }
  end

  test "a hint, an explanation or a word inside another doesn't count" do
    [
      "Can I have a hint?", "Why is my answer wrong?", "Explain this error", "I wrote the code for my loop, what next?",
      "my answers list is empty", "", nil, "doit for me"
    ].each { |message| refute StudyHelper::AnswerRequestCheck.match?(message), message.inspect }
  end
end
