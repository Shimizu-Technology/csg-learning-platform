class CohortEmailRecipientDelivery < ApplicationRecord
  STATES = %w[planned held review_required authorized retryable_uncertain accepted skipped failed uncertain cancelled expired].freeze

  AUTHORIZATION_INVALIDATIONS = %w[school_disabled cohort_archived reapproval_required resolved_separately update_archived not_eligible_for_email].freeze

  def retry_invalidated?
    state == "authorized" && AUTHORIZATION_INVALIDATIONS.include?(reason_code)
  end

  belongs_to :school
  belongs_to :occurrence, class_name: "CohortEmailOccurrence"
  belongs_to :recipient_user, class_name: "User", optional: true
  belongs_to :school_mail_delivery, optional: true

  attr_readonly :school_id, :occurrence_id, :recipient_key

  validates :state, inclusion: { in: STATES }
  validates :recipient_key, presence: true

  # Called after audience and approval checks. Event callers pass the
  # recorded trigger and invoke planning only after its transaction commits.
  def self.plan_for_recipient!(occurrence:, recipient_user:, learner:, event: nil, from: nil,
    key_ring: CohortEmails::RecipientKey.from_env)
    create_or_find_planned!(occurrence:, recipient_user:, key_ring:) do |user, cohort, intent|
      if event && (!event.persisted? || event.school_id != intent.school_id || event.cohort_id != intent.cohort_id || event.recipient_user_id != user.id)
        raise ArgumentError, "The trigger must belong to this recipient and cohort"
      end

      snapshot = intent.message_snapshot
      calculator = CohortEmails::WindowCalculator.new(school_zone: snapshot.fetch("school_time_zone"),
        window: snapshot.fetch("send_window"), quiet_window: cohort.quiet_window)
      recipient_local = learner && snapshot.dig("rules", "recipient_local_send_window")
      profile_zone = calculator.profile_zone(user.time_zone) if recipient_local
      zone = profile_zone || calculator.school_zone
      cutoff = Date.iso8601(snapshot["cutoff_date"]) if snapshot["cutoff_date"]
      timing = calculator.plan(target: intent.anchor_date, cutoff:, zone:, from:, event_at: event&.occurred_at,
        offset_days: snapshot.dig("rules", "trigger", "offset_days") || 0)
      raise ArgumentError, "A date or recorded trigger is required to plan delivery" unless timing

      timing.fetch(:dispatch_timing).merge!(
        "school_fallback" => !!(recipient_local && !profile_zone), "school_zone" => calculator.school_zone.identifier
      )
      cutoff_at = timing.fetch(:resolved_cutoff_at)
      if cutoff_at && cutoff_at <= [ from, Time.current ].compact.max
        timing.merge!(next_eligible_at: nil, state: "expired", reason_code: "cutoff_expired")
      elsif !timing[:next_eligible_at]
        timing.merge!(state: "review_required", reason_code: "no_eligible_tick")
      end
      timing
    end
  end

  # Planning eligibility is checked by callers under the same User and Cohort fences.
  def self.create_or_find_planned!(occurrence:, recipient_user:, dispatch_timing: {}, next_eligible_at: nil,
    resolved_cutoff_at: nil, key_ring: CohortEmails::RecipientKey.from_env)
    key_input = { school_id: occurrence.school_id, user_id: recipient_user.id }
    recipient_keys = key_ring.all_for(**key_input)
    identity = { school_id: occurrence.school_id, occurrence_id: occurrence.id }

    transaction do
      user = User.lock("FOR SHARE").find(recipient_user.id)
      cohort = Cohort.lock("FOR SHARE").find(occurrence.cohort_id)
      deliveries = where(identity)
      existing = deliveries.where(recipient_key: recipient_keys).or(deliveries.where(recipient_user_id: recipient_user.id))

      uncached do
        existing.first || begin
          intent = CohortEmailOccurrence.where(school_id: cohort.school_id, cohort_id: cohort.id).find(occurrence.id)
          next if intent.resolved_separately?

          timing = block_given? ? yield(user, cohort, intent) : { dispatch_timing:, next_eligible_at:, resolved_cutoff_at: }
          # No conflict target so both the historical HMAC and named-user indexes arbitrate.
          inserted = insert(identity.merge(recipient_key: key_ring.current_for(**key_input), recipient_user_id: recipient_user.id,
            state: "planned").merge(timing), returning: %w[id])
          inserted.any? ? find(inserted.rows.sole.sole) : existing.first!
        end
      end
    end
  end
end
