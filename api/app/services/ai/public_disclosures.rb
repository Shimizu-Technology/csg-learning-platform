require "uri"

module Ai
  # Resolves public, non-sensitive AI feature disclosures for `/privacy`
  # following D-S5 (approved-not-enabled & retained-data rule) and strict
  # host/session scoping.
  class PublicDisclosures
    DEFAULT_NEUTRAL_HOST = "class.shimizu-technology.com".freeze
    HOSTNAME_PATTERN = /\A[a-z0-9.-]+\z/

    class << self
      # Read-only resolution of an authenticated user's school from a verified
      # Clerk JWT payload. Never mutates user or identity rows and never raises
      # on unresolved/denied school context (fails closed to nil).
      def resolve_authenticated_school(authorization_header:, school_selector:)
        user = resolve_authenticated_user(authorization_header)
        return [ false, nil ] unless user

        unless SchoolContext.enabled?
          return [ true, School.csg ]
        end

        context = SchoolContext.resolve(user: user, selector: school_selector, optional: true)
        return [ true, nil ] unless context

        [ true, School.find_by(id: context.school_id) ]
      rescue SchoolContext::Denied
        [ true, nil ]
      end

      # Returns public disclosure hashes for the resolved school (or [] if none).
      def for_school(school:, now: Time.current)
        return [] unless school&.persisted?

        Ai::Features::KEYS.filter_map do |feature_key|
          disclosure_for_feature(school: school, feature_key: feature_key, now: now)
        end
      end

      # Returns true when an active, non-revoked approval with non-blank
      # disclosure summary exists for `(school, feature_key)`.
      def active_disclosure_for?(school:, feature_key:)
        return false unless school&.persisted? && Ai::Features.valid?(feature_key)

        active_approval_for(school: school, feature_key: feature_key).present?
      end

      # Resolves the signed-out CSG school strictly from trusted host signals.
      # Never accepts arbitrary school_id/school_slug parameters.
      #
      # Precedence:
      #   1. Origin header (browser-enforced on cross-origin fetches; never overridden by params)
      #   2. X-Forwarded-Host / Host when matching a known CSG or neutral host
      #   3. Validated `host_param` restricted strictly to known CSG hosts
      def resolve_signed_out_school(origin:, forwarded_host:, request_host:, host_param:)
        neutral = neutral_hosts
        csg_hosts = csg_public_hosts(neutral: neutral)

        resolved_host = extract_signed_out_host(
          origin: origin,
          forwarded_host: forwarded_host,
          request_host: request_host,
          host_param: host_param,
          csg_hosts: csg_hosts,
          neutral_hosts: neutral
        )
        return nil unless resolved_host && csg_hosts.include?(resolved_host)
        return nil if neutral.include?(resolved_host)
        return nil if SchoolContext.enabled? && !SchoolContext.active_slugs.include?(School::CSG_SLUG)

        School.csg
      end

      def csg_public_hosts(neutral: neutral_hosts)
        hosts = []
        app_host = parse_uri_host(SchoolBrand.current.app_url.to_s)
        hosts << app_host if app_host

        ENV.fetch("CSG_PUBLIC_HOSTS", "").split(/[\s,]+/).each do |entry|
          normalized = normalize_host(entry)
          hosts << normalized if normalized
        end

        hosts.uniq.reject { |host| neutral.include?(host) }
      end

      def neutral_hosts
        hosts = [ DEFAULT_NEUTRAL_HOST ]
        ENV.fetch("NEUTRAL_HOSTS", "").split(/[\s,]+/).each do |entry|
          normalized = normalize_host(entry)
          hosts << normalized if normalized
        end
        hosts.uniq
      end

      def normalize_host(raw)
        return nil unless raw.is_a?(String)

        value = raw.strip.downcase
        return nil if value.empty?

        if value.include?("://")
          value = parse_uri_host(value)
          return nil if value.nil?
        else
          # Strip optional port (e.g. "learn.example.com:443").
          value = value.sub(/:\d+\z/, "")
        end

        value if HOSTNAME_PATTERN.match?(value)
      end

      private

      def resolve_authenticated_user(authorization_header)
        return nil if authorization_header.blank?

        credential = authorization_header.to_s.split(" ").last.to_s
        return nil if credential.blank?
        return nil if [ HomeBaseToken::PREFIX, AgentPostingToken::PREFIX ].any? { |prefix| credential.start_with?(prefix) }

        decoded = ClerkAuth.verify(credential)
        return nil unless decoded

        issuer = decoded["_clerk_issuer"] || decoded["iss"] || ClerkEnvironment.primary&.issuer
        issuer ||= "https://test.clerk.invalid" if Rails.env.test?
        clerk_id = decoded["sub"]
        return nil if issuer.blank? || clerk_id.blank?

        normalized_issuer = ClerkEnvironment.normalize_issuer(issuer)
        user = ClerkIdentity.includes(:user).find_by(issuer: normalized_issuer, clerk_user_id: clerk_id)&.user

        if user.nil?
          legacy_env = ClerkEnvironment.all.find(&:development?) ||
            ClerkEnvironment.all.find { |env| env.name == "legacy" }
          if legacy_env&.issuer == normalized_issuer || Rails.env.test?
            user = User.find_by(clerk_id: clerk_id)
          end
        end

        if user.nil? && Rails.env.test?
          claimed_email = (decoded["email"] || decoded["primary_email_address"]).to_s.strip.downcase
          user = User.find_by("LOWER(email) = ?", claimed_email) if claimed_email.present?
        end

        return nil if user.nil? || user.archived?

        user
      end

      def extract_signed_out_host(origin:, forwarded_host:, request_host:, host_param:, csg_hosts:, neutral_hosts:)
        if origin.to_s.strip.present?
          return parse_uri_host(origin)
        end

        header_host = normalize_host(forwarded_host.to_s.split(",").first.to_s)
        req_host = normalize_host(request_host.to_s)

        # If the transport host itself is a known neutral host, fail closed immediately
        # regardless of any query parameter.
        return header_host if header_host && neutral_hosts.include?(header_host)
        return req_host if req_host && neutral_hosts.include?(req_host)

        # If the transport host itself is a known CSG host, use it directly.
        return header_host if header_host && csg_hosts.include?(header_host)
        return req_host if req_host && csg_hosts.include?(req_host)

        # Otherwise (e.g. direct API hostname with no Origin header), accept
        # only a validated `host` query parameter matching a known CSG host.
        normalize_host(host_param)
      end

      def parse_uri_host(raw)
        return nil unless raw.is_a?(String) && raw.strip.present?

        uri = URI.parse(raw.strip)
        return nil unless uri.is_a?(URI::HTTP) || uri.is_a?(URI::HTTPS)

        host = uri.host&.downcase
        host if host.present? && HOSTNAME_PATTERN.match?(host)
      rescue URI::InvalidURIError
        nil
      end

      def active_approval_for(school:, feature_key:)
        active = AiFeatureApproval.for_school_feature(school.id, feature_key)
          .active
          .order(created_at: :desc, id: :desc)
          .first
        active if active && active.disclosure_summary.to_s.strip.present?
      end

      def disclosure_for_feature(school:, feature_key:, now:)
        active = active_approval_for(school: school, feature_key: feature_key)
        return serialize_disclosure(approval: active, school: school, status: "active") if active

        revoked = AiFeatureApproval.for_school_feature(school.id, feature_key)
          .revoked
          .order(revoked_at: :desc, id: :desc)
          .first
        return nil unless revoked && revoked.disclosure_summary.to_s.strip.present?
        return nil unless retained_data_exists?(school_id: school.id, feature_key: feature_key, now: now)

        serialize_disclosure(approval: revoked, school: school, status: "retired")
      end

      def retained_data_exists?(school_id:, feature_key:, now:)
        AiDispatchClaim.for_school_feature(school_id, feature_key)
          .where("metadata_expires_at > ?", now)
          .exists? ||
          AiAuditEvent.for_school_feature(school_id, feature_key)
            .where("expires_at > ?", now)
            .exists? ||
          Ai::RetentionPurger.has_retained_content?(
            school_id: school_id,
            feature_key: feature_key,
            now: now
          )
      end

      def serialize_disclosure(approval:, school:, status:)
        {
          feature_key: approval.feature_key,
          status: status,
          policy_version: approval.policy_version,
          effective_on: approval.effective_on.iso8601,
          disclosure_summary: approval.disclosure_summary,
          school_slug: school.slug
        }
      end
    end
  end
end
