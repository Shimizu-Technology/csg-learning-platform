# A provider client for study helper tests and local browser QA: preflight is
# the shared client's own (with a placeholder key), and the provider's answer
# is scripted at the transport boundary, so nothing leaves the machine. It
# refuses to exist in production.
class StudyHelperScriptedClient
  DEFAULT_REPLY = "What do you expect your loop to print on its first pass? Add a print inside the loop and compare."
  USAGE = { input_tokens: 900, output_tokens: 60, cache_write_tokens: 0, cache_read_tokens: 0 }.freeze

  attr_reader :requests

  # reply: a String, or a callable taking the request arguments and returning
  # a String or an Ai::AnthropicClient::Response. A String is the reply's
  # text, sent back in the reply structure (StudyHelper::ReplyFormat) with
  # both flags false; script raw(text) or structured(text, flags) to send
  # something else.
  def initialize(reply: DEFAULT_REPLY)
    raise "StudyHelperScriptedClient is for tests and local development only" if Ai::AnthropicClient.production_environment?

    @real = Ai::AnthropicClient.new(api_key: "scripted-local-key")
    @reply = reply
    @requests = []
  end

  def preflight_check(**args) = @real.preflight_check(**args)

  def create_message(**args)
    preflight = preflight_check(**args)
    return preflight.response unless preflight.ok?

    @requests << args
    answer = @reply.respond_to?(:call) ? @reply.call(args) : @reply
    answer.is_a?(Ai::AnthropicClient::Response) ? answer : self.class.ok(answer, args)
  end

  def self.ok(text, args = {})
    structured(text, args: args)
  end

  # The reply structure around text, with the given flags.
  def self.structured(text, worrying: false, answer_request: false, args: {})
    raw(JSON.generate(reply: text, worrying: worrying, answer_request: answer_request), args)
  end

  # The provider's text exactly as given, structure or not.
  def self.raw(text, args = {})
    response(status: :ok, content_text: text, usage: USAGE, ambiguous: false, http_status: 200, args: args)
  end

  def self.timeout(args = {})
    response(status: :error, error_code: :timeout, ambiguous: true, args: args)
  end

  def self.provider_error(http_status, args = {})
    response(status: :error, error_code: :provider_error, http_status: http_status, ambiguous: http_status >= 500 || http_status == 408, args: args)
  end

  def self.response(status:, args:, ambiguous:, error_code: nil, http_status: nil, content_text: nil, usage: nil)
    Ai::AnthropicClient::Response.new(
      status: status, error_code: error_code, http_status: http_status,
      provider_request_id: status == :ok ? "req_scripted_#{SecureRandom.hex(4)}" : nil,
      model_id: Ai::AnthropicClient::MODEL_ID, content_text: content_text, usage: usage, ambiguous: ambiguous,
      estimated_input_tokens: nil, serialized_bytesize: nil,
      prompt_version: args[:prompt_version], teaching_guide_version: args[:teaching_guide_version]
    )
  end

  # Local browser QA: a message containing [timeout] or [error] scripts that
  # failure; anything else gets the default hint after a short pause, so the
  # panel's "Thinking…" state is visible. [slow] waits long enough to reload
  # the page mid-turn.
  def self.for_local_qa
    new(reply: lambda do |args|
      text = args[:messages].last[:content].to_s
      sleep(text.include?("[slow]") ? 10 : 1.5)
      next timeout(args) if text.include?("[timeout]")
      next provider_error(529, args) if text.include?("[error]")

      DEFAULT_REPLY
    end)
  end
end
