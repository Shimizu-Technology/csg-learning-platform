class SchoolMailDelivery < ApplicationRecord
  belongs_to :school

  scope :suppressed, -> {
    joins(<<~SQL.squish).where(resend_mail_events: { suppress: true })
      INNER JOIN resend_mail_events ON resend_mail_events.provider_id = school_mail_deliveries.provider_id
        AND resend_mail_events.recipient_digest = school_mail_deliveries.recipient_digest
    SQL
  }

  def self.recipient_digest(address)
    Digest::SHA256.hexdigest(address.to_s.strip.downcase)
  end

  def self.suppressed?(school_id, address)
    suppressed.exists?(school_id: school_id, recipient_digest: recipient_digest(address))
  end

  def self.record_acceptance(school_id, address, provider_id)
    return if provider_id.blank?
    return if school_id == School::CSG_ID && !School.exists?(school_id)

    insert_all([ { school_id: school_id, recipient_digest: recipient_digest(address), provider_id: provider_id } ],
      unique_by: :provider_id)
  end
end
