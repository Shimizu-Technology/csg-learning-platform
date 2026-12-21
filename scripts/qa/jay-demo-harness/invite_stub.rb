# Harness-only invite paths for scene 4.1 (Dec 3). Nothing here is app code.
#
# JAY_INVITE_MODE
#   clerk   up.sh --clerk-invites: ClerkInvitationService calls the DEVELOPMENT
#           Clerk instance for real. Only api.clerk.com is let through the QA
#           HTTP guard, only with an sk_test_ key, only for +clerk_test@example.com.
#           Each created invitation id is appended to $JAY_STATE/clerk-invitations.jsonl
#           so it can be revoked after the proof.
#   offline up.sh --offline: create_invitation returns the same shape the real
#           development call returned in the Dec 3 proof (harness/evidence/
#           invite-proof-20261203), with no network call.
#   (unset) Clerk mode without --clerk-invites: unchanged, the invite reports failed.
#
# Invite mail: the harness has no Resend key, and SchoolInvitationDispatch stops
# before Clerk when UserInviteEmailService.configured? is false. In both modes
# above only the mail SEND is stubbed (production has Resend configured), unless
# JAY_INVITE_MAIL=off, which leaves the real unconfigured mail service in place.
require "json"
require "securerandom"

mode = ENV["JAY_INVITE_MODE"].to_s
case mode
when ""
  nil
when "clerk"
  environment = ClerkEnvironment.primary
  abort "Jay --clerk-invites needs the development Clerk environment" unless environment&.development?
  abort "Jay --clerk-invites only accepts a development secret key" unless environment.secret_key.to_s.start_with?("sk_test_")
  abort "Jay --clerk-invites never runs beside production Clerk settings" if ENV.keys.any? { |key| key.start_with?("CLERK_PRODUCTION_") } || ENV["CLERK_SECRET_KEY"].present?

  Net::HTTP.prepend(Module.new do
    def connect
      return JAY_UNGUARDED_CONNECT.bind_call(self) if address == "api.clerk.com" && use_ssl? && port == 443

      super
    end
  end)
  ClerkInvitationService.prepend(Module.new do
    def create_invitation(email:, **options)
      raise ArgumentError, "Jay --clerk-invites only invites +clerk_test@example.com addresses" unless email.match?(/\A[a-z0-9.-]+\+clerk_test@example\.com\z/)

      result = super
      File.open(File.join(ENV.fetch("JAY_STATE"), "clerk-invitations.jsonl"), "a", 0o600) do |file|
        file.puts({ at: Time.current.utc.iso8601, email: email, invitation_id: result[:invitation_id], status: result[:status],
          success: result[:success], url_host: (URI(result[:url]).host if result[:url]) }.to_json)
      end
      result
    end
  end)
when "offline"
  ClerkInvitationService.define_method(:configured?) { true }
  ClerkInvitationService.define_method(:create_invitation) do |email:, **|
    # Same keys and values as the development proof: success, an inv_ id,
    # status "pending" and a Clerk ticket URL. The id and ticket are synthetic.
    Rails.logger.info("[JayHarness] offline Clerk invitation stub for #{email}")
    { success: true, invitation_id: "inv_offline_#{SecureRandom.hex(12)}", status: "pending",
      url: "https://example.invalid/v1/tickets/accept?ticket=offline-#{SecureRandom.hex(16)}" }
  end
else
  abort "Unknown JAY_INVITE_MODE"
end

if mode.present? && ENV["JAY_INVITE_MAIL"] != "off"
  UserInviteEmailService.define_singleton_method(:configured?) { true }
  UserInviteEmailService.define_singleton_method(:send_invite) do |user:, invitation_url: nil, school: nil, **|
    # Mail send stub only. Production sends this through Resend.
    Rails.logger.info("[JayHarness] invite email stubbed, not sent recipient_user_id=#{user.id} school=#{school&.slug} " \
      "has_invitation_url=#{invitation_url.present?}")
    File.open(File.join(ENV.fetch("JAY_STATE"), "invite-mail-stub.jsonl"), "a", 0o600) do |file|
      file.puts({ at: Time.current.utc.iso8601, recipient_user_id: user.id, school: school&.slug,
        invitation_url_host: (URI(invitation_url).host if invitation_url.present?) }.to_json)
    end
    true
  end
end
