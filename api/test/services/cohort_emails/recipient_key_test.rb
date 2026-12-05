require "test_helper"

class CohortEmails::RecipientKeyTest < ActiveSupport::TestCase
  KEY_RING_ENV = "COHORT_EMAIL_RECIPIENT_KEY_RING".freeze
  SYNTHETIC_KEYS = { v1: "ab" * 32, v2: "cd" * 32 }.freeze

  setup do
    @original_ring = ENV[KEY_RING_ENV]
    @original_secret_key_base = ENV["SECRET_KEY_BASE"]
  end

  teardown do
    ENV[KEY_RING_ENV] = @original_ring
    ENV["SECRET_KEY_BASE"] = @original_secret_key_base
  end

  def test_m5_recipient_key_ring_rotation_and_secret_key_base_change
    school = School.create!(slug: "key-rotation", name: "Key Rotation School", time_zone: "UTC")
    curriculum = Curriculum.create!(school_id: school.id, name: "Key rotation curriculum")
    cohort = Cohort.create!(school_id: school.id, curriculum: curriculum, name: "Key rotation cohort", start_date: Date.current)
    recipient = User.create!(email: "key-rotation@example.test", clerk_id: "key-rotation")
    occurrence = CohortEmailOccurrence.create!(school: school, cohort: cohort, template_key: "welcome",
      occurrence_key: "entry:welcome", source_kind: "manual", source_key: "request", activation_version: 1, state: "active")
    input = { school_id: school.id, user_id: recipient.id }

    ENV["SECRET_KEY_BASE"] = "original-test-base"
    ENV[KEY_RING_ENV] = { current: "v1", keys: SYNTHETIC_KEYS.slice(:v1) }.to_json
    delivery = CohortEmailRecipientDelivery.create_or_find_planned!(occurrence: occurrence, recipient_user: recipient)
    v1 = CohortEmails::RecipientKey.current_for(**input)
    assert_equal v1, delivery.recipient_key
    delivery.update_columns(recipient_user_id: nil, state: "cancelled", scrubbed: true, created_at: nil, updated_at: nil)

    ENV["SECRET_KEY_BASE"] = "rotated-test-base"
    ENV[KEY_RING_ENV] = { current: "v1", keys: SYNTHETIC_KEYS }.to_json
    assert_equal v1, CohortEmails::RecipientKey.current_for(**input)

    ENV[KEY_RING_ENV] = { current: "v2", keys: SYNTHETIC_KEYS }.to_json
    v2 = CohortEmails::RecipientKey.current_for(**input)
    source = CohortEmails::RecipientKey.source_key_for(school_id: school.id, kind: "first_enrollment", raw_id: 1)
    assert_match(/\Av2:[0-9a-f]{64}\z/, source)
    assert_match(/\Av2:[0-9a-f]{64}\z/, v2)
    refute_equal v1, v2
    assert_equal [ v1, v2 ], CohortEmails::RecipientKey.all_for(**input)

    reused = CohortEmailRecipientDelivery.create_or_find_planned!(occurrence: occurrence, recipient_user: recipient)
    assert_equal [ delivery.id, v1, true, nil ], reused.values_at(:id, :recipient_key, :scrubbed, :recipient_user_id)
    assert_equal 1, CohortEmailRecipientDelivery.where(occurrence: occurrence).count
  end

  test "recipient and source HMACs are scoped, domain separated and recoverable across generations" do
    ring = CohortEmails::RecipientKey.new({ current: "v1", keys: SYNTHETIC_KEYS }.to_json)
    first = ring.current_for(school_id: 12, user_id: 34)
    expected = OpenSSL::HMAC.hexdigest("SHA256", [ SYNTHETIC_KEYS.fetch(:v1) ].pack("H*"), "cohort-email-recipient:v1:s12:u34")
    assert_equal "v1:#{expected}", first
    refute_equal first, ring.current_for(school_id: 13, user_id: 34)
    refute_equal first, ring.current_for(school_id: 12, user_id: 35)

    sources = CohortEmailTriggerEvent::KINDS.map do |kind|
      input = { school_id: 12, kind: kind, raw_id: 34 }
      key = ring.source_key_for(**input)
      digest = OpenSSL::HMAC.hexdigest("SHA256", [ SYNTHETIC_KEYS.fetch(:v1) ].pack("H*"), "cohort-email-source:v1:s12:#{kind}:34")
      assert_equal "v1:#{digest}", key
      assert_equal key, ring.source_key_all_for(**input).first
      assert_match(/\Av2:[0-9a-f]{64}\z/, ring.source_key_all_for(**input).last)
      refute_equal key, ring.source_key_for(**input.merge(school_id: 13))
      key
    end
    assert_equal 5, [ first, *sources ].uniq.size
  end

  test "short or malformed current and verify-only keys fail at load" do
    [ :v1, :v2 ].each do |generation|
      [ "ab" * 31, "a" * 65, "xy" * 32 ].each do |invalid_key|
        ENV[KEY_RING_ENV] = { current: "v1", keys: SYNTHETIC_KEYS.merge(generation => invalid_key) }.to_json
        error = assert_raises(CohortEmails::RecipientKey::InvalidConfiguration) { CohortEmails::RecipientKey.from_env }
        assert_includes error.message, "at least 32 bytes (64 hex characters)"
        refute_includes error.message, invalid_key
      end
    end
  end

  test "all key methods reject each blank input" do
    ring = CohortEmails::RecipientKey.new({ current: "v1", keys: SYNTHETIC_KEYS }.to_json)
    {
      current_for: { school_id: 12, user_id: 34 },
      all_for: { school_id: 12, user_id: 34 },
      source_key_for: { school_id: 12, kind: "first_enrollment", raw_id: 34 },
      source_key_all_for: { school_id: 12, kind: "first_enrollment", raw_id: 34 }
    }.each do |method, input|
      input.each_key do |field|
        [ nil, "", " \t" ].each do |blank|
          assert_raises(ArgumentError) { ring.public_send(method, **input.merge(field => blank)) }
        end
      end
    end
  end

  test "loading the key ring issues no SQL" do
    ENV[KEY_RING_ENV] = { current: "v2", keys: SYNTHETIC_KEYS }.to_json
    queries = []
    listener = ->(*args) { queries << args.last.fetch(:sql) }

    ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
      CohortEmails::RecipientKey.from_env
    end

    assert_empty queries
  end

  test "invalid keyring config fails without printing the supplied value" do
    [ nil, "not-a-config", "[]", '{"current":"v2","keys":{"v1":"ab"}}',
      '{"current":"generation-too-long","keys":{"generation-too-long":"ab"}}',
      '{"current":"v1","keys":{"v1":"not-hex"}}' ].each do |json|
      ENV[KEY_RING_ENV] = json
      error = assert_raises(CohortEmails::RecipientKey::InvalidConfiguration) { CohortEmails::RecipientKey.from_env }
      assert_includes error.message, KEY_RING_ENV
      assert_nil error.cause
      refute_includes error.message, json if json
    end
  end
end
