require "digest"

module StudyHelper
  # The hint ladder, owned by the server (spec "The hint ladder"; design note
  # 10). The server decides each message's step from the thread and the
  # learner's counter as read; the model is told the step and nothing it
  # writes can move it.
  #
  # - A new thread replies at step 0, error or not: its first message never
  #   moves the ladder.
  # - A later message bringing an error the helper hasn't read yet for this
  #   learner and exercise is an error turn: it stays on the thread's step.
  #   What the student writes ("explain this error") never makes one.
  # - Every other later message is an ask and moves one step, up to the
  #   hand-off (step 4). Step 3, the tiny example, is skipped once the
  #   learner's example budget on the exercise is used up, and an error turn
  #   held on step 3 with no examples left moves to the hand-off.
  #
  # The step is written only when the turn commits (TurnRecorder), so a
  # failed turn doesn't move it.
  module Ladder
    ASK = 0
    SMALL_HINT = 1
    BIGGER_HINT = 2
    EXAMPLE = 3
    HAND_OFF = 4
    NAMES = { ASK => "ask", SMALL_HINT => "small_hint", BIGGER_HINT => "bigger_hint", EXAMPLE => "tiny_example", HAND_OFF => "hand_off" }.freeze

    # step: the reply's step. error_turn: the message brought an error not
    # read before. error_digest: the digest of the message's error, read or
    # not (nil when it brought none). examples_left: the budget as read.
    Decision = Data.define(:step, :error_turn, :error_digest, :examples_left)

    # An exception line: a name ending in Error, Exception, Warning, Exit or
    # Interrupt (or StopIteration), or one of the bare base names Exception,
    # Error and Warning, optionally dotted, then its message.
    ERROR_LINE = /\A(?:[A-Za-z_]\w*\.)*(?:[A-Z]\w*(?:Error|Exception|Warning|Exit|Interrupt)|Exception|Error|Warning|StopIteration)(?::.*)?\z/

    module_function

    # thread: the thread the message goes to, as read (nil for a new one).
    # counter: the learner's counter on the exercise, as read (nil if none).
    # card: the code card this message brought (nil when it brought none).
    def decide(thread:, counter:, card:)
      digest = error_digest(card)
      examples_left = counter ? counter.examples_left : StudyHelperExerciseCounter::EXAMPLE_BUDGET
      new_error = !digest.nil? && !Array(counter&.read_error_digests).include?(digest)
      step = if thread.nil? then ASK
      elsif new_error then held_step(thread.ladder_step, examples_left)
      else next_step(thread.ladder_step, examples_left)
      end
      Decision.new(step: step, error_turn: new_error, error_digest: digest, examples_left: examples_left)
    end

    def next_step(step, examples_left)
      held_step([ step + 1, HAND_OFF ].min, examples_left)
    end

    # A step the reply may take: the tiny example only while an example is left.
    def held_step(step, examples_left)
      step == EXAMPLE && !examples_left.positive? ? HAND_OFF : step
    end

    # The digest of the last error line the card brings: the run output of
    # attached code that ended in an error, or an error line in pasted text.
    # Whitespace is collapsed, so the same error read again matches.
    def error_digest(card)
      line = error_line(card)
      line && Digest::SHA256.hexdigest(line)
    end

    def error_line(card)
      return nil unless card

      text = if card["source"] == "paste"
        card.fetch("files").first&.fetch("content")
      elsif card.dig("run", "status") == "error"
        card.dig("run", "output")
      end
      text.to_s.lines.map { |line| line.gsub(/\s+/, " ").strip.delete_prefix("Uncaught ") }.reverse.find { |line| line.match?(ERROR_LINE) }
    end

    # The digests read so far plus this one, keeping the most recent
    # READ_ERRORS_MAX.
    def read_errors(digests, digest)
      return digests if digest.nil? || digests.include?(digest)

      (digests + [ digest ]).last(StudyHelperExerciseCounter::READ_ERRORS_MAX)
    end
  end
end
