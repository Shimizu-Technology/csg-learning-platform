# A global person's role and state in one school (wave 1). A person has at
# most one membership per school, and may hold different roles in different
# schools. Check constraints hold role and state to the values below.
#
# SchoolContext authorizes active memberships in activated schools. The legacy
# CSG path uses an existing membership to limit the account's role and access.
class SchoolMembership < ApplicationRecord
  ROLES = %w[student instructor admin observer].freeze
  STATES = %w[pending active paused revoked].freeze

  before_destroy do
    RecordingPlay.where(school_id: school_id, user_id: user_id).update_all(user_id: nil) if RecordingPlay.table_exists?
  end

  belongs_to :school
  belongs_to :user

  enum :role, ROLES.index_with(&:itself), validate: true
  enum :state, STATES.index_with(&:itself), validate: true

  validates :user_id, uniqueness: { scope: :school_id }

  validate :observer_school_is_active, if: -> { observer? && (new_record? || will_save_change_to_role? || will_save_change_to_school_id?) }

  # School audit ledger rows join this save's transaction (W5-AUDIT).
  after_create { SchoolAuditLedger.membership_created(self) }
  after_update { SchoolAuditLedger.membership_updated(self) }
  after_destroy { SchoolAuditLedger.membership_destroyed(self) }

  after_update :reset_cable_connections_on_commit, if: -> { saved_change_to_role? || saved_change_to_state? }
  after_destroy_commit :reset_cable_connections

  # The last invite to this pending member was skipped because the school's
  # mail to the address is suppressed (SchoolInvitationDispatch).
  def invitation_suppressed?
    pending? && invitation_dispatch.is_a?(Hash) && invitation_dispatch["suppressed_at"].present?
  end

  def current_invitation_sent_at
    invitation_sent_at if pending? && invitation_sent_at && invitation_sent_at >= updated_at
  end

  # An attempt for the current grant can be retried once its claim is gone or expired.
  # The absence of a recorded send does not establish what happened at the provider.
  def invitation_attempt_unconfirmed?(now: Time.current)
    attempt = invitation_dispatch
    return false unless pending? && attempt.is_a?(Hash)
    return false if current_invitation_sent_at || invitation_suppressed?
    return false unless attempt["revision"] == updated_at.utc.iso8601(6)

    lease = attempt["lease"]
    lease_until = attempt["lease_until"]
    return true if lease.nil? && lease_until.nil?
    return false unless lease.is_a?(String) && lease.present? && lease_until.is_a?(String)

    Time.iso8601(lease_until) <= now
  rescue ArgumentError
    false
  end

  def effective_optional_cohort_email_enabled?(account)
    preference = optional_cohort_email_enabled
    preference.nil? ? (!student? || account.learner_nudges_enabled?) : preference
  end

  private

  def observer_school_is_active
    return if SchoolContext.active_slugs.include?(school&.slug)

    errors.add(:role, "observer requires an active school")
  end

  def reset_cable_connections_on_commit
    # Capture the change before another save in the transaction can replace it.
    self.class.current_transaction.after_commit { reset_cable_connections }
  end

  def reset_cable_connections
    CableConnectionReset.call(user)
  end
end
