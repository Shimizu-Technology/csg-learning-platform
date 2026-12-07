module StudyHelper
  # What one turn produced, gathered as TurnService runs and read by
  # TurnFinisher: the terminal status (nil until something ends the turn),
  # the screened student message and code card, the ladder step decided for
  # the reply, the flags the model's reply came back with (ReplyFormat), and
  # any model reply only staff may see.
  class TurnOutcome
    attr_accessor :student_message, :redactions, :code_card, :check_outcome, :ladder, :reply_flags
    attr_reader :status, :error_code, :staff_only_kind, :staff_only_body

    def initialize
      @redactions = []
      @check_outcome = {}
    end

    def end_as(status, error_code: nil)
      @status ||= status
      @error_code ||= error_code&.to_s
      self
    end

    def complete! = end_as("completed")

    def completed? = status == "completed"

    def keep_staff_only(kind, body)
      @staff_only_kind = kind
      @staff_only_body = body
    end

    def staff_only? = staff_only_kind.present?
  end
end
