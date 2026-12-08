require "digest"
require "json"

module StudyHelper
  # The version set this server runs: the model, the prompt, the pinned
  # teaching guide, the reply check and the helper logic. A course is served
  # only under a version set with a gate record (StudyHelperGateRecord), so a
  # deploy that changes any part closes the helper for every course until a
  # new gate record exists for the new set.
  #
  # Bump the matching constant with any change to that part:
  # - PROMPT_VERSION: the system prompt and the instructions sent with a turn.
  #   It is Prompt::VERSION, which changes with any change to the prompt's
  #   text, so it can't be forgotten.
  # - TEACHING_GUIDE: the helper's pinned teaching guide template
  #   (TeachingGuide). TEACHING_GUIDE_VERSION is that template's version plus
  #   a digest of its filled-in text, so it also changes with the brand. A
  #   grading-side guide edit doesn't change it (foundation F6: a published
  #   guide version's text never changes).
  # - REPLY_CHECK_VERSION: the reply check's own VERSION, read from it.
  # - HELPER_LOGIC_VERSION: server code that shapes replies without being the
  #   prompt or the check: ladder steps and message classification, the
  #   example budget, payload trimming and context assembly, the fallback,
  #   and the worrying-message detector and fixed text.
  # The model is the shared client's pinned model.
  module VersionSet
    MODEL_ID = Ai::AnthropicClient::MODEL_ID
    PROMPT_VERSION = StudyHelper::Prompt::VERSION
    TEACHING_GUIDE = "2".freeze
    TEACHING_GUIDE_VERSION = StudyHelper::TeachingGuide.version_for(TEACHING_GUIDE).freeze
    REPLY_CHECK_VERSION = StudyHelper::ReplyCheck::VERSION
    HELPER_LOGIC_VERSION = "6".freeze

    KEYS = %w[model_id prompt_version teaching_guide_version reply_check_version helper_logic_version].freeze
    MAX_VALUE_LENGTH = 64

    module_function

    def current
      {
        "model_id" => MODEL_ID,
        "prompt_version" => PROMPT_VERSION,
        "teaching_guide_version" => TEACHING_GUIDE_VERSION,
        "reply_check_version" => REPLY_CHECK_VERSION,
        "helper_logic_version" => HELPER_LOGIC_VERSION
      }.freeze
    end

    # SHA-256 of the set's canonical JSON (keys in KEYS order). Equal sets have
    # equal digests; a change to any part changes it.
    def digest(version_set = current)
      set = normalize(version_set) || raise(ArgumentError, "Invalid study helper version set")
      Digest::SHA256.hexdigest(JSON.generate(KEYS.map { |key| [ key, set.fetch(key) ] }))
    end

    def current_digest
      digest(current)
    end

    # The set as a Hash with exactly KEYS, each a non-blank string of at most
    # MAX_VALUE_LENGTH characters, or nil when it isn't one.
    def normalize(value)
      value = value.to_unsafe_h if value.respond_to?(:to_unsafe_h)
      return nil unless value.is_a?(Hash)

      set = value.to_h { |key, item| [ key.to_s, item ] }
      return nil unless set.keys.sort == KEYS.sort
      return nil unless set.values.all? { |item| item.is_a?(String) && item.strip.present? && item.length <= MAX_VALUE_LENGTH }

      KEYS.index_with { |key| set.fetch(key) }
    end
  end
end
