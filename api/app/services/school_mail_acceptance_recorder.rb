class SchoolMailAcceptanceRecorder
  def self.enqueue_in_transaction!(school_id:, recipient_digest:, provider_id:)
    PendingSchoolMailAcceptance.with_connection do |connection|
      raise ArgumentError, "Acceptance intent requires a settlement transaction" unless connection.transaction_open?

      PendingSchoolMailAcceptance.insert_all([ { school_id:, recipient_digest:, provider_id: } ], unique_by: :provider_id)
    end
  end

  def self.drain_one!(provider_id)
    drain_pending!(PendingSchoolMailAcceptance.where(provider_id:).to_a)
  rescue ActiveRecord::ActiveRecordError => error
    Rails.logger.warn("[SchoolMailAcceptance] tracking_deferred error_class=#{error.class.name}")
  end

  def self.drain_pending!(pending)
    return if pending.empty?

    PendingSchoolMailAcceptance.transaction do
      # Fence writeback under L11 before inserting tracking. The pending
      # record itself has no user link and remains useful after a scrub.
      scope = CohortEmailRecipientDelivery.where(provider_id: pending.map(&:provider_id), state: "accepted", scrubbed: false,
        school_mail_delivery_id: nil).where.not(recipient_user_id: nil)
      candidates = scope.joins(:occurrence).pluck(:id, "occurrence.cohort_id")
      Cohort.where(id: candidates.map(&:last)).order(:id).lock("FOR SHARE").load if candidates.any? # L6
      deliveries = scope.where(id: candidates.map(&:first)).order(:id).lock("FOR NO KEY UPDATE").to_a # L11
      SchoolMailDelivery.insert_all(pending.sort_by(&:provider_id).map { |row| row.slice(:school_id, :provider_id, :recipient_digest) },
        unique_by: :provider_id)
      if deliveries.any?
        tracked = SchoolMailDelivery.where(provider_id: deliveries.map(&:provider_id)).index_by(&:provider_id)
        intents = pending.index_by(&:provider_id)
        deliveries.each do |delivery|
          mail = tracked[delivery.provider_id]
          intent = intents.fetch(delivery.provider_id)
          next unless mail && mail.school_id == delivery.school_id && intent.school_id == delivery.school_id &&
            mail.recipient_digest == intent.recipient_digest

          delivery.update!(school_mail_delivery_id: mail.id)
        end
      end
      PendingSchoolMailAcceptance.where(id: pending.map(&:id)).delete_all
    end
  end
end
