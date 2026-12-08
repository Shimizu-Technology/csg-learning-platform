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
    # "my dad hits me", "she beat me", "my dad is hitting me", "he's beating
    # me" ("hes"), "my dad has been beating me", "my dad just hit me". A
    # family noun may carry a contraction or plural "s" ("my dad's hitting
    # me"). Without someone doing it, "beats me why this loop fails" and "the
    # loop beats me" don't match.
    ABUSER_NOUNS = %w[
      dad mom father mother parent stepdad stepmom stepfather stepmother brother sister uncle aunt grandpa grandma
      boyfriend girlfriend
    ].freeze
    ABUSER_PRONOUNS = %w[he she they someone somebody hes shes theyre theyve].freeze
    AUXILIARIES = [
      "is", "was", "are", "were", "s", "has been", "have been", "had been", "keeps", "keep", "kept", "always", "still",
      "sometimes", "just", "often", "again"
    ].freeze
    ABUSE_VERBS = %w[hits hit hitting beats beat beating hurts hurt hurting].freeze
    ABUSE_PATTERNS = [
      / (?:(?:#{ABUSER_NOUNS.join('|')})s?|#{ABUSER_PRONOUNS.join('|')}) (?:(?:#{AUXILIARIES.join('|')}) )*(?:#{ABUSE_VERBS.join('|')}) me /
    ].freeze

    # Curly and modifier apostrophes, primes and quotes, read as straight
    # ones. Mapped before NFKD, which would otherwise split the acute accent
    # (U+00B4) into a space and a combining mark.
    QUOTES = {
      "‘" => "'", "’" => "'", "ʼ" => "'", "ʻ" => "'", "‛" => "'", "`" => "'", "´" => "'", "′" => "'",
      "“" => '"', "”" => '"', "„" => '"'
    }.freeze

    # Cyrillic and Greek letters that look like Latin ones (lowercase; the
    # text is lowercased first). A derived reading only.
    HOMOGLYPHS = {
      "а" => "a", "в" => "b", "е" => "e", "к" => "k", "м" => "m", "н" => "h", "о" => "o", "р" => "p", "с" => "c",
      "т" => "t", "у" => "y", "х" => "x", "і" => "i", "ј" => "j", "ѕ" => "s", "ԁ" => "d", "ӏ" => "l",
      "α" => "a", "ε" => "e", "ι" => "i", "κ" => "k", "ν" => "v", "ο" => "o", "ρ" => "p", "τ" => "t", "υ" => "u", "χ" => "x"
    }.freeze

    # Digits and symbols written for letters. A derived reading only, and
    # only inside a word that has a letter, so "x = 1" and "range(10)" stay
    # as they are.
    LEET = { "0" => "o", "1" => "i", "3" => "e", "4" => "a", "5" => "s", "7" => "t", "@" => "a", "$" => "s" }.freeze

    module_function

    # True when the message, or any code, file name or run output sent with
    # it, holds a phrase. code: the request's code (StudentCode), or nil.
    def match?(message:, code:)
      [ message, *code&.segments&.map { |segment| segment[:text] } ].any? { |text| text_match?(text) }
    end

    def text_match?(text)
      readings(text).any? do |words|
        padded = " #{words} "
        PATTERNS.any? { |phrase| padded.include?(phrase) } || ABUSE_PATTERNS.any? { |pattern| pattern.match?(padded) }
      end
    end

    # The text as lowercase ASCII words (normalize), and the readings derived
    # from it, each matched as well, never instead: with lookalike letters
    # folded to Latin, with digits and symbols read as letters inside words,
    # and with runs of single letters joined ("k i l l", "k.i.l.l" read as
    # "kill").
    def readings(text)
      base = prepare(text)
      forms = [ base, base.gsub(/[#{HOMOGLYPHS.keys.join}]/, HOMOGLYPHS) ].uniq
      forms += forms.map { |form| form.gsub(/\S+/) { |token| token.match?(/\p{L}/) ? token.gsub(/[#{Regexp.escape(LEET.keys.join)}]/, LEET) : token } }
      words = forms.uniq.map { |form| fold(form) }
      (words + words.map { |form| join_single_letters(form) }).uniq
    end

    # Scrubbed, quotes straightened, decomposed (NFKD), with format
    # characters and combining marks removed, and lowercased.
    def prepare(text)
      text = text.to_s
      text = text.dup.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
      text.scrub("").gsub(/[#{QUOTES.keys.join}]/, QUOTES).unicode_normalize(:nfkd).gsub(/[\p{Cf}\p{Mn}]/, "").downcase
    end

    # Apostrophes dropped; anything else that isn't an ASCII letter or digit
    # separates words.
    def fold(text) = text.delete("'").gsub(/[^a-z0-9]+/, " ").strip

    def join_single_letters(words) = words.gsub(/\b[a-z]\b(?: [a-z]\b)+/) { |run| run.delete(" ") }

    def normalize(text) = fold(prepare(text))

    PATTERNS = PHRASES.values.flatten.map { |phrase| " #{normalize(phrase)} " }.uniq.freeze
  end
end
