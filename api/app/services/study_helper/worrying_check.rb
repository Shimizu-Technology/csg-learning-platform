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
    # me" ("hes"), "they've been hitting me" ("theyve been"), "my dad has hit
    # me", "my dad just hit me". A family noun, "someone" or "somebody" may
    # carry a contraction or plural "s" ("my dad's hitting me", "someone's
    # hurting me"). Without someone doing it, "beats me why this loop fails"
    # and "the loop beats me" don't match.
    ABUSER_NOUNS = %w[
      dad mom father mother parent stepdad stepmom stepfather stepmother brother sister uncle aunt grandpa grandma
      boyfriend girlfriend someone somebody
    ].freeze
    ABUSER_PRONOUNS = %w[he she they hes shes theyre theyve].freeze
    AUXILIARIES = %w[is was are were been has have had keeps keep kept always still sometimes just often again].freeze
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

    # Cyrillic and Greek letters that look like Latin ones, lowercase (the
    # derived reading lowercases first). Capital nu looks like N, but its
    # lowercase looks like v, so it is mapped before lowercasing
    # (CAPITAL_HOMOGLYPHS). A derived reading only.
    CAPITAL_HOMOGLYPHS = { "Ν" => "n" }.freeze
    HOMOGLYPHS = {
      "а" => "a", "в" => "b", "е" => "e", "к" => "k", "м" => "m", "н" => "h", "о" => "o", "р" => "p", "с" => "c",
      "т" => "t", "у" => "y", "х" => "x", "і" => "i", "ј" => "j", "ѕ" => "s", "ԁ" => "d", "ӏ" => "l",
      "α" => "a", "β" => "b", "ε" => "e", "η" => "h", "ι" => "i", "κ" => "k", "μ" => "m", "ν" => "v", "ο" => "o", "ρ" => "p",
      "τ" => "t", "υ" => "u", "χ" => "x"
    }.freeze

    # Digits and symbols written for letters. A derived reading only, and
    # only in a word of 3 or more characters with at least 2 letters, so
    # "x = 1", "range(10)", "h3" and "1m" stay as they are.
    LEET = { "0" => "o", "1" => "i", "3" => "e", "4" => "a", "5" => "s", "7" => "t", "@" => "a", "$" => "s" }.freeze
    LEET_WORD = /[\p{L}0-9@$]+/
    # An HTML or XML tag, left out of the derived readings ("<h3>Hit me</h3>").
    TAG = /<[^>]{1,40}>/
    # Single letters split by one kind of in-word punctuation ("k-i-l-l",
    # "k.i.l.l", "k_i_l_l"; zero-width characters are already gone), and
    # three or more split only by spaces ("k i l l"). Either may sit next to
    # punctuation or quotes ("d i e!", "'d i e'"), never next to a letter or
    # digit, and never start at a contraction's last letter: "I'm s u i c i d
    # a l" reads "I'm suicidal", not "imsuicidal".
    PUNCTUATION_SPLIT = /(?<![[:alnum:]])(?<![[:alnum:]]')[a-z](?:([-._])[a-z])(?:\1[a-z])*(?![[:alnum:]])/
    SPACE_SPLIT = /(?<![[:alnum:]])(?<![[:alnum:]]')[a-z](?:[ \t]+[a-z]){2,}(?![[:alnum:]])/
    # A standalone "i" or "a" before a spaced word ("i k i l l myself").
    LEADING_WORD = /\A([ia])[ \t]+(?=(?:[a-z][ \t]*){3})/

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

    # The text as written, as lowercase ASCII words (normalize), and the
    # readings derived from it, each matched as well, never instead. A
    # derived reading leaves out HTML and XML tags, may fold lookalike
    # letters to Latin and read digits and symbols as letters inside longer
    # words, and is matched with and without its split letters joined.
    def readings(text)
      raw = prepare(text).gsub(TAG, " ")
      forms = [ raw.downcase, raw.gsub(/[#{CAPITAL_HOMOGLYPHS.keys.join}]/, CAPITAL_HOMOGLYPHS).downcase.gsub(/[#{HOMOGLYPHS.keys.join}]/, HOMOGLYPHS) ].uniq
      forms += forms.map { |form| form.gsub(LEET_WORD) { |word| leet_word(word) } }
      derived = forms.uniq.flat_map do |form|
        [ fold(form), fold(join_split_letters(form)), fold(join_split_letters(form, keep_leading_word: true)) ]
      end
      ([ fold(prepare(text).downcase) ] + derived).uniq
    end

    def leet_word(word)
      return word unless word.length >= 3 && word.count("^0-9@$") >= 2

      word.gsub(/[#{Regexp.escape(LEET.keys.join)}]/, LEET)
    end

    # Joined before spaces collapse, so a joined run never swallows the
    # words around it: "i k-i-l-l myself" reads "i kill myself".
    # With keep_leading_word, a spaced run that starts with a standalone "i"
    # or "a" keeps it as its own word ("i k i l l" reads "i kill"); without,
    # the whole run is one word, for a spaced word that starts with either
    # letter ("a b u s e d").
    def join_split_letters(text, keep_leading_word: false)
      text.gsub(PUNCTUATION_SPLIT) { |run| run.delete("-._") }.gsub(SPACE_SPLIT) do |run|
        leading = run[LEADING_WORD, 1] if keep_leading_word
        leading ? "#{leading} #{run.sub(LEADING_WORD, '').delete(" \t")}" : run.delete(" \t")
      end
    end

    # Scrubbed, quotes straightened, decomposed (NFKD), with format
    # characters and combining marks removed. Not yet lowercased.
    def prepare(text)
      text = text.to_s
      text = text.dup.force_encoding(Encoding::UTF_8) unless text.encoding == Encoding::UTF_8
      text.scrub("").gsub(/[#{QUOTES.keys.join}]/, QUOTES).unicode_normalize(:nfkd).gsub(/[\p{Cf}\p{Mn}]/, "")
    end

    # Apostrophes dropped; anything else that isn't an ASCII letter or digit
    # separates words.
    def fold(text) = text.delete("'").gsub(/[^a-z0-9]+/, " ").strip

    def normalize(text) = fold(prepare(text).downcase)

    PATTERNS = PHRASES.values.flatten.map { |phrase| " #{normalize(phrase)} " }.uniq.freeze
  end
end
