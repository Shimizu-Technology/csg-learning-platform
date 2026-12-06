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
