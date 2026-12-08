module StudyHelper
  # What one turn produced, gathered as TurnService runs and read by
  # TurnFinisher: the terminal status (nil until something ends the turn),
  # the screened student message and code card, the ladder step decided for
  # the reply, the flags the first reply came back with (ReplyFormat), and
  # every model reply only staff may see, in the order the calls returned
  # them (kept). A turn's commit, and its exit path when nothing commits,
  # write the kept replies beside the one student message, so a turn whose
  # first reply was blocked and whose corrective reply ends it another way
  # still writes the student message once.
  class TurnOutcome
    # kind: the message kind (blocked, malformed, suppressed,
    # discarded_late). check_outcome: rule codes and flags, never text.
    Kept = Data.define(:kind, :body, :check_outcome)

    attr_accessor :student_message, :redactions, :code_card, :ladder, :reply_flags
    attr_reader :status, :error_code, :kept

    def initialize
      @redactions = []
      @kept = []
    end

    def end_as(status, error_code: nil)
      @status ||= status
      @error_code ||= error_code&.to_s
      self
    end

    def complete! = end_as("completed")

    def completed? = status == "completed"

    # The turn's messages are already written: by its commit, or by the
    # worrying record (WorryingAlert), which wrote its kept replies too.
    def recorded? = completed? || status == "worrying"

    def keep_staff_only(kind, body, check_outcome: {})
      @kept << Kept.new(kind: kind, body: body, check_outcome: check_outcome)
    end

    def staff_only? = kept.any?
  end
end
