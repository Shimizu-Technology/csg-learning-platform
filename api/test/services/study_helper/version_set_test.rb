require "test_helper"

class StudyHelper::VersionSetTest < ActiveSupport::TestCase
  test "the running set names the shared client's model and each pinned version" do
    set = StudyHelper::VersionSet.current
    assert_equal StudyHelper::VersionSet::KEYS, set.keys
    assert_equal Ai::AnthropicClient::MODEL_ID, set.fetch("model_id")
    assert_equal StudyHelper::ReplyCheck::VERSION, set.fetch("reply_check_version")
    assert set.values.all? { |value| value.is_a?(String) && value.present? }
    assert_match(/\A[0-9a-f]{64}\z/, StudyHelper::VersionSet.current_digest)
  end

  test "a change to any part changes the digest, and key order doesn't" do
    set = StudyHelper::VersionSet.current
    digests = StudyHelper::VersionSet::KEYS.map { |key| StudyHelper::VersionSet.digest(set.merge(key => "#{set[key]}-next")) }
    assert_equal StudyHelper::VersionSet::KEYS.size, digests.uniq.size
    refute_includes digests, StudyHelper::VersionSet.current_digest
    assert_equal StudyHelper::VersionSet.current_digest, StudyHelper::VersionSet.digest(set.to_a.reverse.to_h.transform_keys(&:to_sym))
  end

  test "normalize accepts only the five parts as short strings" do
    set = StudyHelper::VersionSet.current
    assert_equal set, StudyHelper::VersionSet.normalize(set.transform_keys(&:to_sym))
    assert_nil StudyHelper::VersionSet.normalize(set.except("helper_logic_version"))
    assert_nil StudyHelper::VersionSet.normalize(set.merge("extra" => "1"))
    assert_nil StudyHelper::VersionSet.normalize(set.merge("prompt_version" => 1))
    assert_nil StudyHelper::VersionSet.normalize(set.merge("prompt_version" => " "))
    assert_nil StudyHelper::VersionSet.normalize(set.merge("prompt_version" => "x" * 65))
    assert_nil StudyHelper::VersionSet.normalize("not a set")
    assert_raises(ArgumentError) { StudyHelper::VersionSet.digest({}) }
  end
end
