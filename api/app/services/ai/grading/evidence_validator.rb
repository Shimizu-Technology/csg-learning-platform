require "json"

module Ai
  module Grading
    # Deterministic server-side verification of provider grading output.
    #
    # Enforces:
    # - Known rubric criterion IDs and allowed ratings only
    # - Reversible CRLF -> LF and Unicode -> NFC normalization for exact quote
    #   comparison while preserving case, punctuation, diacritics, and spacing,
    #   and mapping verified spans back to the server's exact original text
    #   (preserving original CHamoru characters/spelling for display)
    # - Strict rejection of invalid bounds, unknown segments, empty quotes,
    #   redaction placeholders, internal elisions ("...", "[...]", "…"),
    #   fabricated quotes, and ambiguous repeated unanchored quotes
    # - External-artifact rule on link submissions: criteria whose evidence kind
    #   is "external_artifact" require verified quotes from "attested_excerpt"
    #   (notes-only support is rejected deterministically)
    # - Full-rubric grade derivation via GradeDeriver (withholding even Redo
    #   when any rubric criterion lacks verified support)
    class EvidenceValidator
      ALLOWED_RATINGS = SubmissionCriterionResult.ratings.keys.freeze
      REDACTION_PLACEHOLDER_REGEX = /\[REDACTED_[A-Z0-9_]+\]/
      ELISION_REGEX = /\[\s*\.\.\.\s*\]|\.\.\.|\u2026/
      FENCED_JSON_REGEX = /\A\s*```(?:json)?\s*\r?\n(.*?)\r?\n```\s*\z/m

      Result = Data.define(
        :status,
        :safe_reason,
        :criterion_ratings,
        :validated_claims,
        :recommended_grade,
        :draft_feedback,
        :validation_outcome
      ) do
        def ready? = status == "ready"
        def insufficient_evidence? = status == "insufficient_evidence"
        def validation_failed? = status == "validation_failed"
      end

      # Holds a reversible normalized view of a screened evidence segment so
      # CRLF -> LF and NFD/NFC differences compare canonically while always
      # mapping verified spans back to exact original server offsets.
      class IndexedSegment
        attr_reader :id, :label, :original_text, :redacted_text, :position_map, :norm_text

        def initialize(segment)
          @id = segment[:id].to_s
          @label = segment[:label].to_s
          @original_text = segment[:original_text].to_s
          @redacted_text = segment[:redacted_text].to_s
          @position_map = Array(segment[:position_map])
          @norm_text, @norm_start_to_red, @norm_end_to_red, @red_starts, @red_ends = build_normalized_index(@redacted_text)
        end

        def redacted_cluster_boundaries?(red_start, red_end)
          @red_starts.include?(red_start) && @red_ends.include?(red_end)
        end

        def map_norm_span_to_original(norm_start, norm_end)
          return nil unless norm_start.is_a?(Integer) && norm_end.is_a?(Integer)
          return nil if norm_start.negative? || norm_end <= norm_start || norm_end > @norm_text.length

          red_start = @norm_start_to_red[norm_start]
          red_end = @norm_end_to_red[norm_end]
          return nil if red_start.nil? || red_end.nil? || red_end <= red_start

          map_redacted_span_to_original(red_start, red_end)
        end

        def map_redacted_span_to_original(red_start, red_end)
          return nil unless red_start.is_a?(Integer) && red_end.is_a?(Integer)
          return nil if red_start.negative? || red_end <= red_start || red_end > @redacted_text.length

          Ai::PayloadScreener.map_redacted_span_to_original(@position_map, red_start, red_end)
        end

        private

        def build_normalized_index(text)
          norm_parts = []
          norm_start_to_red = {}
          norm_end_to_red = {}
          red_starts = Set.new
          red_ends = Set.new

          red_cursor = 0
          norm_cursor = 0

          # Segment by CRLF or extended grapheme cluster so canonical NFC
          # composition stays within each cluster boundary and preserves an
          # exact reversible map to redacted_text character offsets.
          text.scan(/\r\n|\X/) do |cluster|
            red_start = red_cursor
            red_end = red_cursor + cluster.length
            norm_cluster = cluster == "\r\n" ? "\n" : cluster.unicode_normalize(:nfc)
            norm_start = norm_cursor
            norm_end = norm_cursor + norm_cluster.length

            norm_start_to_red[norm_start] = red_start
            norm_end_to_red[norm_end] = red_end
            red_starts << red_start
            red_ends << red_end
            norm_parts << norm_cluster

            red_cursor = red_end
            norm_cursor = norm_end
          end

          [ norm_parts.join, norm_start_to_red, norm_end_to_red, red_starts, red_ends ]
        end
      end

      class << self
        def normalize_text(text)
          text.to_s.gsub("\r\n", "\n").unicode_normalize(:nfc)
        end

        def call(raw_content:, evidence_segments:, submission_type:, config:, criteria:, grading_scale:)
          new(
            raw_content: raw_content,
            evidence_segments: evidence_segments,
            submission_type: submission_type,
            config: config,
            criteria: criteria,
            grading_scale: grading_scale
          ).call
        end
      end

      def initialize(raw_content:, evidence_segments:, submission_type:, config:, criteria:, grading_scale:)
        @raw_content = raw_content
        @indexed_segments = Array(evidence_segments).each_with_object({}) do |seg, map|
          indexed = IndexedSegment.new(seg)
          map[indexed.id] = indexed
        end
        @submission_type = submission_type.to_s
        @config = config
        @criteria = Array(criteria)
        @criteria_by_id = @criteria.index_by(&:id)
        @grading_scale = grading_scale.to_s
        @link_submission = EligibilityChecker::LINK_SUBMISSION_TYPES.include?(@submission_type)

        @some_evidence_unverified = false
        @dropped_quote_count = 0
        @dropped_claim_count = 0
        @dropped_rating_count = 0
        @dropped_feedback_sentence_count = 0
        @rejection_reasons = []
      end

      def call
        parsed = parse_provider_json(@raw_content)
        unless parsed.is_a?(Hash) && parsed["criterion_ratings"].is_a?(Array)
          return validation_failed("invalid_provider_json")
        end

        verified_ratings = []
        verified_ratings_by_id = {}
        validated_claims = []
        duplicate_criterion_ids = detect_duplicate_criterion_ids(parsed["criterion_ratings"])

        parsed["criterion_ratings"].each do |raw_entry|
          unless raw_entry.is_a?(Hash)
            record_dropped_rating("invalid_criterion_entry")
            next
          end

          criterion_id = parse_positive_integer(raw_entry["criterion_id"])
          criterion = criterion_id && @criteria_by_id[criterion_id]
          unless criterion
            record_dropped_rating("unknown_criterion_id")
            next
          end

          if duplicate_criterion_ids.include?(criterion.id)
            record_dropped_rating("duplicate_criterion_id")
            next
          end

          rating = raw_entry["rating"]
          unless rating.is_a?(String) && ALLOWED_RATINGS.include?(rating)
            record_dropped_rating("invalid_rating")
            next
          end

          raw_claims = raw_entry["claims"]
          unless raw_claims.is_a?(Array) && raw_claims.any?
            record_dropped_rating("missing_claims")
            next
          end

          evidence_kind = @config ? @config.evidence_kind_for(criterion.id) : AiGradingExerciseConfig::DEFAULT_EVIDENCE_KIND
          require_excerpt = requires_attested_excerpt?(evidence_kind: evidence_kind)
          criterion_claims = validate_claims(
            raw_claims: raw_claims,
            criterion_id: criterion.id,
            require_attested_excerpt: require_excerpt
          )

          if criterion_claims.empty?
            record_dropped_rating(require_excerpt ? "external_artifact_requires_attested_excerpt" : "no_verified_claims")
            next
          end

          criterion_quotes = criterion_claims.flat_map { |claim| claim["quotes"] }

          verified_ratings_by_id[criterion.id] = rating
          validated_claims.concat(criterion_claims)
          verified_ratings << {
            "criterion_id" => criterion.id,
            "criterion_title" => criterion.title.to_s,
            "rating" => rating,
            "evidence_kind" => evidence_kind,
            "quotes" => criterion_quotes
          }
        end

        # Order verified criterion ratings deterministically by rubric order.
        criterion_order = @criteria.each_with_index.to_h { |crit, idx| [ crit.id, idx ] }
        verified_ratings.sort_by! { |entry| criterion_order.fetch(entry["criterion_id"], Float::INFINITY) }

        draft_feedback = validate_draft_feedback(
          parsed: parsed,
          verified_ratings_by_id: verified_ratings_by_id
        )

        grade_result = GradeDeriver.call(
          grading_scale: @grading_scale,
          criteria: @criteria,
          verified_ratings_by_criterion_id: verified_ratings_by_id
        )

        outcome = {
          "some_evidence_unverified" => @some_evidence_unverified,
          "verified_criterion_count" => verified_ratings.size,
          "total_criterion_count" => @criteria.size,
          "missing_criterion_ids" => grade_result.missing_criterion_ids,
          "verified_claim_count" => validated_claims.size,
          "dropped_claim_count" => @dropped_claim_count,
          "dropped_quote_count" => @dropped_quote_count,
          "dropped_rating_count" => @dropped_rating_count,
          "dropped_feedback_sentence_count" => @dropped_feedback_sentence_count,
          "rejection_reasons" => @rejection_reasons.uniq.sort,
          "rejection_reason_counts" => @rejection_reasons.tally.sort.to_h
        }

        safe_reason = grade_result.ready? ? nil : "incomplete_verified_rubric_evidence"

        Result.new(
          status: grade_result.status,
          safe_reason: safe_reason,
          criterion_ratings: verified_ratings,
          validated_claims: validated_claims,
          recommended_grade: grade_result.recommended_grade,
          draft_feedback: draft_feedback,
          validation_outcome: outcome
        )
      end

      private

      def detect_duplicate_criterion_ids(raw_entries)
        counts = Hash.new(0)
        raw_entries.each do |raw_entry|
          next unless raw_entry.is_a?(Hash)

          cid = parse_positive_integer(raw_entry["criterion_id"])
          counts[cid] += 1 if cid && @criteria_by_id.key?(cid)
        end
        counts.select { |_id, count| count > 1 }.keys.to_set
      end

      def validate_claims(raw_claims:, criterion_id:, require_attested_excerpt: false)
        verified = []

        raw_claims.each do |raw_claim|
          unless raw_claim.is_a?(Hash)
            record_dropped_claim("invalid_claim_entry")
            next
          end

          claim_text = sanitize_text(raw_claim["claim"])
          if claim_text.nil?
            record_dropped_claim("empty_claim")
            next
          end

          raw_quotes = raw_claim["quotes"]
          unless raw_quotes.is_a?(Array) && raw_quotes.any?
            record_dropped_claim("missing_claim_quotes")
            next
          end

          verified_quotes = validate_quotes(raw_quotes)
          if verified_quotes.empty?
            record_dropped_claim("unverified_claim")
            next
          end

          if require_attested_excerpt
            excerpt_quotes, non_excerpt_quotes = verified_quotes.partition { |quote| quote["segment_id"] == "attested_excerpt" }
            if non_excerpt_quotes.any?
              @some_evidence_unverified = true
              @dropped_quote_count += non_excerpt_quotes.size
              @rejection_reasons << "external_artifact_requires_attested_excerpt"
            end
            if excerpt_quotes.empty?
              record_dropped_claim("external_artifact_requires_attested_excerpt")
              next
            end
            verified_quotes = excerpt_quotes
          end

          verified << {
            "criterion_id" => criterion_id,
            "claim" => claim_text,
            "quotes" => verified_quotes
          }
        end

        verified
      end

      def validate_draft_feedback(parsed:, verified_ratings_by_id:)
        if parsed.key?("draft_feedback") && !parsed.key?("draft_feedback_sentences")
          # Raw ungrounded draft feedback strings are never accepted.
          @some_evidence_unverified = true
          @dropped_feedback_sentence_count += 1
          @rejection_reasons << "ungrounded_draft_feedback"
          return nil
        end

        raw_sentences = parsed["draft_feedback_sentences"]
        return nil unless raw_sentences.is_a?(Array) && raw_sentences.any?

        kept_sentences = []
        raw_sentences.each do |raw_item|
          unless raw_item.is_a?(Hash)
            record_dropped_feedback("invalid_feedback_sentence")
            next
          end

          sentence_text = sanitize_text(raw_item["sentence"])
          if sentence_text.nil?
            record_dropped_feedback("empty_feedback_sentence")
            next
          end

          crit_id = nil
          if raw_item.key?("criterion_id") && !raw_item["criterion_id"].nil?
            crit_id = parse_positive_integer(raw_item["criterion_id"])
            unless crit_id && verified_ratings_by_id.key?(crit_id)
              record_dropped_feedback("feedback_criterion_unverified")
              next
            end
            evidence_kind = @config ? @config.evidence_kind_for(crit_id) : AiGradingExerciseConfig::DEFAULT_EVIDENCE_KIND
          else
            evidence_kind = nil
          end

          raw_quotes = raw_item["quotes"]
          unless raw_quotes.is_a?(Array) && raw_quotes.any?
            record_dropped_feedback("missing_feedback_quotes")
            next
          end

          verified_quotes = validate_quotes(raw_quotes)
          if verified_quotes.empty?
            record_dropped_feedback("unverified_feedback_sentence")
            next
          end

          if evidence_kind && external_artifact_missing_excerpt?(evidence_kind: evidence_kind, quotes: verified_quotes)
            record_dropped_feedback("external_artifact_requires_attested_excerpt")
            next
          end

          if @link_submission && crit_id.nil? && verified_quotes.none? { |quote| quote["segment_id"] == "attested_excerpt" }
            record_dropped_feedback("link_feedback_requires_criterion_or_excerpt")
            next
          end

          kept_sentences << sentence_text
        end

        kept_sentences.any? ? kept_sentences.join(" ") : nil
      end

      def validate_quotes(raw_quotes)
        verified = []

        raw_quotes.each do |raw_quote|
          result = verify_single_quote(raw_quote)
          if result[:ok]
            verified << result[:quote]
          else
            @some_evidence_unverified = true
            @dropped_quote_count += 1
            @rejection_reasons << result[:reason]
          end
        end

        verified
      end

      def verify_single_quote(raw_quote)
        return { ok: false, reason: "invalid_quote_entry" } unless raw_quote.is_a?(Hash)

        segment_id = raw_quote["segment_id"].to_s
        segment = @indexed_segments[segment_id]
        return { ok: false, reason: "unknown_segment_id" } unless segment

        quote_text = raw_quote["quote"]
        return { ok: false, reason: "empty_quote" } unless quote_text.is_a?(String) && quote_text.valid_encoding? && !quote_text.strip.empty?
        return { ok: false, reason: "redaction_placeholder_in_quote" } if REDACTION_PLACEHOLDER_REGEX.match?(quote_text)
        return { ok: false, reason: "elision_in_quote" } if ELISION_REGEX.match?(quote_text)

        quote_norm = self.class.normalize_text(quote_text)
        return { ok: false, reason: "empty_quote" } if quote_norm.strip.empty?

        has_start = raw_quote.key?("start") && !raw_quote["start"].nil?
        has_end = raw_quote.key?("end") && !raw_quote["end"].nil?

        orig_span = if has_start || has_end
          return { ok: false, reason: "invalid_bounds" } unless has_start && has_end

          resolve_with_bounds(
            segment: segment,
            quote_norm: quote_norm,
            raw_start: raw_quote["start"],
            raw_end: raw_quote["end"]
          )
        else
          raw_anchor = raw_quote["anchor"]
          if raw_anchor.is_a?(String) && !raw_anchor.strip.empty?
            resolve_with_anchor(segment: segment, quote_norm: quote_norm, raw_anchor: raw_anchor)
          else
            resolve_unanchored(segment: segment, quote_norm: quote_norm)
          end
        end

        return orig_span unless orig_span[:ok]

        orig_start, orig_end = orig_span[:span]
        server_quote = segment.original_text[orig_start...orig_end]
        return { ok: false, reason: "invalid_mapped_span" } if server_quote.nil? || server_quote.empty?

        {
          ok: true,
          quote: {
            "segment_id" => segment.id,
            "segment_label" => segment.label,
            "quote" => server_quote,
            "start" => orig_start,
            "end" => orig_end
          }
        }
      end

      def resolve_with_bounds(segment:, quote_norm:, raw_start:, raw_end:)
        unless raw_start.is_a?(Integer) && raw_end.is_a?(Integer) && raw_start >= 0 && raw_end > raw_start
          return { ok: false, reason: "invalid_bounds" }
        end

        # 1. Exact bounds against redacted_text (the text sent to provider),
        #    requiring grapheme/CRLF cluster boundaries so combining diacritics
        #    cannot be sliced in half.
        if raw_end <= segment.redacted_text.length && segment.redacted_cluster_boundaries?(raw_start, raw_end)
          red_slice = segment.redacted_text[raw_start...raw_end]
          if self.class.normalize_text(red_slice) == quote_norm
            mapped = segment.map_redacted_span_to_original(raw_start, raw_end)
            return mapped ? { ok: true, span: mapped } : { ok: false, reason: "span_intersects_redaction" }
          end
        end

        # 2. Exact bounds against CRLF->LF + NFC normalized text.
        if raw_end <= segment.norm_text.length
          norm_slice = segment.norm_text[raw_start...raw_end]
          if norm_slice == quote_norm
            mapped = segment.map_norm_span_to_original(raw_start, raw_end)
            return mapped ? { ok: true, span: mapped } : { ok: false, reason: "span_intersects_redaction" }
          end
        end

        { ok: false, reason: "bounds_mismatch" }
      end

      def resolve_with_anchor(segment:, quote_norm:, raw_anchor:)
        return { ok: false, reason: "invalid_anchor" } unless raw_anchor.valid_encoding?
        return { ok: false, reason: "redaction_placeholder_in_quote" } if REDACTION_PLACEHOLDER_REGEX.match?(raw_anchor)
        return { ok: false, reason: "elision_in_quote" } if ELISION_REGEX.match?(raw_anchor)

        anchor_norm = self.class.normalize_text(raw_anchor)
        return { ok: false, reason: "invalid_anchor" } if anchor_norm.strip.empty?

        # Case 1: anchor is a surrounding snippet containing the quote exactly once.
        quote_in_anchor = find_all_occurrences(anchor_norm, quote_norm)
        if quote_in_anchor.length == 1
          anchor_matches = find_all_occurrences(segment.norm_text, anchor_norm)
          return { ok: false, reason: "ambiguous_or_missing_anchor" } unless anchor_matches.length == 1

          norm_start = anchor_matches.first + quote_in_anchor.first
          norm_end = norm_start + quote_norm.length
          mapped = segment.map_norm_span_to_original(norm_start, norm_end)
          return mapped ? { ok: true, span: mapped } : { ok: false, reason: "span_intersects_redaction" }
        elsif quote_in_anchor.length > 1
          return { ok: false, reason: "ambiguous_anchor" }
        end

        # Case 2: anchor is the exact prefix immediately preceding the quote.
        combined = anchor_norm + quote_norm
        combined_matches = find_all_occurrences(segment.norm_text, combined)
        return { ok: false, reason: "ambiguous_or_missing_anchor" } unless combined_matches.length == 1

        norm_start = combined_matches.first + anchor_norm.length
        norm_end = norm_start + quote_norm.length
        mapped = segment.map_norm_span_to_original(norm_start, norm_end)
        mapped ? { ok: true, span: mapped } : { ok: false, reason: "span_intersects_redaction" }
      end

      def resolve_unanchored(segment:, quote_norm:)
        matches = find_all_occurrences(segment.norm_text, quote_norm)
        return { ok: false, reason: "fabricated_quote" } if matches.empty?
        return { ok: false, reason: "ambiguous_unanchored_quote" } if matches.length > 1

        norm_start = matches.first
        norm_end = norm_start + quote_norm.length
        mapped = segment.map_norm_span_to_original(norm_start, norm_end)
        mapped ? { ok: true, span: mapped } : { ok: false, reason: "span_intersects_redaction" }
      end

      def find_all_occurrences(haystack, needle)
        positions = []
        return positions if needle.empty?

        cursor = 0
        while (idx = haystack.index(needle, cursor))
          positions << idx
          cursor = idx + 1
        end
        positions
      end

      def requires_attested_excerpt?(evidence_kind:)
        @link_submission && evidence_kind == "external_artifact"
      end

      def external_artifact_missing_excerpt?(evidence_kind:, quotes:)
        return false unless requires_attested_excerpt?(evidence_kind: evidence_kind)

        quotes.none? { |quote| quote["segment_id"] == "attested_excerpt" }
      end

      def parse_provider_json(raw)
        return nil unless raw.is_a?(String) && raw.valid_encoding?

        trimmed = raw.strip
        return nil if trimmed.empty?

        candidate = if (match = FENCED_JSON_REGEX.match(trimmed))
          match[1].strip
        else
          trimmed
        end

        parsed = JSON.parse(candidate)
        parsed.is_a?(Hash) ? parsed : nil
      rescue JSON::ParserError
        nil
      end

      def parse_positive_integer(value)
        return value if value.is_a?(Integer) && value.positive?
        return value.to_i if value.is_a?(String) && value.match?(/\A[1-9]\d*\z/)

        nil
      end

      def sanitize_text(value)
        return nil unless value.is_a?(String) && value.valid_encoding?

        trimmed = value.strip
        return nil if trimmed.empty?
        return nil if REDACTION_PLACEHOLDER_REGEX.match?(trimmed)

        trimmed
      end

      def record_dropped_rating(reason)
        @some_evidence_unverified = true
        @dropped_rating_count += 1
        @rejection_reasons << reason
      end

      def record_dropped_claim(reason)
        @some_evidence_unverified = true
        @dropped_claim_count += 1
        @rejection_reasons << reason
      end

      def record_dropped_feedback(reason)
        @some_evidence_unverified = true
        @dropped_feedback_sentence_count += 1
        @rejection_reasons << reason
      end

      def validation_failed(reason)
        Result.new(
          status: "validation_failed",
          safe_reason: reason,
          criterion_ratings: [],
          validated_claims: [],
          recommended_grade: nil,
          draft_feedback: nil,
          validation_outcome: {
            "some_evidence_unverified" => true,
            "verified_criterion_count" => 0,
            "total_criterion_count" => @criteria.size,
            "missing_criterion_ids" => @criteria.map(&:id),
            "verified_claim_count" => 0,
            "dropped_claim_count" => 0,
            "dropped_quote_count" => 0,
            "dropped_rating_count" => 0,
            "dropped_feedback_sentence_count" => 0,
            "rejection_reasons" => [ reason ],
            "rejection_reason_counts" => { reason => 1 }
          }
        )
      end
    end
  end
end
