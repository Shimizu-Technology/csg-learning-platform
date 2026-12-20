module ClerkAuthenticatable
  extend ActiveSupport::Concern

  private

  def authenticate_user!
    return authenticate_clerk_request! unless SchoolContext.enabled? && school_invitation_token

    # A rejected grant must leave the verified account and its legacy CSG
    # invitation untouched so the client can retry without the header.
    User.transaction(requires_new: true) do
      authenticate_clerk_request!(school_invite: true)
      raise ActiveRecord::Rollback if performed?
    end
  end

  def authenticate_clerk_request!(school_invite: false)
    header = request.headers["Authorization"]
    unless header.present?
      render_unauthorized("Missing authorization header")
      return
    end

    credential = header.split(" ").last.to_s
    if credential.start_with?(AgentPostingToken::PREFIX)
      authenticate_agent_token_request!
      return
    end

    # Integration credentials only work on their own isolated endpoints.
    if integration_token?(credential)
      render_unauthorized("Invalid or expired token")
      return
    end

    decoded = ClerkAuth.verify(header.split(" ").last)
    unless decoded
      render_unauthorized("Invalid or expired token")
      return
    end

    issuer = decoded["_clerk_issuer"] || decoded["iss"] || ClerkEnvironment.primary&.issuer
    issuer ||= "https://test.clerk.invalid" if Rails.env.test?
    clerk_id = decoded["sub"]
    if issuer.blank? || clerk_id.blank?
      render_unauthorized("Invalid or expired token")
      return
    end

    @current_clerk_issuer = ClerkEnvironment.normalize_issuer(issuer)
    @current_clerk_session_id = decoded["sid"].presence
    @current_clerk_environment = decoded["_clerk_environment"]
    if Rails.env.production? && %w[development legacy].include?(@current_clerk_environment)
      Rails.logger.info("[ClerkAuth] legacy_development_session")
    end

    @current_user = resolve_known_clerk_user(issuer: @current_clerk_issuer, clerk_id: clerk_id)
    if @current_user.nil? && @authentication_denial_reason.blank?
      if MaintenanceMode.enabled?
        render_maintenance_mode
        return
      end

      profile = ClerkUserProfileService.new.fetch(issuer: @current_clerk_issuer, clerk_user_id: clerk_id)
      @current_user = resolve_new_clerk_identity(
        issuer: @current_clerk_issuer,
        clerk_id: clerk_id,
        profile: profile,
        decoded: decoded
      )
    end

    if @current_user
      read_only_maintenance = maintenance_read_only_auth?(@current_user)
      # Before school resolution, which can redeem a school invitation.
      SchoolAuditLedger::Current.actor = @current_user
      # Invite dispatch and legacy acceptance lock the account before the membership.
      @current_user.lock! if school_invite && !read_only_maintenance
      authorize_school_request! if SchoolContext.enabled?
      return if performed?

      unless current_school_observer? || read_only_maintenance
        @current_clerk_identity&.touch_last_seen!
        update_authenticated_user(@current_user, decoded)
      end
      return
    end

    if @authentication_denial_reason.present?
      render_forbidden(access_denial_message(@authentication_denial_reason), code: @authentication_denial_reason)
    else
      render_unauthorized("Unable to authenticate user")
    end
  end

  def authenticate_agent_token_request!
    required_scope = AgentPostingToken.required_scope_for(controller_path, action_name)
    # Without school scoping these endpoints would not be limited to the token's
    # school, so only the isolated agent messages endpoint works then.
    unless required_scope && SchoolContext.enabled?
      render_unauthorized("Invalid or expired token")
      return
    end

    response.headers["Cache-Control"] = "no-store"
    response.headers["Vary"] = "Authorization"

    bearer = request.headers["Authorization"].to_s.match(/\ABearer ([^\s]+)\z/)
    token = AgentPostingToken.authenticate(bearer&.captures&.first)
    unless token
      render_unauthorized("Invalid or expired token")
      return
    end

    @agent_posting_token = token
    @current_user = token.user
    SchoolAuditLedger::Current.actor = @current_user

    school = token.school
    raise SchoolContext::Denied unless school

    requested_selector = request.headers[SchoolContext::SELECTOR_HEADER]
    raise SchoolContext::Denied if !requested_selector.nil? && requested_selector != school.slug

    authorize_school_request!
    return if performed?

    unless current_school_context&.school_id == token.school_id && current_school_context.admin?
      raise SchoolContext::Denied
    end

    unless token.allows_scope?(required_scope)
      render_forbidden_scope(required_scope)
      return
    end

    if (retry_after = ApiRateLimits.exceeded_agent_token_window(token_id: token.id, scope: required_scope))
      render_rate_limit(retry_after)
      return
    end

    token.update_column(:last_used_at, Time.current) unless MaintenanceMode.read_only_request?
  end

  def render_forbidden_scope(required_scope)
    render json: {
      error: "This token does not have the required #{required_scope} scope",
      code: "forbidden_scope",
      scope: required_scope
    }, status: :forbidden
  end

  def integration_token?(credential)
    [ HomeBaseToken::PREFIX, AgentPostingToken::PREFIX ].any? { |prefix| credential.start_with?(prefix) }
  end

  def current_user
    @current_user
  end

  def agent_token_request?
    @agent_posting_token.present?
  end

  def agent_write_only_token?
    agent_token_request? && !@agent_posting_token.allows_scope?("read")
  end

  def require_admin!
    authenticate_user! unless @current_user
    return if performed?

    render_forbidden("Admin access required") unless @current_user && current_school_admin?
  end

  def require_staff!
    authenticate_user! unless @current_user
    return if performed?

    render_forbidden("Staff access required") unless @current_user && current_school_staff?
  end

  def require_student!
    authenticate_user! unless @current_user
    return if performed?

    render_forbidden("Student access required") unless @current_user && current_school_role == "student"
  end

  def maintenance_read_only_auth?(user)
    MaintenanceMode.enabled? && !PlatformOwner.maintenance_exempt?(user)
  end

  def resolve_known_clerk_user(issuer:, clerk_id:)
    identity = ClerkIdentity.includes(:user).find_by(issuer: issuer, clerk_user_id: clerk_id)
    if identity
      if SchoolContext.enabled?
        @current_clerk_identity = identity
      elsif !maintenance_read_only_auth?(identity.user)
        identity.touch_last_seen!
      end
      return authorized_user(identity.user)
    end

    # Backwards-compatible lazy backfill is limited to the legacy development
    # issuer. A production subject must never match the old unscoped column.
    legacy_environment = ClerkEnvironment.all.find(&:development?) ||
      ClerkEnvironment.all.find { |environment| environment.name == "legacy" }
    return nil unless legacy_environment&.issuer == issuer

    legacy_user = User.find_by(clerk_id: clerk_id)
    return nil unless legacy_user
    return authorized_user(legacy_user) if maintenance_read_only_auth?(legacy_user)
    return nil unless attach_clerk_identity(legacy_user, issuer: issuer, clerk_id: clerk_id)

    authorized_user(legacy_user)
  end

  def resolve_new_clerk_identity(issuer:, clerk_id:, profile:, decoded:)
    # In production, an unknown Clerk subject must be resolved through the
    # matching Clerk Backend API and have a verified primary email. Signed JWT
    # claims alone are not enough to attach a new identity to an existing user.
    if profile.nil? && Rails.env.test?
      claimed_email = decoded["email"] || decoded["primary_email_address"]
      profile = {
        email: claimed_email.to_s.strip.downcase.presence,
        email_verified: claimed_email.present?,
        first_name: decoded["first_name"],
        last_name: decoded["last_name"],
        external_id: nil
      }
    end

    unless profile&.dig(:email_verified) && profile[:email].present?
      @authentication_denial_reason = "identity_unverified"
      return nil
    end

    user = find_user_for_verified_profile(profile)
    return nil if @authentication_denial_reason.present?

    if user
      if AppReviewIsolation.reviewer?(user)
        @authentication_denial_reason = "account_not_authorized"
        return nil
      end

      return nil unless attach_clerk_identity(user, issuer: issuer, clerk_id: clerk_id, verified_profile: true)

      update_user_from_profile(user, profile)
      return user
    end

    return create_local_user(issuer: issuer, clerk_id: clerk_id, profile: profile) if allow_open_signup? || (User.count.zero? && allow_auth_bootstrap?)

    course_signup = Rails.env.production? && SchoolContext.active_slugs.include?(School::CSG_SLUG) &&
      (controller_path == "api/v1/course_checkouts" || (controller_path == "api/v1/sessions" && !school_invitation_token &&
        (school_selector.nil? || school_selector == School::CSG_SLUG)))
    @authentication_denial_reason = course_signup ? "course_signup_closed" : "account_not_authorized"
    nil
  end

  def find_user_for_verified_profile(profile)
    external_id = profile[:external_id].to_s
    if external_id.present?
      unless external_id.match?(/\A\d+\z/)
        @authentication_denial_reason = "identity_conflict"
        return nil
      end

      external_user = User.find_by(id: external_id.to_i)
      return external_user if external_user && external_user.email.casecmp?(profile[:email])

      Rails.logger.warn("[ClerkAuth] external_id_mismatch")
      @authentication_denial_reason = "identity_conflict"
      return nil
    end

    User.find_by("LOWER(email) = ?", profile[:email].downcase)
  end

  def attach_clerk_identity(user, issuer:, clerk_id:, verified_profile: false)
    user.with_lock do
      accepting_invite = verified_profile && !clerk_id.start_with?("pending_")
      return nil unless authorized_user(user, accepting_invite: accepting_invite)

      subject_identity = ClerkIdentity.find_by(issuer: issuer, clerk_user_id: clerk_id)
      if subject_identity && subject_identity.user_id != user.id
        @authentication_denial_reason = "identity_conflict"
        Rails.logger.error("[ClerkAuth] subject_already_attached issuer=#{issuer}")
        return nil
      end

      issuer_identity = user.clerk_identities.find_by(issuer: issuer)
      if issuer_identity && issuer_identity.clerk_user_id != clerk_id
        @authentication_denial_reason = "identity_conflict"
        Rails.logger.error("[ClerkAuth] user_has_different_subject user_id=#{user.id} issuer=#{issuer}")
        return nil
      end

      identity = subject_identity || issuer_identity || user.clerk_identities.create!(
        issuer: issuer,
        clerk_user_id: clerk_id,
        last_seen_at: Time.current
      )
      identity.touch_last_seen!

      # Preserve established Clerk IDs during the transition. Pending users
      # still graduate to their first real Clerk subject as they do today.
      if user.clerk_id.blank? || user.invite_pending?
        attributes = { clerk_id: clerk_id, last_sign_in_at: Time.current, invite_delivery_status: "accepted", invite_last_error: nil }
        # A verified first sign-in accepts the legacy invitation; the ledger
        # records invite.redeemed only inside this context.
        if accepting_invite
          was_pending = user.invite_pending?
          SchoolAuditLedger.redeeming(user) do
            if !school_invitation_token && SchoolContext.active_slugs.include?(School::CSG_SLUG)
              LegacyCsgMembership.accept_existing_invite!(user)
            end
            user.update!(attributes)
          end
          SchoolAuditLedger.legacy_invite_redeemed(user) if was_pending
        else
          user.update!(attributes)
        end
      end

      identity
    end
  rescue ActiveRecord::RecordNotUnique
    identity = ClerkIdentity.find_by(issuer: issuer, clerk_user_id: clerk_id)
    return identity if identity&.user_id == user.id

    @authentication_denial_reason = "identity_conflict"
    nil
  end

  def authorized_user(user, accepting_invite: false)
    if user.archived?
      @authentication_denial_reason = "account_archived"
      return nil
    end

    return user if LegacyCsgMembership.authorize(user, accepting_invite: accepting_invite)

    @authentication_denial_reason = "account_not_authorized"
    nil
  end

  # Runs on every authenticated request. Save only real profile changes (an
  # unchanged save still runs validations, including an email uniqueness
  # query), and throttle last_seen_at to one conditional UPDATE per interval.
  def update_authenticated_user(user, decoded)
    user.first_name = decoded["first_name"] if decoded["first_name"].present?
    user.last_name = decoded["last_name"] if decoded["last_name"].present?
    user.role = :admin if legacy_owner_promotion?(user, user.email) && !user.admin?
    user.save if user.changed?
    @last_seen_recorded = user.record_seen!
  end

  def update_user_from_profile(user, profile)
    updates = {
      first_name: profile[:first_name].presence || user.first_name,
      last_name: profile[:last_name].presence || user.last_name,
      last_sign_in_at: Time.current,
      last_seen_at: Time.current
    }
    updates[:role] = :admin if legacy_owner_promotion?(user, profile[:email])
    user.update!(updates)
  end

  def create_local_user(issuer:, clerk_id:, profile:)
    owner_admin = owner_admin_email?(profile[:email])
    role = User.count.zero? && allow_auth_bootstrap? ? :admin : (owner_admin ? :admin : :student)
    authenticated_user = nil
    User.transaction do
      user = User.create(
        clerk_id: clerk_id,
        email: profile[:email],
        first_name: profile[:first_name],
        last_name: profile[:last_name],
        role: role,
        last_sign_in_at: Time.current,
        last_seen_at: Time.current
      )
      next unless user.persisted?
      raise ActiveRecord::Rollback unless attach_clerk_identity(user, issuer: issuer, clerk_id: clerk_id)

      enroll_local_student(user) if !SchoolContext.enabled? && user.student? && !Rails.env.production? && !ActiveModel::Type::Boolean.new.cast(ENV["OPEN_COURSE_SIGNUPS"])
      authenticated_user = user
    end
    authenticated_user
  rescue ActiveRecord::RecordNotUnique
    recover_concurrent_local_user(issuer: issuer, clerk_id: clerk_id, profile: profile)
  end

  def recover_concurrent_local_user(issuer:, clerk_id:, profile:)
    user = User.find_by("LOWER(email) = ?", profile[:email].downcase)
    unless user
      @authentication_denial_reason = "identity_conflict"
      return nil
    end

    return nil unless attach_clerk_identity(user, issuer: issuer, clerk_id: clerk_id, verified_profile: true)

    update_user_from_profile(user, profile)
    user
  end

  def enroll_local_student(user)
    active_cohort = Cohort.active.bootcamp.first
    return unless active_cohort

    user.with_lock do
      enrollment = Enrollment.create(user: user, cohort: active_cohort)
      next unless enrollment.persisted?

      active_cohort.curriculum.modules.each do |curriculum_module|
        ModuleAssignment.create(enrollment: enrollment, curriculum_module: curriculum_module)
      end
    end
  end

  def access_denial_message(reason)
    case reason
    when "course_signup_closed"
      "Course sign-up is closed. Sign in with an existing account or contact CSG support."
    when "account_archived"
      "This #{SchoolBrand.current.abbreviation} account has been deactivated. Contact #{SchoolBrand.current.short_name} support if you believe this is a mistake."
    when "identity_conflict"
      "This sign-in could not be safely matched to your #{SchoolBrand.current.abbreviation} account. Contact #{SchoolBrand.current.short_name} support."
    when "identity_unverified"
      "Your verified email could not be confirmed. Try Google sign-in or contact #{SchoolBrand.current.short_name} support."
    else
      "This account does not have access to #{SchoolBrand.current.platform_name} yet. Ask a #{SchoolBrand.current.name} administrator to invite this email address."
    end
  end

  def allow_auth_bootstrap?
    return false if Rails.env.production? || SchoolContext.enabled?

    Rails.env.development? || Rails.env.test? || ActiveModel::Type::Boolean.new.cast(ENV["ALLOW_AUTH_BOOTSTRAP"])
  end

  def owner_admin_email?(email)
    !SchoolContext.enabled? && PlatformOwner.email?(email)
  end

  def legacy_owner_promotion?(user, email)
    owner_admin_email?(email) && [ nil, "admin" ].include?(user.legacy_csg_role_ceiling)
  end

  def allow_open_signup?
    return ActiveModel::Type::Boolean.new.cast(ENV["OPEN_COURSE_SIGNUPS"]) if Rails.env.production?

    Rails.env.development? || ActiveModel::Type::Boolean.new.cast(ENV["ALLOW_OPEN_SIGNUPS"])
  end

  def render_unauthorized(message = "Unauthorized")
    render json: { error: message }, status: :unauthorized
  end

  def render_forbidden(message = "Forbidden", code: nil, schools: nil)
    payload = { error: message }
    payload[:code] = code if code.present?
    payload[:schools] = schools unless schools.nil?
    render json: payload, status: :forbidden
  end
end
