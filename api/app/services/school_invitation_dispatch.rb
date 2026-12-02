class SchoolInvitationDispatch
  LEASE = 2.minutes
  # Resend remembers an idempotency key for 24 hours. Leave room for clock skew.
  SAFE_EMAIL_RETRY_WINDOW = 23.hours
  LINK_PURPOSE = "school-invitation-dispatch-links".freeze

  def initialize(membership:, invited_by:)
    @membership = membership
    @invited_by = invited_by
  end

  def call(resend: true, expected_role: nil)
    claim = claim_dispatch(resend: resend, expected_role: expected_role)
    return claim if claim == true || claim == false

    user = @membership.user
    return false if user.archived? || !UserInviteEmailService.configured?

    links = delivery_links(claim, user)
    return false unless links && mark_email_started(claim, links)

    delivered = UserInviteEmailService.send_invite(
      user: user, invited_by: @invited_by, invitation_url: links.fetch("clerk"),
      school: @membership.school, membership_role: claim.fetch("role"), app_url: links["app"],
      idempotency_key: "school-invitation/#{claim.fetch('id')}"
    )
    return record_suppressed(claim) if delivered == :suppressed

    finish_dispatch(claim, delivered)
  rescue StandardError => error
    Rails.logger.error("[SchoolInvite] delivery_failed membership_id=#{@membership.id} error_class=#{error.class.name}")
    false
  ensure
    release_claim(claim) if claim.is_a?(Hash)
  end

  private

  def claim_dispatch(resend:, expected_role:)
    user = @membership.user
    user.with_lock do
      @membership.with_lock do
        return false unless @membership.pending?
        return false if expected_role && @membership.role != expected_role

        LegacyCsgMembership.supersede_invite!(user, school_id: @membership.school_id)
        return true if already_sent?(resend: resend)

        now = Time.current
        revision = @membership.updated_at.utc.iso8601(6)
        attempt = @membership.invitation_dispatch
        matching_attempt = attempt && attempt["revision"] == revision
        return false if matching_attempt && attempt["lease_until"] && Time.iso8601(attempt["lease_until"]) > now

        email_started_at = attempt&.fetch("email_started_at", nil)
        retrying_email = matching_attempt && email_started_at && Time.iso8601(email_started_at) > now - SAFE_EMAIL_RETRY_WINDOW
        unless retrying_email
          # A fresh send replaces the previous grant, including one that has not expired.
          revision_time = [ now, @membership.updated_at + Rational(1, 1_000_000) ].max
          revision = revision_time.utc.iso8601(6)
          # A suppression found by an earlier attempt stays visible to the
          # inviter until a send succeeds (finish_dispatch clears the record).
          attempt = { "id" => SecureRandom.uuid, "revision" => revision, "issued_at" => revision,
            "role" => @membership.role }.merge(attempt.is_a?(Hash) ? attempt.slice("suppressed_at") : {})
        end

        attempt = attempt.merge("lease" => SecureRandom.uuid, "lease_until" => (now + LEASE).utc.iso8601(6))
        @membership.update_columns(invitation_dispatch: attempt, updated_at: Time.iso8601(revision))
        attempt
      end
    end
  end

  def delivery_links(claim, user)
    if claim["links"]
      return encryptor.decrypt_and_verify(claim["links"], purpose: LINK_PURPOSE)
    end

    path = user.invite_pending? ? "/sign-in" : "/school-invitation"
    # This object still holds the claimed revision until the next lock/reload.
    token = SchoolInvitation.issue(@membership, issued_at: Time.iso8601(claim.fetch("issued_at")))
    query = URI.encode_www_form(school: @membership.school.slug, invite: token)
    redirect_url = FrontendUrlResolver.safe_deep_link("#{path}?#{query}")
    clerk_url = clerk_invitation_url(user, redirect_url)
    return if clerk_url.blank?

    { "clerk" => clerk_url, "app" => (redirect_url unless user.invite_pending?) }
  end

  def mark_email_started(claim, links)
    @membership.with_lock do
      return false unless current_claim?(claim)
      return false unless @membership.pending? && @membership.updated_at.utc.iso8601(6) == claim["revision"]

      attempt = @membership.invitation_dispatch
      attempt["links"] ||= encryptor.encrypt_and_sign(links, purpose: LINK_PURPOSE)
      attempt["email_started_at"] ||= Time.current.utc.iso8601(6)
      @membership.update_columns(invitation_dispatch: attempt)
    end
  end

  def finish_dispatch(claim, delivered)
    return false unless delivered

    @membership.with_lock do
      return false unless current_claim?(claim)
      return false unless @membership.pending? && @membership.updated_at.utc.iso8601(6) == claim["revision"]

      @membership.update_columns(invitation_sent_at: Time.iso8601(claim.fetch("issued_at")), invitation_dispatch: nil)
    end
  end

  # The roster shows the inviter why (SchoolMembership#invitation_suppressed?).
  # A later resend checks suppression again.
  def record_suppressed(claim)
    @membership.with_lock do
      next unless current_claim?(claim)

      @membership.update_columns(invitation_dispatch: @membership.invitation_dispatch.merge("suppressed_at" => Time.current.utc.iso8601(6)))
    end
    false
  end

  def release_claim(claim)
    @membership.with_lock do
      return unless current_claim?(claim)

      @membership.update_columns(invitation_dispatch: @membership.invitation_dispatch.except("lease", "lease_until"))
    end
  rescue StandardError => error
    Rails.logger.error("[SchoolInvite] release_failed membership_id=#{@membership.id} error_class=#{error.class.name}")
  end

  def current_claim?(claim)
    @membership.invitation_dispatch&.fetch("lease", nil) == claim["lease"]
  end

  def encryptor
    key = Rails.application.key_generator.generate_key(LINK_PURPOSE, ActiveSupport::MessageEncryptor.key_len("aes-256-gcm"))
    ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm")
  end

  def already_sent?(resend:)
    sent_at = @membership.current_invitation_sent_at
    return false unless sent_at
    return sent_at > User::INVITE_LINK_LIFETIME.ago unless resend

    sent_at >= UserInvitationDispatchService::QUEUE_DEDUPLICATION_WINDOW.ago
  end

  def clerk_invitation_url(user, redirect_url)
    clerk = ClerkInvitationService.new
    return unless clerk.configured?

    result = clerk.create_invitation(email: user.email, redirect_url: redirect_url, ignore_existing: true)
    result[:url] if result[:success]
  end
end
