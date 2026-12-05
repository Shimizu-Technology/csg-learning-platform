class CalendarSubscriptionManagement
  class Unavailable < StandardError; end
  class StaleGeneration < StandardError; end

  def initialize(user:, school_id:, cohort_id: nil)
    @user = user
    @school_id = school_id
    @cohort_id = cohort_id
  end

  def status
    return unavailable_status unless feed_origin && eligible?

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
      feed_origin ? subscription_status(link) : unavailable_status
    end
  end

  private

  def scope
    CalendarSubscription.where(user_id: @user.id, school_id: @school_id, cohort_id: @cohort_id)
  end

  def latest
    scope.order(id: :desc).first
  end

  def eligible?
    return false unless @school_id

    access = CalendarSubscriptionAccess.find(user_id: @user.id, school_id: @school_id, cohort_id: @cohort_id)
    access && (@cohort_id || access.enrollments.exists?)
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
    scope = [ "calendar-subscription", @user.id, @school_id, link&.id, revoked ]
    scope << @cohort_id if @cohort_id
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, scope.join(":"))
  end

  def unavailable_status
    { available: false, active: false, generation: nil }
  end

  def subscription_status(link)
    { available: true, active: link.present? && link.revoked_at.nil?, generation: version(link) }
  end

  def feed_origin
    origin = ENV["CALENDAR_FEED_ORIGIN"].to_s.strip.delete_suffix("/")
    origin if origin.start_with?("https://") && FrontendUrlResolver.safe_origin?(origin) && URI.parse(origin).path.empty?
  end

  def mint
    origin = feed_origin
    raise Unavailable unless origin

    token = SecureRandom.urlsafe_base64(32)
    link = scope.create!(token_digest: Digest::SHA256.hexdigest(token))
    subscription_status(link).merge(url: "#{origin}#{CalendarFeedIngress::FEED_PATH}?token=#{token}")
  end
end
