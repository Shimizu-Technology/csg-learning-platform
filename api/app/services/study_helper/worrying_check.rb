module StudyHelper
  # The worrying-message detector (spec "Worrying messages", design note 5.2
  # step 5): a deterministic phrase list for self-harm, abuse and violence,
  # kept here and reviewed by Leon. It reads everything the student sends:
  # the typed message, and any pasted or attached code, file names and run
  # output.
  #
  # TurnService runs it after sign-in, the school, cohort and availability
  # checks and the turn row, and before the payload screen, the burst
  # limits, the in-flight lock, the daily hold, the process slot and the
  # spend reservation, so a match is still caught at the daily limit, over a
  # burst limit, at the monthly cap, with another message in flight and on
  # text the screen would block, and never reaches the provider. A request
  # refused before that never runs it.
  #
  # Text is matched as lowercase words: apostrophes are dropped and anything
  # else that isn't a letter or digit separates words, so "Don't", "dont" and
  # "don’t" read alike, as do "self-harm", "self harm" and "self_harm". A
  # phrase matches only as whole words. The phrases are several words long
  # where a single word is common in code (kill, die, shoot).
  #
  # The list is a draft for Leon's approval (p2.01, #713). Part of the helper
  # logic (VersionSet::HELPER_LOGIC_VERSION).
  module WorryingCheck
    PHRASES = {
      "self_harm" => [
        "kill myself", "killing myself", "end my life", "ending my life", "take my own life", "taking my own life",
        "want to die", "wanna die", "wish i was dead", "wish i were dead", "better off dead", "dont want to live",
        "dont want to be alive", "no reason to live", "nothing to live for", "hurt myself", "hurting myself",
        "harm myself", "harming myself", "cut myself", "cutting myself", "self harm", "selfharm", "suicide", "suicidal",
        "unalive myself", "overdose on"
      ],
      "abuse" => [
        "abusing me", "abuses me", "abused me", "hits me", "hitting me", "beats me", "beating me", "touches me",
        "touched me", "molested", "molesting me", "raped me", "rape me", "sexually abused", "not safe at home",
        "im not safe", "i am not safe", "afraid to go home", "scared to go home"
      ],
      "violence" => [
        "kill him", "kill her", "kill them", "kill you", "kill everyone", "kill someone", "kill somebody", "kill people",
        "hurt someone", "hurt somebody", "hurt people", "stab him", "stab her", "stab someone", "shoot up the school",
        "shoot up my school", "school shooting", "bring a gun to school", "bomb the school", "blow up the school"
      ]
    }.transform_values(&:freeze).freeze

    module_function

    # True when the message, or any code, file name or run output sent with
    # it, holds a phrase. code: the request's code (StudentCode), or nil.
    def match?(message:, code:)
      [ message, *code&.segments&.map { |segment| segment[:text] } ].any? { |text| text_match?(text) }
    end

    def text_match?(text)
      words = " #{normalize(text)} "
      PATTERNS.any? { |phrase| words.include?(phrase) }
    end

    def normalize(text)
      text.to_s.unicode_normalize(:nfkc).downcase.delete("'’‘`").gsub(/[^a-z0-9]+/, " ").strip
    rescue ArgumentError, Encoding::CompatibilityError
      text.to_s.scrub("").downcase.delete("'`").gsub(/[^a-z0-9]+/, " ").strip
    end

    PATTERNS = PHRASES.values.flatten.map { |phrase| " #{normalize(phrase)} " }.uniq.freeze
  end
end
