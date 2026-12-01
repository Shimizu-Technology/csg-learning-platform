class SendUserInviteEmailJob < ApplicationJob
  queue_as :default
  retry_on StandardError, wait: :polynomially_longer, attempts: 3

  def perform(user_id, invited_by_user_id = nil, invitation_url = nil)
    user = User.find_by(id: user_id)
    return if user.blank? || user.email.blank?
    return unless deliverable?(user)

    invited_by = invited_by_user_id.present? ? User.find_by(id: invited_by_user_id) : nil
    success = UserInviteEmailService.send_invite(user: user, invited_by: invited_by, invitation_url: invitation_url)

    # A suppressed address will not start working on retry: record why, once.
    if success == :suppressed
      update_delivery_if_pending(user, invite_delivery_status: "failed", invite_last_error: UserInviteEmailService::SUPPRESSED_MESSAGE)
      return
    end

    if success
      mark_sent(user, invited_by)
      return
    end

    message = UserInviteEmailService.configured? ? "Invite email delivery failed" : "Invite email delivery is not configured"
    update_delivery_if_pending(user, invite_delivery_status: "failed", invite_last_error: message)
    raise "Failed to send invite email to #{user.email}" if UserInviteEmailService.configured?
  rescue StandardError => e
    update_delivery_if_pending(user, invite_delivery_status: "failed", invite_last_error: e.class.name) if user
    # Read the effective adapter used by Active Job, including per-job overrides.
    # queue_adapter_name only describes configuration and can differ in tests.
    raise unless queue_adapter.is_a?(ActiveJob::QueueAdapters::InlineAdapter)
  end

  private

  def deliverable?(user)
    user.with_lock do
      user.reload
      return false unless awaiting_legacy_delivery?(user)
      return true if user.archived_at.blank?

      user.update!(
        invite_delivery_status: "failed",
        invite_last_error: "Invite was not delivered because the user is archived"
      )
      false
    end
  end

  # The ledger records invite.sent (or invite.resent after an earlier
  # successful send) in the same transaction that marks delivery, so queued,
  # failed and retried attempts never appear as sent. The provider accepted
  # this email, so the row is written even if the invitee signed in or the
  # invite was superseded. Only an account awaiting legacy delivery is updated. Legacy CSG invitations are
  # filed under the account's CSG membership, or CSG itself for an account
  # that predates the membership backfill.
  def mark_sent(user, invited_by)
    # Superseding the invite clears its last successful delivery timestamp.
    resend = user.invite_sent_at.present?
    user.with_lock do
      user.reload
      resend ||= user.invite_sent_at.present?
      user.update!(invite_delivery_status: "sent", invite_sent_at: Time.current, invite_last_error: nil) if awaiting_legacy_delivery?(user)
      school_id = user.csg_membership&.school_id || (SchoolAuditLedger.existing_csg_id unless SchoolContext.enabled?)
      SchoolAuditLedger::Current.set(actor: invited_by) do
        SchoolAuditLedger.invite_dispatched(school_id: school_id, user_id: user.id, resend: resend)
      end
    end
  end

  def update_delivery_if_pending(user, **attributes)
    user.with_lock do
      user.reload
      user.update!(attributes) if awaiting_legacy_delivery?(user)
    end
  end

  def awaiting_legacy_delivery?(user)
    user.invite_pending? && (!SchoolContext.enabled? || user.invite_delivery_status != "not_sent")
  end
end
