class PendingSchoolMailAcceptance < ApplicationRecord
  belongs_to :school

  def self.enqueue!(school_id, address, provider_id)
    insert_all([ { school_id: school_id, provider_id: provider_id,
      recipient_digest: SchoolMailDelivery.recipient_digest(address) } ], unique_by: :provider_id)
  end

  def self.drain!(metrics:)
    pending = order(:id).limit(200).to_a
    return if pending.empty?

    SchoolMailAcceptanceRecorder.drain_pending!(pending)
    metrics[:reconciled] = pending.size
  end
end
