class SchoolMailDelivery < ApplicationRecord
  belongs_to :school

  scope :suppressed, -> {
    join_sql = <<~SQL.squish
      INNER JOIN resend_mail_events ON resend_mail_events.provider_id = school_mail_deliveries.provider_id
        AND resend_mail_events.recipient_digest = school_mail_deliveries.recipient_digest
      LEFT JOIN school_mail_suppression_reversals
        ON school_mail_suppression_reversals.resend_mail_event_id = resend_mail_events.id
    SQL
    joins(join_sql).where(resend_mail_events: { suppress: true }, school_mail_suppression_reversals: { id: nil })
  }

  def self.recipient_digest(address)
    Digest::SHA256.hexdigest(address.to_s.strip.downcase)
  end

  def self.suppressed?(school_id, address)
    suppressed.exists?(school_id: school_id, recipient_digest: recipient_digest(address))
  end

  def self.suppressed_for_cohort_email?(school_id, digest)
    pending = PendingSchoolMailAcceptance.where(school_id:, recipient_digest: digest).select(:provider_id)
    tracked = where(school_id:, recipient_digest: digest).select(:provider_id)
    events = ResendMailEvent.where(recipient_digest: digest, suppress: true)
    events.where(provider_id: pending).or(events.where(provider_id: tracked))
      .where.not(id: SchoolMailSuppressionReversal.select(:resend_mail_event_id)).exists?
  end

  def self.record_acceptance(school_id, address, provider_id)
    return if provider_id.blank?

    insert_all([ { school_id: school_id, recipient_digest: recipient_digest(address), provider_id: provider_id } ],
      unique_by: :provider_id)
  end
end
