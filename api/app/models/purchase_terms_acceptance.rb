require "digest"

# Encapsulates course purchase terms versioning and recorded buyer acceptance.
# Kept as one small JSON structure on CoursePurchase#purchase_terms_acceptance
# so a later payment-attempt table (#850) can move it without reshaping callers.
class PurchaseTermsAcceptance
  VERSION_PREFIX = "pt-".freeze
  MAX_TEXT_LENGTH = 20_000

  def self.normalize_text(text)
    text.to_s.gsub(/\r\n?/, "\n").strip.presence
  end

  def self.digest_for(text)
    normalized = normalize_text(text)
    return nil unless normalized

    Digest::SHA256.hexdigest(normalized)
  end

  def self.version_for(text)
    digest = digest_for(text)
    return nil unless digest

    "#{VERSION_PREFIX}#{digest[0, 16]}"
  end

  def self.build(cohort:, attempt_id:, at: Time.current)
    text = normalize_text(cohort.purchase_terms_text)
    version = cohort.purchase_terms_version.presence || version_for(text)
    raise ArgumentError, "Cohort has no purchase terms text" unless text && version
    raise ArgumentError, "Checkout attempt identifier is required" unless attempt_id.is_a?(String) && attempt_id.present?

    {
      "version" => version,
      "text_sha256" => digest_for(text),
      "text" => text,
      "confirmed_adult" => true,
      "accepted_at" => at.utc.iso8601,
      "attempt_id" => attempt_id
    }
  end

  def self.recorded?(payload, attempt_id: nil)
    return false unless payload.is_a?(Hash)

    text = payload["text"]
    version = payload["version"]
    digest = payload["text_sha256"]
    recorded_attempt_id = payload["attempt_id"]

    return false unless version.is_a?(String) && version.present? &&
      text.is_a?(String) && text.present? &&
      digest.is_a?(String) && digest == Digest::SHA256.hexdigest(text) &&
      payload["confirmed_adult"] == true &&
      valid_timestamp?(payload["accepted_at"]) &&
      recorded_attempt_id.is_a?(String) && recorded_attempt_id.present?

    attempt_id.nil? || recorded_attempt_id == attempt_id
  end

  def self.valid_timestamp?(value)
    return false unless value.is_a?(String) && value.present?

    Time.iso8601(value)
    true
  rescue ArgumentError
    false
  end
  private_class_method :valid_timestamp?
end
