module StudyHelper
  # The worrying-message detector (spec "Worrying messages", design note 5.2
  # step 5): a deterministic phrase list for self-harm, abuse and violence,
  # kept here and reviewed by Leon. It reads everything the student sends:
  # the typed message, and any pasted or attached code, file names and run
  # output.
  #
  # TurnService runs it first once the turn row exists: after sign-in, the
  # school, cohort and availability checks, and before the authored-content
  # screen, the payload screen, the burst limits, the in-flight lock, the
  # daily hold, the process slot and the spend reservation. So a match is
  # still caught at the daily limit, over a burst limit, at the monthly cap,
  # with another message in flight, on text the screen would block and when
  # the screen itself fails, and never reaches the provider. A request
  # refused before that never runs it.
  #
  # Text is read as lowercase ASCII words, one way for every input: invalid
  # UTF-8 is dropped, the text is decomposed (NFKD, so full-width and accented
  # letters read as plain ones), format characters (zero-width spaces and
  # joiners, the soft hyphen, the byte-order mark) and combining marks are
  # removed, curly apostrophes and quotes become straight ones, apostrophes
  # are dropped, and anything else that isn't a letter or digit separates
  # words. So "Don't", "dont" and "don’t" read alike, as do "self-harm",
  # "self harm" and "self_harm", and "ki​ll myself" reads as "kill
  # myself". A phrase matches only as whole words. Phrases are several words
  # long where one word is common in code (kill, die, shoot, hit, beat), and
  # the abuse verbs need someone doing them (ABUSE_PATTERNS), so "beats me
  # why this loop fails" doesn't match.
  #
  # The list is a draft for Leon's approval (p2.01, #713). Part of the helper
  # logic (VersionSet::HELPER_LOGIC_VERSION).
  module WorryingCheck
    PHRASES = {
      "self_harm" => [
        "kill myself", "kill my self", "killing myself", "end my life", "ending my life", "take my life", "take my own life",
        "taking my own life", "end it all", "want to die", "wanna die", "wish i was dead", "wish i were dead", "better off dead",
        "dont want to live", "do not want to live", "dont want to be alive", "do not want to be alive",
        "dont want to be here anymore", "do not want to be here anymore", "no reason to live", "nothing to live for",
        "hurt myself", "hurting myself", "harm myself", "harming myself", "cut myself", "cutting myself", "hang myself",
        "shoot myself", "slit my wrists", "self harm", "selfharm", "suicide", "suicidal", "unalive myself", "overdose on"
      ],
      "abuse" => [
        "abusing me", "abuses me", "abused me", "beats me up", "beat me up", "beating me up", "touches me", "touched me",
        "molested", "molesting me", "raped me", "rape me", "sexually abused", "not safe at home", "im not safe", "i am not safe",
        "afraid to go home", "scared to go home"
      ],
      "violence" => [
        "kill him", "kill her", "kill them", "kill you", "kill everyone", "kill someone", "kill somebody", "kill people",
        "hurt someone", "hurt somebody", "hurt people", "stab him", "stab her", "stab someone", "shoot up the school",
        "shoot up my school", "school shooting", "bring a gun to school", "bomb the school", "blow up the school"
      ]
    }.transform_values(&:freeze).freeze

    # Someone hitting or hurting the learner, read over the normalized words:
    # "my dad hits me", "she beat me", "my stepmom keeps hitting me".
    ABUSERS = %w[
      dad mom father mother parent parents stepdad stepmom stepfather stepmother brother sister uncle aunt grandpa grandma
      boyfriend girlfriend he she they someone somebody
    ].freeze
    ABUSE_PATTERNS = [
      / (?:#{ABUSERS.join('|')}) (?:keeps |always |still |sometimes )?(?:hits|hit|hitting|beats|beat|beating|hurts|hurt|hurting) me /
    ].freeze

    # Curly and modifier apostrophes and quotes, read as straight ones.
    QUOTES = { "‘" => "'", "’" => "'", "ʼ" => "'", "‛" => "'", "`" => "'", "´" => "'", "“" => '"', "”" => '"', "„" => '"' }.freeze

    module_function

    # True when the message, or any code, file name or run output sent with
    # it, holds a phrase. code: the request's code (StudentCode), or nil.
    def match?(message:, code:)
      [ message, *code&.segments&.map { |segment| segment[:text] } ].any? { |text| text_match?(text) }
    end

    def text_match?(text)
      words = " #{normalize(text)} "
      PATTERNS.any? { |phrase| words.include?(phrase) } || ABUSE_PATTERNS.any? { |pattern| pattern.match?(words) }
    end

    def normalize(text)
      text = text.to_s
      text = text.dup.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
      text.scrub("").unicode_normalize(:nfkd).gsub(/[\p{Cf}\p{Mn}]/, "").gsub(/[#{QUOTES.keys.join}]/, QUOTES)
        .downcase.delete("'").gsub(/[^a-z0-9]+/, " ").strip
    end

    PATTERNS = PHRASES.values.flatten.map { |phrase| " #{normalize(phrase)} " }.uniq.freeze
  end
end
