class CohortEmailAttentionItem < ApplicationRecord
  belongs_to :school
  belongs_to :cohort
  belongs_to :schedule_revision, class_name: "CohortEmailScheduleRevision", optional: true
  belongs_to :occurrence, class_name: "CohortEmailOccurrence", optional: true
  belongs_to :recipient_delivery, class_name: "CohortEmailRecipientDelivery", optional: true
  belongs_to :resolved_by, class_name: "User", optional: true

  attr_readonly :school_id, :cohort_id, :dedupe_key

  validates :dedupe_key, :reason_code, presence: true

  scope :open, -> { where(resolved_at: nil) }

  # Callers use the same dedupe key for a reason and target on each check.
  def self.create_or_find_open!(cohort:, dedupe_key:, reason_code:, schedule_revision_id: nil, occurrence_id: nil, recipient_delivery_id: nil)
    raise ArgumentError, "dedupe key and reason code are required" if dedupe_key.blank? || reason_code.blank?

    identity = { school_id: cohort.school_id, cohort_id: cohort.id, dedupe_key: dedupe_key }
    items = open.where(identity)

    cohort.with_lock("FOR SHARE") do
      uncached do
        loop do
          existing = items.first
          break existing if existing

          inserted = insert(identity.merge(reason_code: reason_code, schedule_revision_id: schedule_revision_id,
            occurrence_id: occurrence_id, recipient_delivery_id: recipient_delivery_id), returning: %w[id])
          break find(inserted.rows.sole.sole) if inserted.any?
          # If the other writer's item resolved before the read, try opening a new one.
        end
      end
    end
  end
end
