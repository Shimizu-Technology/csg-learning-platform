class LearnerCalendarSubscription
  class Unavailable < StandardError; end
  class StaleGeneration < StandardError; end

  def initialize(user:, school_id:)
    @user = user
    @school_id = school_id
  end

  def status
    return { available: false, active: false, generation: nil } unless eligible?

    subscription_status(latest)
  end

  def issue(generation:)
    mutate(generation) do |link|
      raise StaleGeneration if link && !link.revoked_at

      mint
    end
  end

  def rotate(generation:)
    mutate(generation) do |link|
      raise StaleGeneration unless link && !link.revoked_at

      link.update!(revoked_at: Time.current)
      mint
    end
  end

  def revoke(generation:)
    mutate(generation, allow_revoked_retry: true) do |link|
      link.update!(revoked_at: Time.current) if link && !link.revoked_at
      subscription_status(link)
    end
  end

  private

  def scope
    CalendarSubscription.learner.where(user_id: @user.id, school_id: @school_id)
  end

  def latest
    scope.order(id: :desc).first
  end

  def eligible?
    return false unless @school_id

    access = CalendarSubscriptionAccess.find(user_id: @user.id, school_id: @school_id)
    access && access.enrollments.exists?
  end

  def mutate(generation, allow_revoked_retry: false)
    @user.with_lock("FOR NO KEY UPDATE", requires_new: true) do
      raise Unavailable unless eligible?

      link = latest
      current = generation == version(link)
      revoked_retry = allow_revoked_retry && link&.revoked_at && generation == version(link, revoked: false)
      raise StaleGeneration unless current || revoked_retry

      yield link
    end
  end

  def version(link, revoked: link&.revoked_at.present?)
    # A client can compare generations but cannot turn one into a bearer.
    scope = [ "calendar-subscription", @user.id, @school_id, link&.id, revoked ].join(":")
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, scope)
  end

  def subscription_status(link)
    { available: true, active: link.present? && link.revoked_at.nil?, generation: version(link) }
  end

  def mint
    origin = ENV["CALENDAR_FEED_ORIGIN"].to_s.strip.delete_suffix("/")
    unless origin.start_with?("https://") && FrontendUrlResolver.safe_origin?(origin) && URI.parse(origin).path.empty?
      raise Unavailable
    end

    token = SecureRandom.urlsafe_base64(32)
    link = scope.create!(token_digest: Digest::SHA256.hexdigest(token))
    subscription_status(link).merge(url: "#{origin}#{CalendarFeedIngress::FEED_PATH}?token=#{token}")
  end
end
