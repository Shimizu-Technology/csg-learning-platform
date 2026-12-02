# Platform ownership is separate from school membership. Activation uses the
# configured account ID; legacy branding administration keeps its email gate.
module PlatformOwner
  module_function

  def email?(email)
    normalized = email.to_s.strip.downcase
    return false if normalized.blank?

    admin_emails.include?(normalized)
  end

  def admin_emails
    ENV.fetch("OWNER_ADMIN_EMAILS", "").split(",").map { |entry| entry.strip.downcase }.reject(&:blank?).uniq
  end

  def granted_to?(user)
    granted_id = ENV["PLATFORM_OWNER_USER_ID"]
    !!(user&.persisted? && !user.archived? && granted_id == user.id.to_s)
  end

  # The configured platform owner, when that account exists and is active.
  # Under activation this person alone processes account deletion requests.
  # Only a canonical ID counts, so this always agrees with granted_to?:
  # find_by would read "121-disabled" or " 121 " as 121.
  def user
    granted_id = ENV["PLATFORM_OWNER_USER_ID"].to_s
    return unless granted_id.match?(/\A[1-9]\d*\z/)

    owner = User.not_archived.find_by(id: granted_id)
    owner if granted_to?(owner)
  end

  def owner?(user)
    user.is_a?(User) && user.persisted? && user.admin? && email?(user.email)
  end

  # Platform owner bypass for maintenance (writer-pause) mode.
  # When PLATFORM_OWNER_USER_ID is configured, only that exact account is exempt.
  # Before activation configures PLATFORM_OWNER_USER_ID, falls back to the legacy
  # OWNER_ADMIN_EMAILS admin gate so the platform owner can still verify the app.
  def maintenance_exempt?(user)
    return false unless user.is_a?(User) && user.persisted? && !user.archived?

    if ENV["PLATFORM_OWNER_USER_ID"].to_s.present?
      granted_to?(user)
    else
      owner?(user)
    end
  end
end
