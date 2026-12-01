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

  def owner?(user)
    user.is_a?(User) && user.persisted? && user.admin? && email?(user.email)
  end
end
