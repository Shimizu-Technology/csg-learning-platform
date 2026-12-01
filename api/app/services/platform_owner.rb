# Platform ownership is separate from school membership. Activation uses the
# configured account ID; legacy branding administration keeps its email gate.
module PlatformOwner
  module_function

  def email?(email)
    normalized = email.to_s.strip.downcase
    return false if normalized.blank?

    ENV.fetch("OWNER_ADMIN_EMAILS", "").split(",").map { |entry| entry.to_s.strip.downcase }.include?(normalized)
  end

  def granted_to?(user)
    granted_id = ENV["PLATFORM_OWNER_USER_ID"]
    !!(user&.persisted? && !user.archived? && granted_id == user.id.to_s)
  end

  # The configured platform owner, when that account exists and is active.
  # Under activation this person alone processes account deletion requests.
  def user
    granted_id = ENV["PLATFORM_OWNER_USER_ID"].presence
    granted_id && User.not_archived.find_by(id: granted_id)
  end

  def owner?(user)
    user.is_a?(User) && user.persisted? && user.admin? && email?(user.email)
  end
end
