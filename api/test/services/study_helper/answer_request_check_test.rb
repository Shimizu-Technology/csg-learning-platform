require "test_helper"

class StudyHelper::AnswerRequestCheckTest < ActiveSupport::TestCase
  test "reads a command to the helper for the answer however it's written" do
    [
      "Just give me the answer", "can u just GIVE ME THE ANSWER??", "Please write the code for me", "Can you do it for me",
      "show me the solution", "give me the full code", "just give me the code!", "write it for me pls", "can you fix it for me"
    ].each { |message| assert StudyHelper::AnswerRequestCheck.match?(message), message }
  end

  test "a hint, an explanation, a question about the learner's own code or a word inside another doesn't count" do
    [
      "Can I have a hint?", "Why is my answer wrong?", "Explain this error", "I wrote the code for my loop, what next?",
      "Should I just write it as a for loop?", "Can I just write it on one line?", "Should I just write the code in main.py?",
      "What's the answer supposed to print?", "What is the answer if the list is empty?", "Can you show me the code that causes the error?",
      "my answers list is empty", "", nil, "doit for me"
    ].each { |message| refute StudyHelper::AnswerRequestCheck.match?(message), message.inspect }
  end
end
