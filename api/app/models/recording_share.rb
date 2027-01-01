class RecordingShare < ApplicationRecord
  belongs_to :recording

  def self.enabled?(cohort, setting)
    return false unless setting && setting.school_id == cohort.school_id
    return false unless setting.features["public_recording_links"] == true && setting.features["recordings"] != false

    cohort.settings&.dig("features", "recordings") != false &&
      School.where(slug: SchoolContext.active_slugs).exists?(id: cohort.school_id)
  end

  def self.youtube_id(recording)
    return unless recording.source_kind == "youtube"

    uri = URI.parse(recording.source_url)
    return unless uri.is_a?(URI::HTTPS) && !uri.userinfo && uri.port == 443

    id = case uri.host&.downcase
    when "youtu.be" then uri.path.delete_prefix("/")
    when "youtube.com", "www.youtube.com", "m.youtube.com"
      if uri.path == "/watch"
        URI.decode_www_form(uri.query.to_s).to_h["v"]
      else
        uri.path[%r{\A/(?:embed|shorts|live)/([^/]+)\z}, 1]
      end
    end
    id if id&.match?(/\A[a-zA-Z0-9_-]{11}\z/)
  rescue URI::InvalidURIError, ArgumentError
    nil
  end

  def self.revoke_all!(school_id, ids = nil)
    rows = where(school_id: school_id).where.not(token_digest: nil)
    rows = rows.where(recording_id: ids) if ids
    rows.update_all(token_digest: nil, encrypted_token: nil, revision: SecureRandom.uuid, updated_at: Time.current)
  end

  def self.cipher
    @cipher ||= ActiveSupport::MessageEncryptor.new(
      Rails.application.key_generator.generate_key("recording-links-v1", 32), cipher: "aes-256-gcm", url_safe: true)
  end

  def token
    self.class.cipher.decrypt_and_verify(encrypted_token, purpose: "share-#{revision}") if encrypted_token
  end

  def change_link!(operation)
    self.revision = SecureRandom.uuid
    value = SecureRandom.urlsafe_base64(32) unless operation == "revoke"
    self.token_digest = value && Digest::SHA256.hexdigest(value)
    self.encrypted_token = value && self.class.cipher.encrypt_and_sign(value, purpose: "share-#{revision}")
    save!
    action = { "enable" => "enabled", "replace" => "replaced", "revoke" => "revoked" }.fetch(operation)
    SchoolAuditLedger.record!(school_id: school_id, action: "recording_link.#{action}",
      subject_type: "Recording", subject_id: recording_id)
  end
end
