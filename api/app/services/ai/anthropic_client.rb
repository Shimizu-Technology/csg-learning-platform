require "json"
require "net/http"
require "uri"

module Ai
  # Shared Anthropic Messages API client.
  # Uses Ruby stdlib Net::HTTP with zero automatic retries, pinned model
  # claude-sonnet-5-5, no tools, no extended thinking, strict serialized-body
  # token/byte bounds, monotonic total-deadline enforcement alongside per-socket
  # open/write/read timeouts, and hard production refusal of evaluation mode
  # and credentials.
  class AnthropicClient
    ENDPOINT = URI("https://api.anthropic.com/v1/messages").freeze
    ANTHROPIC_VERSION = "2023-06-01".freeze
    MODEL_ID = "claude-sonnet-5-5".freeze
    DEFAULT_TIMEOUT_SECONDS = 25
    MAX_TIMEOUT_SECONDS = 55
    FRAMING_OVERHEAD_TOKENS = 64
    MAX_BYTES_PER_TOKEN_CAP = 4

    PreflightResult = Data.define(
      :ok,
      :error_code,
      :response,
      :feature_key,
      :max_output_tokens,
      :serialized_body,
      :estimated_input_tokens,
      :serialized_bytesize,
      :api_key
    ) do
      def ok? = ok == true
      def error? = !ok?
    end

    Response = Data.define(
      :status,
      :error_code,
      :http_status,
      :provider_request_id,
      :model_id,
      :content_text,
      :usage,
      :ambiguous,
      :estimated_input_tokens,
      :serialized_bytesize,
      :prompt_version,
      :teaching_guide_version
    ) do
      def ok? = status == :ok
      def error? = status != :ok
      def ambiguous? = ambiguous == true
    end

    def self.provider_timeout_seconds
      raw = ENV.fetch("AI_PROVIDER_TIMEOUT_SECONDS", DEFAULT_TIMEOUT_SECONDS.to_s).to_s.strip
      parsed = Float(raw)
      if parsed <= 0 || parsed > MAX_TIMEOUT_SECONDS
        raise ArgumentError, "AI_PROVIDER_TIMEOUT_SECONDS must be > 0 and <= #{MAX_TIMEOUT_SECONDS}"
      end

      parsed
    rescue ArgumentError
      DEFAULT_TIMEOUT_SECONDS.to_f
    end

    def self.production_environment?
      Rails.env.production? || ENV["AI_ENV_MODE"].to_s.strip.downcase == "production"
    end

    # Conservative upper-bound token estimate over the COMPLETE serialized JSON
    # request body. Covers ASCII prose, dense markup/digits, and multi-byte
    # Unicode (including composed/decomposed CHamoru diacritics, CJK, emoji):
    # - ASCII letters/spaces: conservative 2.5 bytes/token (0.4 tokens/byte)
    # - Digits, punctuation, JSON/HTML markup, newlines, and EVERY non-ASCII
    #   UTF-8 byte: 1.0 token/byte
    # - Plus fixed provider framing overhead.
    def self.estimate_upper_bound_tokens(serialized_body)
      return nil unless serialized_body.is_a?(String) && serialized_body.valid_encoding?

      utf8 = serialized_body.encoding == Encoding::UTF_8 ? serialized_body : serialized_body.encode(Encoding::UTF_8)
      ascii_word_bytes = 0
      other_bytes = 0

      utf8.each_byte do |byte|
        if (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 32
          ascii_word_bytes += 1
        else
          other_bytes += 1
        end
      end

      (((ascii_word_bytes * 2) + 4) / 5) + other_bytes + FRAMING_OVERHEAD_TOKENS
    rescue Encoding::UndefinedConversionError, Encoding::InvalidByteSequenceError
      nil
    end

    def self.max_input_bytes_for(feature_key)
      limits = Ai::Features.token_limits_for(feature_key)
      limits[:max_input_tokens] * MAX_BYTES_PER_TOKEN_CAP
    end

    def initialize(api_key: nil, timeout_seconds: nil)
      @api_key = api_key
      @timeout_seconds = timeout_seconds
    end

    # Local pre-dispatch validation intended to run BEFORE
    # Ai::SpendLedger.authorize_transport! marks a claim `dispatched`.
    # Validates evaluation isolation, disabled options, feature key, pinned
    # model, prompt_version, pricing schedule, output/input bounds, and API key
    # presence with zero side effects and zero network calls.
    def preflight_check(feature_key:, messages:, prompt_version:, teaching_guide_version: nil,
                        system: nil, max_tokens: nil, mode: :production,
                        evaluation_config: nil, evaluation_counter: nil,
                        model_id: MODEL_ID, price_schedule_version: Ai::Pricing::CURRENT_VERSION,
                        thinking: nil, tools: nil)
      enforce_evaluation_isolation!(
        mode: mode,
        evaluation_config: evaluation_config,
        evaluation_counter: evaluation_counter
      )

      raise ArgumentError, "Extended thinking is disabled" unless thinking.nil?
      raise ArgumentError, "Tools are disabled" unless tools.nil?

      normalized_feature = Ai::Features.normalize!(feature_key)
      if model_id.to_s != MODEL_ID
        raise ArgumentError, "Pinned model is #{MODEL_ID}; fallback/override to #{model_id.inspect} is forbidden"
      end
      if prompt_version.to_s.strip.empty?
        raise ArgumentError, "prompt_version is required"
      end

      # Verify pricing schedule exists for pinned model before any transport.
      Ai::Pricing.schedule_for(version: price_schedule_version, model_id: MODEL_ID)

      limits = Ai::Features.token_limits_for(normalized_feature)
      resolved_max_tokens = max_tokens.nil? ? limits[:max_output_tokens] : max_tokens
      unless resolved_max_tokens.is_a?(Integer) && resolved_max_tokens.positive? && resolved_max_tokens <= limits[:max_output_tokens]
        return preflight_error(
          error_response(
            error_code: :output_bound_exceeded,
            ambiguous: false,
            prompt_version: prompt_version,
            teaching_guide_version: teaching_guide_version
          ),
          feature_key: normalized_feature
        )
      end

      payload = build_payload(system: system, messages: messages, max_tokens: resolved_max_tokens)
      serialized_body = serialize_payload(payload)
      if serialized_body.nil?
        return preflight_error(
          error_response(
            error_code: :input_bound_exceeded,
            ambiguous: false,
            prompt_version: prompt_version,
            teaching_guide_version: teaching_guide_version
          ),
          feature_key: normalized_feature
        )
      end

      max_bytes = self.class.max_input_bytes_for(normalized_feature)
      estimated_tokens = self.class.estimate_upper_bound_tokens(serialized_body)
      if serialized_body.bytesize > max_bytes || estimated_tokens.nil? || estimated_tokens > limits[:max_input_tokens]
        return preflight_error(
          error_response(
            error_code: :input_bound_exceeded,
            ambiguous: false,
            estimated_input_tokens: estimated_tokens,
            serialized_bytesize: serialized_body.bytesize,
            prompt_version: prompt_version,
            teaching_guide_version: teaching_guide_version
          ),
          feature_key: normalized_feature,
          estimated_input_tokens: estimated_tokens,
          serialized_bytesize: serialized_body.bytesize
        )
      end

      resolved_api_key = resolve_api_key(mode: mode, evaluation_config: evaluation_config)
      if resolved_api_key.empty?
        return preflight_error(
          error_response(
            error_code: :missing_api_key,
            ambiguous: false,
            estimated_input_tokens: estimated_tokens,
            serialized_bytesize: serialized_body.bytesize,
            prompt_version: prompt_version,
            teaching_guide_version: teaching_guide_version
          ),
          feature_key: normalized_feature,
          estimated_input_tokens: estimated_tokens,
          serialized_bytesize: serialized_body.bytesize
        )
      end

      PreflightResult.new(
        ok: true,
        error_code: nil,
        response: nil,
        feature_key: normalized_feature,
        max_output_tokens: resolved_max_tokens,
        serialized_body: serialized_body,
        estimated_input_tokens: estimated_tokens,
        serialized_bytesize: serialized_body.bytesize,
        api_key: resolved_api_key
      )
    end

    def create_message(feature_key:, messages:, prompt_version:, teaching_guide_version: nil,
                       system: nil, max_tokens: nil, mode: :production,
                       evaluation_config: nil, evaluation_counter: nil,
                       model_id: MODEL_ID, price_schedule_version: Ai::Pricing::CURRENT_VERSION,
                       thinking: nil, tools: nil)
      preflight = preflight_check(
        feature_key: feature_key,
        messages: messages,
        prompt_version: prompt_version,
        teaching_guide_version: teaching_guide_version,
        system: system,
        max_tokens: max_tokens,
        mode: mode,
        evaluation_config: evaluation_config,
        evaluation_counter: evaluation_counter,
        model_id: model_id,
        price_schedule_version: price_schedule_version,
        thinking: thinking,
        tools: tools
      )
      return preflight.response if preflight.error?

      eval_hold_token = reserve_eval_budget!(
        mode: mode,
        feature_key: preflight.feature_key,
        max_output_tokens: preflight.max_output_tokens,
        price_schedule_version: price_schedule_version,
        evaluation_counter: evaluation_counter
      )

      started_at = monotonic_now
      response = execute_http(
        api_key: preflight.api_key,
        serialized_body: preflight.serialized_body,
        estimated_tokens: preflight.estimated_input_tokens,
        prompt_version: prompt_version,
        teaching_guide_version: teaching_guide_version
      )

      settle_eval_budget!(
        response: response,
        evaluation_counter: evaluation_counter,
        eval_hold_token: eval_hold_token,
        price_schedule_version: price_schedule_version
      )

      log_safe_telemetry(
        feature_key: preflight.feature_key,
        response: response,
        duration_ms: ((monotonic_now - started_at) * 1000).round
      )

      response
    end

    private

    def enforce_evaluation_isolation!(mode:, evaluation_config:, evaluation_counter:)
      normalized_mode = mode.to_sym
      unless %i[production evaluation].include?(normalized_mode)
        raise ArgumentError, "Unsupported AI client mode: #{mode.inspect}"
      end

      if self.class.production_environment?
        eval_env_present = !ENV["AI_EVALUATION_MODE"].to_s.strip.empty?
        eval_key_present = !ENV["ANTHROPIC_EVAL_API_KEY"].to_s.strip.empty?
        if normalized_mode == :evaluation || eval_env_present || eval_key_present || evaluation_config || evaluation_counter
          raise Ai::EvaluationInProductionError,
            "AI evaluation mode and evaluation credentials are strictly forbidden in production"
        end
      elsif normalized_mode == :evaluation
        unless evaluation_config.is_a?(Ai::EvaluationConfig)
          raise ArgumentError, "Evaluation mode requires an explicit Ai::EvaluationConfig"
        end
        unless evaluation_counter.is_a?(Ai::EvaluationBudgetCounter)
          raise ArgumentError, "Evaluation mode requires an explicit Ai::EvaluationBudgetCounter"
        end
        if evaluation_counter.allowance_microdollars != evaluation_config.allowance_microdollars
          raise ArgumentError, "EvaluationBudgetCounter allowance must match EvaluationConfig allowance_microdollars"
        end
      end
    end

    def resolve_api_key(mode:, evaluation_config:)
      if mode.to_sym == :evaluation
        evaluation_config.api_key.to_s.strip
      else
        (@api_key || ENV["ANTHROPIC_API_KEY"]).to_s.strip
      end
    end

    def reserve_eval_budget!(mode:, feature_key:, max_output_tokens:, price_schedule_version:, evaluation_counter:)
      return nil unless mode.to_sym == :evaluation

      worst_case = Ai::Pricing.worst_case_microdollars(
        feature_key: feature_key,
        max_output_tokens: max_output_tokens,
        version: price_schedule_version,
        model_id: MODEL_ID
      )
      evaluation_counter.reserve!(worst_case)
    end

    def preflight_error(response, feature_key:, estimated_input_tokens: nil, serialized_bytesize: nil)
      PreflightResult.new(
        ok: false,
        error_code: response.error_code,
        response: response,
        feature_key: feature_key,
        max_output_tokens: nil,
        serialized_body: nil,
        estimated_input_tokens: estimated_input_tokens,
        serialized_bytesize: serialized_bytesize,
        api_key: nil
      )
    end

    def settle_eval_budget!(response:, evaluation_counter:, eval_hold_token:, price_schedule_version:)
      return unless evaluation_counter && eval_hold_token

      if response.ok? && response.usage
        actual_cost = Ai::Pricing.calculate_microdollars(
          input_tokens: response.usage[:input_tokens],
          output_tokens: response.usage[:output_tokens],
          cache_write_tokens: response.usage[:cache_write_tokens],
          cache_read_tokens: response.usage[:cache_read_tokens],
          version: price_schedule_version,
          model_id: MODEL_ID
        )
        evaluation_counter.settle!(eval_hold_token, actual_microdollars: actual_cost)
      elsif !response.ambiguous?
        evaluation_counter.release_unsent!(eval_hold_token)
      end
      # Ambiguous transport failures intentionally retain their full worst-case hold.
    end

    def build_payload(system:, messages:, max_tokens:)
      payload = {
        model: MODEL_ID,
        max_tokens: max_tokens,
        messages: messages
      }
      payload[:system] = system unless system.nil? || (system.respond_to?(:empty?) && system.empty?)
      payload
    end

    def serialize_payload(payload)
      json = JSON.generate(payload)
      json.valid_encoding? ? json : nil
    rescue JSON::GeneratorError, Encoding::UndefinedConversionError
      nil
    end

    def execute_http(api_key:, serialized_body:, estimated_tokens:, prompt_version:, teaching_guide_version:)
      timeout_budget = (@timeout_seconds || self.class.provider_timeout_seconds).to_f
      deadline = monotonic_now + timeout_budget

      http = Net::HTTP.new(ENDPOINT.host, ENDPOINT.port)
      http.use_ssl = true
      http.max_retries = 0
      http.open_timeout = timeout_budget
      http.read_timeout = timeout_budget
      http.write_timeout = timeout_budget if http.respond_to?(:write_timeout=)

      request = Net::HTTP::Post.new(ENDPOINT.request_uri)
      request["content-type"] = "application/json"
      request["x-api-key"] = api_key
      request["anthropic-version"] = ANTHROPIC_VERSION
      request.body = serialized_body

      # Net::HTTP applies read_timeout per socket read; cap open/write/read
      # timeouts to the remaining monotonic budget and enforce a post-response
      # monotonic deadline guard so slow multi-read responses cannot exceed the
      # configured total provider deadline.
      raw_response = http.start do |conn|
        remaining = deadline - monotonic_now
        raise Net::ReadTimeout, "AI provider total deadline elapsed before response" if remaining <= 0

        conn.read_timeout = remaining
        conn.write_timeout = remaining if conn.respond_to?(:write_timeout=)
        conn.request(request)
      end

      if monotonic_now > deadline
        raise Net::ReadTimeout, "AI provider total deadline elapsed during response"
      end

      parse_http_response(
        raw_response: raw_response,
        estimated_tokens: estimated_tokens,
        serialized_bytesize: serialized_body.bytesize,
        prompt_version: prompt_version,
        teaching_guide_version: teaching_guide_version
      )
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Timeout::Error, IO::TimeoutError
      error_response(
        error_code: :timeout,
        ambiguous: true,
        estimated_input_tokens: estimated_tokens,
        serialized_bytesize: serialized_body.bytesize,
        prompt_version: prompt_version,
        teaching_guide_version: teaching_guide_version
      )
    rescue SocketError, SystemCallError, OpenSSL::SSL::SSLError, EOFError, IOError, Net::HTTPBadResponse, Net::ProtocolError
      error_response(
        error_code: :transport_error,
        ambiguous: true,
        estimated_input_tokens: estimated_tokens,
        serialized_bytesize: serialized_body.bytesize,
        prompt_version: prompt_version,
        teaching_guide_version: teaching_guide_version
      )
    end

    def parse_http_response(raw_response:, estimated_tokens:, serialized_bytesize:, prompt_version:, teaching_guide_version:)
      http_status = raw_response.code.to_i
      header_request_id = raw_response["request-id"].to_s.strip.presence
      parsed = parse_json(raw_response.body)
      provider_request_id = header_request_id || parsed&.dig("id").to_s.strip.presence

      if http_status >= 200 && http_status < 300
        usage = extract_usage(parsed)
        content_text = extract_content_text(parsed)
        if usage.nil? || content_text.nil?
          return error_response(
            error_code: :invalid_response,
            http_status: http_status,
            provider_request_id: provider_request_id,
            ambiguous: true,
            estimated_input_tokens: estimated_tokens,
            serialized_bytesize: serialized_bytesize,
            prompt_version: prompt_version,
            teaching_guide_version: teaching_guide_version
          )
        end

        Response.new(
          status: :ok,
          error_code: nil,
          http_status: http_status,
          provider_request_id: provider_request_id,
          model_id: parsed["model"].to_s.presence || MODEL_ID,
          content_text: content_text,
          usage: usage,
          ambiguous: false,
          estimated_input_tokens: estimated_tokens,
          serialized_bytesize: serialized_bytesize,
          prompt_version: prompt_version,
          teaching_guide_version: teaching_guide_version
        )
      else
        error_response(
          error_code: :provider_error,
          http_status: http_status,
          provider_request_id: provider_request_id,
          ambiguous: http_status >= 500 || http_status == 408,
          estimated_input_tokens: estimated_tokens,
          serialized_bytesize: serialized_bytesize,
          prompt_version: prompt_version,
          teaching_guide_version: teaching_guide_version
        )
      end
    end

    def parse_json(body)
      return nil if body.nil? || body.empty?

      parsed = JSON.parse(body)
      parsed.is_a?(Hash) ? parsed : nil
    rescue JSON::ParserError
      nil
    end

    def extract_usage(parsed)
      return nil unless parsed.is_a?(Hash)

      usage = parsed["usage"]
      return nil unless usage.is_a?(Hash)

      input_tokens = usage["input_tokens"]
      output_tokens = usage["output_tokens"]
      cache_write_tokens = usage.fetch("cache_creation_input_tokens", 0)
      cache_read_tokens = usage.fetch("cache_read_input_tokens", 0)

      values = [ input_tokens, output_tokens, cache_write_tokens, cache_read_tokens ]
      return nil unless values.all? { |value| value.is_a?(Integer) && value >= 0 }

      {
        input_tokens: input_tokens,
        output_tokens: output_tokens,
        cache_write_tokens: cache_write_tokens,
        cache_read_tokens: cache_read_tokens
      }
    end

    def extract_content_text(parsed)
      return nil unless parsed.is_a?(Hash)

      blocks = parsed["content"]
      return nil unless blocks.is_a?(Array)

      text_blocks = blocks.select { |block| block.is_a?(Hash) && block["type"] == "text" && block["text"].is_a?(String) }
      text_blocks.map { |block| block["text"] }.join
    end

    def error_response(error_code:, ambiguous:, prompt_version:, teaching_guide_version:,
                       http_status: nil, provider_request_id: nil,
                       estimated_input_tokens: nil, serialized_bytesize: nil)
      Response.new(
        status: :error,
        error_code: error_code,
        http_status: http_status,
        provider_request_id: provider_request_id,
        model_id: MODEL_ID,
        content_text: nil,
        usage: nil,
        ambiguous: ambiguous,
        estimated_input_tokens: estimated_input_tokens,
        serialized_bytesize: serialized_bytesize,
        prompt_version: prompt_version,
        teaching_guide_version: teaching_guide_version
      )
    end

    # Safe operational telemetry only: never logs prompts, raw responses,
    # learner identities, or submission content.
    def log_safe_telemetry(feature_key:, response:, duration_ms:)
      Rails.logger.info(
        "[Ai::AnthropicClient] feature=#{feature_key} model=#{response.model_id} " \
        "prompt_version=#{response.prompt_version} guide_version=#{response.teaching_guide_version || 'none'} " \
        "status=#{response.status} error_code=#{response.error_code || 'none'} " \
        "http_status=#{response.http_status || 'none'} request_id=#{response.provider_request_id || 'none'} " \
        "duration_ms=#{duration_ms}"
      )
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
