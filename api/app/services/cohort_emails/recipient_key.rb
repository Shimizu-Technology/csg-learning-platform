require "json"
require "openssl"

module CohortEmails
  class RecipientKey
    ENV_NAME = "COHORT_EMAIL_RECIPIENT_KEY_RING".freeze
    GENERATION = /\A[a-zA-Z0-9_-]{1,15}\z/
    HEX_KEY = /\A(?:[0-9a-fA-F]{2}){32,}\z/

    class InvalidConfiguration < StandardError; end

    class << self
      delegate :current_for, :all_for, :source_key_for, :source_key_all_for, to: :from_env

      def from_env
        new(ENV[ENV_NAME])
      end
    end

    def initialize(json)
      config = JSON.parse(json.to_s)
      unless config.is_a?(Hash) && config["keys"].is_a?(Hash) && config["keys"].key?(config["current"])
        raise InvalidConfiguration, "Set a current generation and keys in #{ENV_NAME}"
      end

      keys = config.fetch("keys")
      unless keys.keys.all? { |generation| GENERATION.match?(generation) }
        raise InvalidConfiguration, "Invalid generation in #{ENV_NAME}"
      end

      # Only the current generation mints keys. Every configured generation can match stored keys.
      @current = config.fetch("current")
      @keys = keys.transform_values do |hex|
        unless hex.is_a?(String) && HEX_KEY.match?(hex)
          raise InvalidConfiguration, "Each key in #{ENV_NAME} must be hexadecimal and at least 32 bytes (64 hex characters)"
        end

        [ hex ].pack("H*")
      end
    rescue JSON::ParserError
      raise InvalidConfiguration, "Expected JSON in #{ENV_NAME}", cause: nil
    end

    def current_for(school_id:, user_id:)
      digest(@current, recipient_input(school_id, user_id))
    end

    def all_for(school_id:, user_id:)
      value = recipient_input(school_id, user_id)
      @keys.keys.map { |generation| digest(generation, value) }
    end

    def source_key_for(school_id:, kind:, raw_id:)
      digest(@current, source_input(school_id, kind, raw_id))
    end

    def source_key_all_for(school_id:, kind:, raw_id:)
      value = source_input(school_id, kind, raw_id)
      @keys.keys.map { |generation| digest(generation, value) }
    end

    private

    def recipient_input(school_id, user_id)
      raise ArgumentError, "school_id and user_id are required" if school_id.blank? || user_id.blank?

      "cohort-email-recipient:v1:s#{school_id}:u#{user_id}"
    end

    def source_input(school_id, kind, raw_id)
      raise ArgumentError, "school_id, kind, and raw_id are required" if school_id.blank? || kind.blank? || raw_id.blank?

      "cohort-email-source:v1:s#{school_id}:#{kind}:#{raw_id}"
    end

    def digest(generation, value)
      "#{generation}:#{OpenSSL::HMAC.hexdigest('SHA256', @keys.fetch(generation), value)}"
    end
  end
end
