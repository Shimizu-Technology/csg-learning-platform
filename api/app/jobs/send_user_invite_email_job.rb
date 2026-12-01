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
      update_delivery_if_pending(user, invite_delivery_status: "sent", invite_sent_at: Time.current, invite_last_error: nil)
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
