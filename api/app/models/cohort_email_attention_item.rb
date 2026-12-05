class CohortEmailAttentionItem < ApplicationRecord
  belongs_to :school
  belongs_to :cohort
  belongs_to :schedule_revision, class_name: "CohortEmailScheduleRevision", optional: true
  belongs_to :occurrence, class_name: "CohortEmailOccurrence", optional: true
  belongs_to :recipient_delivery, class_name: "CohortEmailRecipientDelivery", optional: true
  belongs_to :resolved_by, class_name: "User", optional: true

  attr_readonly :school_id, :cohort_id, :dedupe_key

  validates :dedupe_key, :reason_code, presence: true
  validate :references_belong_to_cohort, on: :create

  scope :open, -> { where(resolved_at: nil) }

  # Callers use the same dedupe key for a reason and target on each check.
  def self.create_or_find_open!(cohort:, dedupe_key:, reason_code:, schedule_revision_id: nil, occurrence_id: nil, recipient_delivery_id: nil, cohort_locked: false)
    raise ArgumentError, "dedupe key and reason code are required" if dedupe_key.blank? || reason_code.blank?

    identity = { school_id: cohort.school_id, cohort_id: cohort.id, dedupe_key: dedupe_key }
    items = open.where(identity)
    attributes = identity.merge(reason_code: reason_code, schedule_revision_id: schedule_revision_id,
      occurrence_id: occurrence_id, recipient_delivery_id: recipient_delivery_id)

    if cohort_locked && !connection_pool.active_connection?&.transaction_open?
      raise ArgumentError, "A prelocked cohort requires the caller's transaction"
    end

    transaction do
      locked_cohort = cohort_locked ? cohort : Cohort.lock("FOR SHARE").find(cohort.id)
      uncached do
        loop do
          existing = items.first
          break existing if existing

          new(attributes.merge(cohort: locked_cohort)).validate!

          inserted = insert(attributes, returning: %w[id])
          break find(inserted.rows.sole.sole) if inserted.any?
          # If the other writer's item resolved before the read, try opening a new one.
        end
      end
    end
  end

  private

  def references_belong_to_cohort
    if occurrence && occurrence.cohort_id != cohort_id
      errors.add(:occurrence, "must belong to the attention item's cohort")
    end

    delivery_occurrence = recipient_delivery&.occurrence
    if delivery_occurrence && delivery_occurrence.cohort_id != cohort_id
      errors.add(:recipient_delivery, "must belong to the attention item's cohort")
    end
  end
end
