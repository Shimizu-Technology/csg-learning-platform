class SchoolMailSuppressionReversal < ApplicationRecord
  belongs_to :resend_mail_event

  def self.unsuppress!(school:, address:, operator:, reason:)
    if [ address, operator, reason ].any?(&:blank?)
      raise ArgumentError, "Address, operator and reason are required"
    end

    digest = SchoolMailDelivery.recipient_digest(address)
    # Reverse only events visible now. Later or concurrently arriving events
    # can suppress delivery again and require a separate review.
    event_ids = SchoolMailDelivery.suppressed.where(school_id: school.id, recipient_digest: digest)
      .pluck("resend_mail_events.id")
    return 0 if event_ids.empty?

    rows = event_ids.map do |event_id|
      { resend_mail_event_id: event_id, operator: operator.strip, reason: reason.strip }
    end
    insert_all(rows, unique_by: :resend_mail_event_id, returning: %w[id]).rows.size
  end

  def readonly? = persisted?
end
