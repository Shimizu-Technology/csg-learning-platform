class SchoolInvitationDispatch
  def initialize(membership:, invited_by:)
    @membership = membership
    @invited_by = invited_by
  end

  def call
    @membership.with_lock do
      return false unless @membership.pending?
      return true if recently_sent?

      user = @membership.user
      return false if user.archived? || !UserInviteEmailService.configured?

      school = @membership.school
      issued_at = Time.current
      redirect_url = invitation_redirect(user, school)
      clerk_url = clerk_invitation_url(user, redirect_url)
      return false if clerk_url.blank?

      return false unless UserInviteEmailService.send_invite(
        user: user, invited_by: @invited_by, invitation_url: clerk_url,
        school: school, membership_role: @membership.role, app_url: (redirect_url unless user.invite_pending?)
      )

      # Keep the expiry aligned with issuance, without changing the token's membership revision.
      @membership.update_columns(invitation_sent_at: issued_at)
    end
  rescue StandardError => error
    Rails.logger.error("[SchoolInvite] delivery_failed membership_id=#{@membership.id} error_class=#{error.class.name}")
    false
  end

  private

  def recently_sent?
    sent_at = @membership.current_invitation_sent_at
    sent_at && sent_at >= UserInvitationDispatchService::QUEUE_DEDUPLICATION_WINDOW.ago
  end

  def invitation_redirect(user, school)
    path = user.invite_pending? ? "/sign-in" : "/school-invitation"
    query = URI.encode_www_form(school: school.slug, invite: SchoolInvitation.issue(@membership))
    FrontendUrlResolver.safe_deep_link("#{path}?#{query}")
  end

  def clerk_invitation_url(user, redirect_url)
    clerk = ClerkInvitationService.new
    return unless clerk.configured?

    result = clerk.create_invitation(email: user.email, redirect_url: redirect_url, ignore_existing: true)
    result[:url] if result[:success]
  end
end
