class CohortEmailRecipientDelivery < ApplicationRecord
  STATES = %w[planned held review_required authorized retryable_uncertain accepted skipped failed uncertain cancelled expired].freeze

  belongs_to :school
  belongs_to :occurrence, class_name: "CohortEmailOccurrence"
  belongs_to :recipient_user, class_name: "User", optional: true
  belongs_to :school_mail_delivery, optional: true

  attr_readonly :school_id, :occurrence_id, :recipient_key

  validates :state, inclusion: { in: STATES }
  validates :recipient_key, presence: true

  # Planning eligibility is checked by callers under the same User and Cohort fences.
  def self.create_or_find_planned!(occurrence:, recipient_user:, dispatch_timing: {}, next_eligible_at: nil,
    resolved_cutoff_at: nil, key_ring: CohortEmails::RecipientKey.from_env)
    key_input = { school_id: occurrence.school_id, user_id: recipient_user.id }
    recipient_keys = key_ring.all_for(**key_input)
    identity = { school_id: occurrence.school_id, occurrence_id: occurrence.id }

    transaction do
      User.lock("FOR SHARE").find(recipient_user.id)
      Cohort.lock("FOR SHARE").find(occurrence.cohort_id)
      deliveries = where(identity)
      existing = deliveries.where(recipient_key: recipient_keys).or(deliveries.where(recipient_user_id: recipient_user.id))

      uncached do
        existing.first || begin
          # No conflict target so both the historical HMAC and named-user indexes arbitrate.
          inserted = insert(identity.merge(recipient_key: key_ring.current_for(**key_input), recipient_user_id: recipient_user.id,
            state: "planned", dispatch_timing: dispatch_timing, next_eligible_at: next_eligible_at,
            resolved_cutoff_at: resolved_cutoff_at), returning: %w[id])
          inserted.any? ? find(inserted.rows.sole.sole) : existing.first!
        end
      end
    end
  end
end
