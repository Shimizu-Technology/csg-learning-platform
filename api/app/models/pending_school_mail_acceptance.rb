class PendingSchoolMailAcceptance < ApplicationRecord
  belongs_to :school

  def self.enqueue!(school_id, address, provider_id)
    insert_all([ { school_id: school_id, provider_id: provider_id,
      recipient_digest: SchoolMailDelivery.recipient_digest(address) } ], unique_by: :provider_id)
  end

  def self.drain!(metrics:)
    pending = order(:id).limit(200).to_a
    return if pending.empty?

    transaction do
      SchoolMailDelivery.insert_all(pending.map { |row| row.slice(:school_id, :provider_id, :recipient_digest) },
        unique_by: :provider_id)
      where(id: pending.map(&:id)).delete_all
    end
    metrics[:reconciled] = pending.size
  end
end
