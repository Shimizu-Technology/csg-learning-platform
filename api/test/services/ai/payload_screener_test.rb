require "test_helper"

class Ai::PayloadScreenerTest < ActiveSupport::TestCase
  test "redacts URLs, secrets, emails, raw IDs, handles, and multi-token full names while keeping normal text" do
    text = <<~TEXT
      Written by Maria Santos (@maria_s, id stu_94821, maria.santos@example.edu).
      Check https://github.com/student/my-repo?tab=readme and ftp://files.example.org/work.zip
      and bare link my-app.netlify.app/dashboard?view=1.
      Keys: sk-ant-api03-abcdefghij1234567890, sk-live-1234567890abcdef1234,
      ghp_1234567890abcdefghij123456, gho_abcdefghij1234567890abcd,
      AKIAIOSFODNN7EXAMPLE,
      eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U,
      Bearer super_secret_bearer_token_123,
      password=supersecretvalue, token="my-secret-token", secret:top_secret_val.
      -----BEGIN CERTIFICATE-----
      MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA
      -----END CERTIFICATE-----
      Code reference: user.name and app.rb stayed readable.
    TEXT

    result = Ai::PayloadScreener.screen(
      segments: [ { id: "answer", label: "Written answer", text: text } ],
      identifier_context: {
        emails: [ "maria.santos@example.edu" ],
        full_names: [ "Maria Santos" ],
        handles: [ "@maria_s" ],
        raw_ids: [ "stu_94821" ]
      }
    )

    assert result.ok?
    assert_empty result.block_reasons
    redacted = result.segments.first[:redacted_text]

    refute_includes redacted, "Maria Santos"
    refute_includes redacted, "maria_s"
    refute_includes redacted, "stu_94821"
    refute_includes redacted, "maria.santos@example.edu"
    refute_includes redacted, "https://github.com"
    refute_includes redacted, "ftp://files.example.org"
    refute_includes redacted, "my-app.netlify.app/dashboard"
    refute_includes redacted, "sk-ant-"
    refute_includes redacted, "sk-live-"
    refute_includes redacted, "ghp_"
    refute_includes redacted, "gho_"
    refute_includes redacted, "AKIAIOSFODNN7EXAMPLE"
    refute_includes redacted, "eyJhbGciOiJIUzI1NiJ9"
    refute_includes redacted, "super_secret_bearer_token_123"
    refute_includes redacted, "supersecretvalue"
    refute_includes redacted, "my-secret-token"
    refute_includes redacted, "top_secret_val"
    refute_includes redacted, "BEGIN CERTIFICATE"

    assert_includes redacted, "[REDACTED_NAME]"
    assert_includes redacted, "[REDACTED_HANDLE]"
    assert_includes redacted, "[REDACTED_ID]"
    assert_includes redacted, "[REDACTED_EMAIL]"
    assert_includes redacted, "[REDACTED_URL]"
    assert_includes redacted, "[REDACTED_SECRET]"
    assert_includes redacted, "Code reference: user.name and app.rb stayed readable."
  end

  test "never indiscriminately redacts single common-name tokens" do
    text = "Maria explained how Grace and Santos solved the loop, whereas Maria Santos signed the footer."

    result = Ai::PayloadScreener.screen(
      segments: [ { id: "answer", label: "Written answer", text: text } ],
      identifier_context: {
        full_names: [ "Maria", "Grace", "Maria Santos" ]
      }
    )

    assert result.ok?
    redacted = result.segments.first[:redacted_text]
    assert_includes redacted, "Maria explained how Grace and Santos solved the loop"
    refute_includes redacted, "Maria Santos"
    assert_includes redacted, "[REDACTED_NAME] signed the footer."
  end

  test "blocks binary control characters, invalid UTF-8, and unredactable secret structures" do
    binary_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: "Hello\x00world" } ]
    )
    assert binary_result.blocked?
    assert_empty binary_result.segments
    assert_includes binary_result.block_reasons, "binary_or_control_payload"

    invalid_utf8 = "bad\xFF\xFEutf8".dup.force_encoding(Encoding::UTF_8)
    utf8_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: invalid_utf8 } ]
    )
    assert utf8_result.blocked?
    assert_empty utf8_result.segments
    assert_includes utf8_result.block_reasons, "invalid_utf8_encoding"

    truncated_pem = "My key:\n-----BEGIN RSA PRIVATE KEY-----\nMIIEpAIBAAKCAQEA..."
    pem_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: truncated_pem } ]
    )
    assert pem_result.blocked?
    assert_empty pem_result.segments
    assert_includes pem_result.block_reasons, "unredactable_secret_structure"

    jwk = '{"kty":"RSA","n":"abc1234567890","e":"AQAB","d":"private_exponent_value_1234567890"}'
    jwk_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: jwk } ]
    )
    assert jwk_result.blocked?
    assert_includes jwk_result.block_reasons, "unredactable_secret_structure"

    reversed_jwk = '{"d":"abcdefghijklmnop","kty":"RSA"}'
    reversed_jwk_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: reversed_jwk } ]
    )
    assert reversed_jwk_result.blocked?
    assert_includes reversed_jwk_result.block_reasons, "unredactable_secret_structure"

    full_private_jwk = '{"p":"prime_p_value_123456","q":"prime_q_value_123456","dp":"dp_exponent_123456","dq":"dq_exponent_123456","qi":"qi_coeff_123456789","kty":"RSA","n":"abc1234567890","e":"AQAB"}'
    full_jwk_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: full_private_jwk } ]
    )
    assert full_jwk_result.blocked?
    assert_includes full_jwk_result.block_reasons, "unredactable_secret_structure"

    public_jwk_plus_other_json = '{"kty":"RSA","n":"abc1234567890","e":"AQAB"} {"p":"paragraph_text_value_12345"}'
    public_jwk_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: public_jwk_plus_other_json } ]
    )
    assert public_jwk_result.ok?
  end

  test "private JWK scanner respects JSON string boundaries and nested object scope" do
    brace_in_string_jwk = '{"kty":"RSA","note":"}","d":"abcdefghijklmnop"}'
    brace_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: brace_in_string_jwk } ]
    )
    assert_equal :blocked, brace_result.status
    assert_includes brace_result.block_reasons, "unredactable_secret_structure"

    nested_with_brace_in_string_jwk = '{"kty":"RSA","meta":{"note":"}"},"d":"abcdefghijklmnop"}'
    nested_blocked_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: nested_with_brace_in_string_jwk } ]
    )
    assert_equal :blocked, nested_blocked_result.status
    assert_includes nested_blocked_result.block_reasons, "unredactable_secret_structure"

    nested_private_field_only = '{"kty":"RSA","nested":{"d":"abcdefghijklmnop"}}'
    nested_ok_result = Ai::PayloadScreener.screen(
      segments: [ { id: "s1", label: "Answer", text: nested_private_field_only } ]
    )
    assert nested_ok_result.ok?
  end

  test "private JWK scanner fails closed on odd quotes, unclosed braces, and backslash-newline before a JWK" do
    samples = {
      "js_odd_quote" => %q(function parse(s) { if (s[0] === '"') { return 1; } const key = {"kty":"EC","crv":"P-256","d":"abcdefghijklmnop"}; }),
      "prose_unclosed_brace_and_quote" => 'Type { and " to start. {"kty":"RSA","d":"abcdefghijklmnop"}',
      "python_quote_before_jwk" => %q({print('say "no')} {"kty":"EC","d":"abcdefghijklmnop"}),
      "backslash_before_newline" => "{\"note\": \"line1\\\nline2\", \"kty\": \"RSA\", \"d\": \"abcdefghijklmnop\"}"
    }

    samples.each do |name, text|
      result = Ai::PayloadScreener.screen(
        segments: [ { id: name, label: "Answer", text: text } ]
      )
      assert_equal :blocked, result.status, "Expected #{name} to fail closed and block"
      assert_includes result.block_reasons, "unredactable_secret_structure"
    end
  end

  test "private JWK scanner handles adversarial repetitive brace, deep nesting, and unclosed quote payloads in linear time" do
    # ~35 KB adversarial payload that triggered O(N^3) DoS in the prior pair-walking scanner.
    crafted_payload = ('"kty":"EC"{' * 3_200) + '"d":"aaaaaaaaaaaa"'
    assert_operator crafted_payload.bytesize, :>=, 30_000

    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = Ai::PayloadScreener.screen(
      segments: [ { id: "adv", label: "Adversarial", text: crafted_payload } ]
    )
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at

    assert_equal :blocked, result.status
    assert_includes result.block_reasons, "unredactable_secret_structure"
    assert_operator elapsed, :<, 0.5, "Expected linear-time scan (< 0.5s), took #{elapsed.round(4)}s"

    # Unclosed escaped-quote flood must fail closed in linear time and never stall.
    unclosed_quote_payload = '{"kty":"RSA"} {"d":"aaaaaaaaaaaa"} {' + ('\"' * 15_000)
    started_unclosed = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    unclosed_result = Ai::PayloadScreener.screen(
      segments: [ { id: "adv2", label: "Adversarial unclosed quote", text: unclosed_quote_payload } ]
    )
    elapsed_unclosed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_unclosed

    assert_equal :blocked, unclosed_result.status
    assert_includes unclosed_result.block_reasons, "unredactable_secret_structure"
    assert_operator elapsed_unclosed, :<, 0.5, "Expected linear-time unclosed-quote scan (< 0.5s), took #{elapsed_unclosed.round(4)}s"

    # Deep `{` nesting DoS payload must fail closed immediately via PRIVATE_JWK_MAX_DEPTH in constant memory.
    deep_nesting_payload = ("{" * 100_000) + '{"kty":"EC","d":"aaaaaaaaaaaa"}'
    started_deep = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    deep_result = Ai::PayloadScreener.screen(
      segments: [ { id: "adv3", label: "Adversarial deep nesting", text: deep_nesting_payload } ]
    )
    elapsed_deep = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_deep

    assert_equal :blocked, deep_result.status
    assert_includes deep_result.block_reasons, "unredactable_secret_structure"
    assert_operator elapsed_deep, :<, 0.5, "Expected constant-memory depth-capped scan (< 0.5s), took #{elapsed_deep.round(4)}s"

    # ~35 KB shallow balanced non-JWK payload exercises the full non-short-circuiting scan path in linear time.
    shallow_balanced_payload = ('{"kty":"EC"}{"d":"aaaaaaaaaaaa"}' * 1_100)
    assert_operator shallow_balanced_payload.bytesize, :>=, 35_000

    started_shallow = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    shallow_result = Ai::PayloadScreener.screen(
      segments: [ { id: "adv4", label: "Adversarial shallow balanced", text: shallow_balanced_payload } ]
    )
    elapsed_shallow = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_shallow

    assert_equal :ok, shallow_result.status
    assert_operator elapsed_shallow, :<, 0.5, "Expected linear-time full scan (< 0.5s), took #{elapsed_shallow.round(4)}s"
  end

  test "redacts quoted JSON credential keys with single or double quotes while preserving surrounding structure" do
    text = <<~TEXT
      Config payload: {"password":"my-secret-value","client_secret": "topsecret","api_key":"api_key_val_999"}
      Single quoted: {'password': 'single-secret-val', 'auth_token'="eq-secret-val"}
      Unquoted: password=unquoted_secret, token="quoted_val", secret:colon_val
    TEXT

    result = Ai::PayloadScreener.screen(
      segments: [ { id: "cfg", label: "Config", text: text } ]
    )
    assert result.ok?
    redacted = result.segments.first[:redacted_text]

    refute_includes redacted, "my-secret-value"
    refute_includes redacted, "topsecret"
    refute_includes redacted, "api_key_val_999"
    refute_includes redacted, "single-secret-val"
    refute_includes redacted, "eq-secret-val"
    refute_includes redacted, "unquoted_secret"
    refute_includes redacted, "quoted_val"
    refute_includes redacted, "colon_val"
    assert_includes redacted, "Config payload: {[REDACTED_SECRET],[REDACTED_SECRET],[REDACTED_SECRET]}"
  end

  test "merges overlapping redaction spans cleanly without leaking URL suffix and preserves reversible position_map" do
    original = "Header: Bearer https://private.example.com/path/to/secret?key=1 — trailing note stays intact."

    result = Ai::PayloadScreener.screen(
      segments: [ { id: "hdr", label: "Header", text: original } ]
    )
    assert result.ok?
    segment = result.segments.first
    redacted = segment[:redacted_text]
    map = segment[:position_map]

    assert_equal "Header: [REDACTED_SECRET] — trailing note stays intact.", redacted
    refute_includes redacted, "://private.example.com"
    refute_includes redacted, "/path/to/secret"

    before_quote = "Header: "
    b_start = redacted.index(before_quote)
    b_end = b_start + before_quote.length
    ob_start, ob_end = Ai::PayloadScreener.map_redacted_span_to_original(map, b_start, b_end)
    assert_equal before_quote, original[ob_start...ob_end]
    assert_equal [ b_start, b_end ], Ai::PayloadScreener.map_original_span_to_redacted(map, ob_start, ob_end)

    after_quote = " — trailing note stays intact."
    a_start = redacted.index(after_quote)
    a_end = a_start + after_quote.length
    oa_start, oa_end = Ai::PayloadScreener.map_redacted_span_to_original(map, a_start, a_end)
    assert_equal after_quote, original[oa_start...oa_end]
    assert_equal [ a_start, a_end ], Ai::PayloadScreener.map_original_span_to_redacted(map, oa_start, oa_end)

    placeholder_start = redacted.index("[REDACTED_SECRET]")
    assert_nil Ai::PayloadScreener.map_redacted_span_to_original(map, placeholder_start, placeholder_start + "[REDACTED_SECRET]".length)
    assert_nil Ai::PayloadScreener.map_redacted_span_to_original(map, b_start, a_end)
  end

  test "position_map deterministically round-trips quotes including multi-byte CHamoru text and rejects redacted spans" do
    original = "Håfa ådai! Email me at test@example.com or visit https://example.org/demo. Si Yu'os ma'åse' for reviewing."

    result = Ai::PayloadScreener.screen(
      segments: [ { id: "answer", label: "Answer", text: original } ]
    )
    assert result.ok?
    segment = result.segments.first
    redacted = segment[:redacted_text]
    map = segment[:position_map]

    # Quote before first redaction (with CHamoru diacritics)
    q1 = "Håfa ådai!"
    r1_start = redacted.index(q1)
    r1_end = r1_start + q1.length
    o1_start, o1_end = Ai::PayloadScreener.map_redacted_span_to_original(map, r1_start, r1_end)
    assert_equal q1, original[o1_start...o1_end]
    assert_equal [ r1_start, r1_end ], Ai::PayloadScreener.map_original_span_to_redacted(map, o1_start, o1_end)

    # Quote between redactions
    q2 = " or visit "
    r2_start = redacted.index(q2)
    r2_end = r2_start + q2.length
    o2_start, o2_end = Ai::PayloadScreener.map_redacted_span_to_original(map, r2_start, r2_end)
    assert_equal q2, original[o2_start...o2_end]

    # Quote after all redactions (with CHamoru glottal stop & diacritic)
    q3 = "Si Yu'os ma'åse' for reviewing."
    r3_start = redacted.index(q3)
    r3_end = r3_start + q3.length
    o3_start, o3_end = Ai::PayloadScreener.map_redacted_span_to_original(map, r3_start, r3_end)
    assert_equal q3, original[o3_start...o3_end]
    assert_equal [ r3_start, r3_end ], Ai::PayloadScreener.map_original_span_to_redacted(map, o3_start, o3_end)

    # Quote touching a redacted placeholder must not map to an original span
    placeholder_start = redacted.index("[REDACTED_EMAIL]")
    assert_nil Ai::PayloadScreener.map_redacted_span_to_original(map, placeholder_start, placeholder_start + 16)
    assert_nil Ai::PayloadScreener.map_redacted_span_to_original(map, r1_start, r3_end)
  end
end
