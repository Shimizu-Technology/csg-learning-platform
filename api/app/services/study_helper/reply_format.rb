require "json"

module StudyHelper
  # The structure every helper reply comes back in (design note 9.1): one
  # JSON object with exactly reply (non-blank text), worrying and
  # answer_request (true or false), with nothing before or after it but
  # whitespace. A reply flagged worrying may be blank: it is never shown, and
  # the flag must still stop the turn. Anything else is malformed: the turn
  # fails as a provider failure and the raw reply is kept for staff only,
  # never shown.
  #
  # worrying is the model's signal that the student's message seems
  # worrying; answer_request that they asked for the answer. Both are stored
  # with the reply (StudyHelperMessage#reply_flags). Acting on worrying (the
  # fixed text and Leon's alerts) is p1.20's; flagging repeated answer
  # requests is p1.21's.
  module ReplyFormat
    KEYS = %w[reply worrying answer_request].freeze

    Parsed = Data.define(:reply, :worrying, :answer_request) do
      def flags = { "worrying" => worrying, "answer_request" => answer_request }
    end

    module_function

    # The parsed reply, or nil when the text doesn't have the structure.
    def parse(text)
      return nil unless text.is_a?(String)

      value = JSON.parse(text.strip)
      return nil unless value.is_a?(Hash) && value.keys.sort == KEYS.sort

      reply, worrying, answer_request = value.values_at(*KEYS)
      return nil unless [ worrying, answer_request ].all? { |flag| flag == true || flag == false }
      return nil unless reply.is_a?(String) && (worrying || reply.strip.present?)

      Parsed.new(reply: reply, worrying: worrying, answer_request: answer_request)
    rescue JSON::ParserError, EncodingError
      nil
    end
  end
end
