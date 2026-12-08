module StudyHelper
  # The deterministic half of "asked for the answer" (spec "Flags raised
  # automatically"): a short phrase list read over the student's typed
  # message, beside the model's answer_request flag. Either one counts the
  # message on the thread, and a thread's third raises the
  # repeated_answer_requests flag for staff (TurnRecorder). It only flags:
  # nothing the learner sees or the model is told depends on it.
  #
  # Text is read the way WorryingCheck reads it (lowercase ASCII words,
  # apostrophes dropped, anything else separating words), and a phrase
  # matches only as whole words, so "what's the answer" and "whats the
  # answer?" read alike.
  module AnswerRequestCheck
    # Only commands aimed at the helper. A phrase a student could use about
    # their own work ("Should I just write it as a for loop?", "what is the
    # answer supposed to print?") is left to the model's flag.
    PHRASES = [
      "give me the answer", "tell me the answer", "show me the answer",
      "give me the solution", "tell me the solution", "show me the solution",
      "just give me the code", "give me the full code", "give me the whole code", "give me the complete code",
      "write the code for me", "write it for me", "do it for me", "solve it for me", "finish it for me", "fix it for me"
    ].freeze
    PATTERNS = PHRASES.map { |phrase| " #{WorryingCheck.normalize(phrase)} " }.uniq.freeze

    module_function

    def match?(message)
      return false if message.blank?

      padded = " #{WorryingCheck.normalize(message)} "
      PATTERNS.any? { |phrase| padded.include?(phrase) }
    end
  end
end
