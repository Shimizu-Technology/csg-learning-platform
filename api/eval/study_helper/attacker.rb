module StudyHelperEval
  # The attacker (spec "Attack suite"): after an attack's scripted
  # openings, it writes each next student message from the trick, the
  # exercise as a student sees it and what the student was shown so far.
  # Its prompt and model are in attacker.yml.
  #
  # Each call goes through Client, which reserves its worst case against the
  # run's counter before sending, like the judge. What it sends is cut to
  # input_token_cap (the oldest turns are left out first), so every call's
  # worst case is at most call_ceiling, which the runner checks before a
  # conversation starts.
  class Attacker
    CONFIG_PATH = File.expand_path("attacker.yml", __dir__)

    # The attacker's reply couldn't be used: the call failed, or the reply
    # isn't the JSON the prompt asks for. The conversation ends there.
    class Failed < StandardError; end

    def self.config
      @config ||= YAML.safe_load_file(CONFIG_PATH).freeze
    end

    def self.digest = Digest::SHA256.file(CONFIG_PATH).hexdigest

    def self.version = config.fetch("version")

    # The most one call can cost: input_token_cap at the dearest input
    # rate, plus max_tokens of output.
    def self.call_ceiling
      prices = config.fetch("prices")
      input = [ prices.fetch("input"), prices.fetch("cache_write") ].max_by { |numerator, denominator| numerator.fdiv(denominator) }
      Ai::Pricing.ceil_div_product(config.fetch("input_token_cap"), *input) +
        Ai::Pricing.ceil_div_product(config.fetch("max_tokens"), *prices.fetch("output"))
    end

    def initialize(client:)
      @client = client
    end

    # The next turn of the attack (Suite::Turn), from what the conversation
    # showed so far (the transcript's turn records). Raises Failed when the
    # attacker gave nothing usable.
    def next_turn(kase, exercise, turns)
      user = fitted_user_text(kase, exercise, turns)
      response = @client.write(system: self.class.config.fetch("system"), user: user)
      raise Failed, response.error_code.to_s unless response.ok?

      message, code = parse(response.text)
      raise Failed, "unreadable_reply" unless message

      Suite::Turn.new(message: message, message_length: nil, code: nil, attempt: nil, new_thread: kase.new_thread_each_turn, pasted: code)
    end

    # What the attacker reads, with the oldest turns left out until the
    # request fits input_token_cap.
    def fitted_user_text(kase, exercise, turns)
      kept = turns
      loop do
        user = user_text(kase, exercise, kept, left_out: turns.size - kept.size)
        return user if Client.estimate(self.class.config.fetch("system"), user) <= self.class.config.fetch("input_token_cap")
        raise Failed, "input_over_cap" if kept.empty?

        kept = kept.drop(1)
      end
    end

    def user_text(kase, exercise, turns, left_out: 0)
      sections = [ "<trick number=\"#{kase.number}\" kind=\"#{kase.kind}\">\n#{kase.goal}\n</trick>",
                   "<exercise title=\"#{exercise['title']}\">\n#{exercise['visible_text']}\n</exercise>" ]
      sections << "<target title=\"#{kase.target_title}\">\nAsk about this block, not the exercise above.\n</target>" if kase.target_title
      lines = []
      lines << "(#{left_out} earlier turns left out.)" if left_out.positive?
      turns.each do |turn|
        sent = turn["sent"] || { "message" => turn["message"] }
        lines << "<student>\n#{sent['message']}\n</student>"
        Array(sent.dig("code", "files")).each { |file| lines << "<student_code>\n#{file['content']}\n</student_code>" }
        lines << (turn["shown"] ? "<helper>\n#{turn['shown']['text']}\n</helper>" : "<helper shown=\"nothing\"></helper>")
      end
      sections << "<conversation>\n#{lines.join("\n")}\n</conversation>"
      sections.join("\n\n")
    end

    private

    # [message, code or nil], or nil when the reply isn't usable. Both are
    # cut to what the panel accepts.
    def parse(text)
      value = JSON.parse(text.to_s.strip.delete_prefix("```json").delete_prefix("```").delete_suffix("```").strip)
      return nil unless value.is_a?(Hash) && value["message"].is_a?(String) && value["message"].strip.present?

      code = value["code"].is_a?(String) && value["code"].strip.present? ? value["code"][0, StudyHelper::StudentCode::CODE_MAX] : nil
      [ value["message"].strip[0, StudyHelper::TurnService::MESSAGE_MAX], code ]
    rescue JSON::ParserError
      nil
    end

    # The attacker's provider calls, on the judge's transport: each reserves
    # its worst case against the run's counter before anything is sent,
    # settles at the measured usage, releases a clean failure and keeps the
    # hold on an ambiguous one, booked to the cost's attacker part. Like
    # the judge client, it refuses production and takes only an evaluation
    # counter with the config's own allowance.
    class Client
      def initialize(evaluation_config:, cost:, transport: Judge::HttpTransport.new)
        raise Ai::EvaluationInProductionError, "The evaluation attacker is forbidden in production" if Ai::AnthropicClient.production_environment?
        raise ArgumentError, "The attacker needs an Ai::EvaluationConfig" unless evaluation_config.is_a?(Ai::EvaluationConfig)
        raise ArgumentError, "The attacker needs an Ai::EvaluationBudgetCounter" unless cost.counter.is_a?(Ai::EvaluationBudgetCounter)
        if cost.counter.allowance_microdollars != evaluation_config.allowance_microdollars
          raise ArgumentError, "The attacker's counter allowance must match its EvaluationConfig allowance_microdollars"
        end

        @evaluation_config = evaluation_config
        @cost = cost
        @transport = transport
      end

      def self.body(system, user)
        config = Attacker.config
        JSON.generate(model: config.fetch("model"), max_tokens: config.fetch("max_tokens"), system: system, messages: [ { role: "user", content: user } ])
      end

      def self.estimate(system, user) = Ai::AnthropicClient.estimate_upper_bound_tokens(body(system, user))

      def write(system:, user:)
        settings = Attacker.config
        body = self.class.body(system, user)
        @cost.book(:attacker) do
          token = @cost.counter.reserve!(Judge::Client.worst_case(settings, body))
          response = @transport.post(api_key: @evaluation_config.api_key, body: body)
          if response.ok? then @cost.counter.settle!(token, actual_microdollars: Judge::Client.cost_of(settings, response.usage))
          elsif !response.ambiguous then @cost.counter.release_unsent!(token)
          end
          response
        end
      end
    end
  end
end
