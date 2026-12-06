require "strscan"

module Ai
  # Feature-neutral deterministic payload screener.
  # Redacts URLs, credentials/secrets, emails, raw IDs, handles, and safe
  # multi-token full names while keeping a deterministic, reversible
  # character-offset position_map per segment.
  class PayloadScreener
    Result = Data.define(:status, :segments, :redactions, :block_reasons) do
      def ok? = status == :ok
      def blocked? = status == :blocked
    end

    CATEGORY_PRIORITY = {
      secret: 0,
      url: 1,
      email: 2,
      raw_id: 3,
      handle: 4,
      full_name: 5
    }.freeze

    PLACEHOLDERS = {
      secret: "[REDACTED_SECRET]",
      url: "[REDACTED_URL]",
      email: "[REDACTED_EMAIL]",
      raw_id: "[REDACTED_ID]",
      handle: "[REDACTED_HANDLE]",
      full_name: "[REDACTED_NAME]"
    }.freeze

    # Allow \t (0x09), \n (0x0A), \r (0x0D); block NUL and other C0/DEL control bytes.
    CONTROL_CHAR_REGEX = /[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/

    COMPLETE_PEM_REGEX = /-----BEGIN [A-Z0-9 ]+-----[\s\S]*?-----END [A-Z0-9 ]+-----/
    UNCLOSED_PEM_SECRET_HEADER_REGEX = /-----BEGIN [A-Z0-9 ]*(?:PRIVATE|SECRET|RSA|DSA|EC|OPENSSH|PGP)[^-\r\n]*-----/
    JWK_KTY_REGEX = /"kty"\s*:\s*"(?:RSA|EC|OKP)"/i
    JWK_PRIVATE_FIELD_REGEX = /"(?:d|p|q|dp|dq|qi)"\s*:\s*"[A-Za-z0-9_-]{10,}"/i
    JWK_KTY_VALUE_REGEX = /\A(?:RSA|EC|OKP)\z/i
    JWK_PRIVATE_KEY_NAME_REGEX = /\A(?:d|p|q|dp|dq|qi)\z/i
    JWK_PRIVATE_VALUE_REGEX = /\A[A-Za-z0-9_-]{10,}\z/
    JSON_STRING_REGEX = /"(?:[^"\\\r\n]++|\\[^\r\n])*+"/
    PRIVATE_JWK_MAX_DEPTH = 64

    SECRET_KEY_NAMES = "password|passwd|pwd|token|secret|api_key|apikey|access_token|refresh_token|client_secret|auth_token"

    SECRET_REGEXES = [
      COMPLETE_PEM_REGEX,
      /\bsk-ant-[A-Za-z0-9_\-]{10,}\b/,
      /\bsk-(?:live|test|proj)?-?[A-Za-z0-9_\-]{16,}\b/,
      /\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{20,}\b/,
      /\bgithub_pat_[A-Za-z0-9_]{20,}\b/,
      /\bAKIA[0-9A-Z]{16}\b/,
      /\beyJ[A-Za-z0-9_\-]{8,}\.eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\b/,
      /\bBearer\s+[A-Za-z0-9\-._~+\/]+=*/i,
      /(?:"(?:#{SECRET_KEY_NAMES})"|'(?:#{SECRET_KEY_NAMES})'|\b(?:#{SECRET_KEY_NAMES}))\s*[:=]\s*(?:"[^"\r\n]{1,200}"|'[^'\r\n]{1,200}'|[^\s,;'"`]{4,200})/i
    ].freeze

    SCHEME_URL_REGEX = %r{\b(?:https?|ftp)://[^\s<>()\[\]"'`]+}i
    BARE_DOMAIN_URL_REGEX = %r{(?<![A-Za-z0-9_@/.])(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:com|org|net|edu|gov|io|dev|app|ai|co|me|gg|sh|xyz|info|biz|us|uk|ca|au|jp|de|fr)(?:/[^\s<>()\[\]"'`]+|\?[^\s<>()\[\]"'`]+)}i
    EMAIL_REGEX = /\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b/

    TRAILING_URL_PUNCTUATION = [ ".", ",", ";", ":", "!", "?", ")", "]" ].freeze

    def self.screen(segments:, identifier_context: {})
      new(segments: segments, identifier_context: identifier_context).screen
    end

    # Maps a contiguous span [redacted_start, redacted_end) inside redacted_text
    # back to exact [original_start, original_end) offsets in the original text.
    # Returns nil if the span is invalid or intersects any redacted placeholder.
    def self.map_redacted_span_to_original(position_map, redacted_start, redacted_end)
      return nil unless redacted_start.is_a?(Integer) && redacted_end.is_a?(Integer)
      return nil if redacted_start.negative? || redacted_end < redacted_start

      if redacted_start == redacted_end
        entry = position_map.find do |part|
          part[:kind] == :original && redacted_start >= part[:redacted_start] && redacted_start <= part[:redacted_end]
        end
        return nil unless entry

        offset = entry[:original_start] + (redacted_start - entry[:redacted_start])
        return [ offset, offset ]
      end

      entry = position_map.find do |part|
        part[:kind] == :original && redacted_start >= part[:redacted_start] && redacted_end <= part[:redacted_end]
      end
      return nil unless entry

      delta = redacted_start - entry[:redacted_start]
      orig_start = entry[:original_start] + delta
      orig_end = orig_start + (redacted_end - redacted_start)
      [ orig_start, orig_end ]
    end

    # Maps a contiguous span [original_start, original_end) inside original text
    # forward to exact [redacted_start, redacted_end) offsets in redacted_text.
    # Returns nil if the span intersects any redacted region.
    def self.map_original_span_to_redacted(position_map, original_start, original_end)
      return nil unless original_start.is_a?(Integer) && original_end.is_a?(Integer)
      return nil if original_start.negative? || original_end < original_start

      entry = position_map.find do |part|
        part[:kind] == :original && original_start >= part[:original_start] && original_end <= part[:original_end]
      end
      return nil unless entry

      delta = original_start - entry[:original_start]
      red_start = entry[:redacted_start] + delta
      red_end = red_start + (original_end - original_start)
      [ red_start, red_end ]
    end

    def initialize(segments:, identifier_context: {})
      @segments = segments
      @identifier_context = identifier_context.is_a?(Hash) ? identifier_context : {}
    end

    def screen
      unless @segments.is_a?(Array)
        return Result.new(status: :blocked, segments: [], redactions: [], block_reasons: [ "unparseable_payload" ])
      end

      block_reasons = []
      screened_segments = []
      all_redactions = []

      @segments.each do |segment|
        unless segment.is_a?(Hash)
          block_reasons << "unparseable_payload"
          next
        end

        segment_id = segment[:id] || segment["id"]
        label = segment[:label] || segment["label"]
        text = segment.key?(:text) ? segment[:text] : segment["text"]

        if text.nil?
          screened_segments << { id: segment_id, label: label, redacted_text: "", position_map: [] }
          next
        end

        unless text.is_a?(String)
          block_reasons << "unparseable_payload"
          next
        end

        segment_block_reasons = detect_block_reasons(text)
        if segment_block_reasons.any?
          block_reasons.concat(segment_block_reasons)
          next
        end

        redacted_text, position_map, redactions = redact_segment(segment_id, text)
        screened_segments << {
          id: segment_id,
          label: label,
          redacted_text: redacted_text,
          position_map: position_map
        }
        all_redactions.concat(redactions)
      end

      if block_reasons.any?
        Result.new(status: :blocked, segments: [], redactions: [], block_reasons: block_reasons.uniq)
      else
        Result.new(status: :ok, segments: screened_segments, redactions: all_redactions, block_reasons: [])
      end
    end

    private

    def detect_block_reasons(text)
      reasons = []
      unless text.valid_encoding?
        reasons << "invalid_utf8_encoding"
        return reasons
      end

      utf8 = text.encoding == Encoding::UTF_8 ? text : text.encode(Encoding::UTF_8)
      reasons << "binary_or_control_payload" if utf8.match?(CONTROL_CHAR_REGEX)

      # Remove complete PEM blocks before checking for truncated/unclosed PEM private key headers.
      without_complete_pem = utf8.gsub(COMPLETE_PEM_REGEX, "")
      if without_complete_pem.match?(UNCLOSED_PEM_SECRET_HEADER_REGEX) || contains_private_jwk?(utf8)
        reasons << "unredactable_secret_structure"
      end

      reasons
    rescue Encoding::UndefinedConversionError, Encoding::InvalidByteSequenceError
      [ "invalid_utf8_encoding" ]
    end

    def contains_private_jwk?(text)
      return false unless text.match?(JWK_KTY_REGEX) && text.match?(JWK_PRIVATE_FIELD_REGEX)

      scanner = StringScanner.new(text)
      stack = []

      until scanner.eos?
        if stack.empty?
          break unless scanner.skip_until(/\{/)
          return true if stack.length >= PRIVATE_JWK_MAX_DEPTH

          stack << { has_kty: false, has_priv: false, last_key: nil, expect_value_for: nil }
          next
        end

        scanner.skip(/\s+/)
        break if scanner.eos?

        top = stack.last
        case scanner.peek(1)
        when "{"
          scanner.getch
          return true if stack.length >= PRIVATE_JWK_MAX_DEPTH

          top[:last_key] = nil
          top[:expect_value_for] = nil
          stack << { has_kty: false, has_priv: false, last_key: nil, expect_value_for: nil }
        when "}"
          scanner.getch
          stack.pop
          stack.last[:expect_value_for] = nil if stack.any?
        when ":"
          scanner.getch
          if top[:last_key]
            top[:expect_value_for] = top[:last_key]
            top[:last_key] = nil
          end
        when ","
          scanner.getch
          top[:last_key] = nil
          top[:expect_value_for] = nil
        when '"'
          matched = scanner.scan(JSON_STRING_REGEX)
          # Fail closed when a string is unclosed on its line or malformed
          # (e.g., odd quotes in code/prose or backslash before newline), since
          # the pre-filter already proved both kty and private JWK fields exist.
          return true unless matched

          val = matched[1..-2]
          if (key = top[:expect_value_for])
            if key.casecmp?("kty") && val.match?(JWK_KTY_VALUE_REGEX)
              top[:has_kty] = true
            elsif key.match?(JWK_PRIVATE_KEY_NAME_REGEX) && val.match?(JWK_PRIVATE_VALUE_REGEX)
              top[:has_priv] = true
            end
            top[:expect_value_for] = nil
            return true if top[:has_kty] && top[:has_priv]
          else
            top[:last_key] = val
          end
        else
          scanner.skip(/[^"{}:,\s]+/) || scanner.getch
          top[:last_key] = nil
          top[:expect_value_for] = nil
        end
      end

      stack.any?
    end

    def redact_segment(segment_id, text)
      candidates = collect_candidates(text)
      accepted = resolve_overlaps(candidates)

      redacted_parts = []
      position_map = []
      redactions = []
      orig_cursor = 0
      red_cursor = 0

      accepted.each do |span|
        if span[:start] > orig_cursor
          unchanged = text[orig_cursor...span[:start]]
          redacted_parts << unchanged
          position_map << {
            kind: :original,
            original_start: orig_cursor,
            original_end: span[:start],
            redacted_start: red_cursor,
            redacted_end: red_cursor + unchanged.length
          }
          red_cursor += unchanged.length
        end

        placeholder = PLACEHOLDERS.fetch(span[:category])
        redacted_parts << placeholder
        position_map << {
          kind: :redacted,
          category: span[:category],
          original_start: span[:start],
          original_end: span[:end],
          redacted_start: red_cursor,
          redacted_end: red_cursor + placeholder.length
        }
        redactions << {
          segment_id: segment_id,
          category: span[:category],
          start: span[:start],
          end: span[:end]
        }
        red_cursor += placeholder.length
        orig_cursor = span[:end]
      end

      if orig_cursor < text.length
        tail = text[orig_cursor..]
        redacted_parts << tail
        position_map << {
          kind: :original,
          original_start: orig_cursor,
          original_end: text.length,
          redacted_start: red_cursor,
          redacted_end: red_cursor + tail.length
        }
      end

      [ redacted_parts.join, position_map, redactions ]
    end

    def collect_candidates(text)
      candidates = []

      SECRET_REGEXES.each do |regex|
        scan_matches(text, regex) do |start_idx, end_idx|
          candidates << { category: :secret, start: start_idx, end: end_idx }
        end
      end

      [ SCHEME_URL_REGEX, BARE_DOMAIN_URL_REGEX ].each do |regex|
        scan_matches(text, regex) do |start_idx, end_idx|
          trimmed_end = trim_trailing_url_punctuation(text, start_idx, end_idx)
          candidates << { category: :url, start: start_idx, end: trimmed_end } if trimmed_end > start_idx
        end
      end

      scan_matches(text, EMAIL_REGEX) do |start_idx, end_idx|
        candidates << { category: :email, start: start_idx, end: end_idx }
      end

      context_values(:emails).each do |email|
        next if email.length < 3

        regex = /(?<![A-Za-z0-9._%+\-])#{Regexp.escape(email)}(?![A-Za-z0-9._%+\-])/i
        scan_matches(text, regex) do |start_idx, end_idx|
          candidates << { category: :email, start: start_idx, end: end_idx }
        end
      end

      context_values(:raw_ids).each do |raw_id|
        next if raw_id.length < 3

        regex = /(?<![A-Za-z0-9_])#{Regexp.escape(raw_id)}(?![A-Za-z0-9_])/
        scan_matches(text, regex) do |start_idx, end_idx|
          candidates << { category: :raw_id, start: start_idx, end: end_idx }
        end
      end

      context_values(:handles).each do |raw_handle|
        normalized = raw_handle.delete_prefix("@").strip
        next if normalized.length < 2

        regex = /(?<![A-Za-z0-9_])@?#{Regexp.escape(normalized)}(?![A-Za-z0-9_])/i
        scan_matches(text, regex) do |start_idx, end_idx|
          candidates << { category: :handle, start: start_idx, end: end_idx }
        end
      end

      context_values(:full_names).each do |full_name|
        tokens = full_name.split(/\s+/).reject(&:empty?)
        # Require at least two tokens so single common first/last names are never indiscriminately redacted.
        next if tokens.size < 2
        next if tokens.join.length < 4

        pattern = tokens.map { |token| Regexp.escape(token) }.join('\s+')
        regex = /(?<![\p{L}\p{M}])#{pattern}(?![\p{L}\p{M}])/i
        scan_matches(text, regex) do |start_idx, end_idx|
          candidates << { category: :full_name, start: start_idx, end: end_idx }
        end
      end

      candidates
    end

    def resolve_overlaps(candidates)
      ordered = candidates.sort_by do |span|
        [ span[:start], -(span[:end] - span[:start]), CATEGORY_PRIORITY.fetch(span[:category]) ]
      end

      accepted = []
      ordered.each do |span|
        if accepted.empty? || span[:start] >= accepted.last[:end]
          accepted << span.dup
        else
          prev = accepted.last
          merged_category = if CATEGORY_PRIORITY.fetch(span[:category]) < CATEGORY_PRIORITY.fetch(prev[:category])
            span[:category]
          else
            prev[:category]
          end
          accepted[-1] = {
            category: merged_category,
            start: prev[:start],
            end: [ prev[:end], span[:end] ].max
          }
        end
      end
      accepted
    end

    def scan_matches(text, regex)
      pos = 0
      while (match = regex.match(text, pos))
        start_idx = match.begin(0)
        end_idx = match.end(0)
        yield start_idx, end_idx if end_idx > start_idx
        pos = [ end_idx, pos + 1 ].max
      end
    end

    def trim_trailing_url_punctuation(text, start_idx, end_idx)
      cursor = end_idx
      while cursor > start_idx
        char = text[cursor - 1]
        break unless TRAILING_URL_PUNCTUATION.include?(char)

        slice = text[start_idx...cursor]
        break if char == ")" && slice.count("(") >= slice.count(")")
        break if char == "]" && slice.count("[") >= slice.count("]")

        cursor -= 1
      end
      cursor
    end

    def context_values(key)
      raw = @identifier_context[key] || @identifier_context[key.to_s]
      Array(raw).filter_map do |value|
        next unless value.is_a?(String) || value.is_a?(Integer)

        stripped = value.to_s.strip
        stripped unless stripped.empty?
      end.uniq
    end
  end
end
