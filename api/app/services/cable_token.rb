class CableToken
  PURPOSE = :action_cable_connection
  EXPIRES_IN = 90.seconds

  class << self
    def issue_for(user, context: nil)
      nonce = SecureRandom.hex(16)

      if SchoolContext.enabled?
        resolved = context || SchoolContext.current
        raise SchoolContext::Denied unless resolved&.for_user?(user)

        now = Time.current
        CableTokenNonce.transaction do
          # Lock the user's DB row directly without mutating any in-memory user instance.
          User.where(id: user.id).lock.pluck(:id)
          # Keep unexpired used nonces for their 90s lifetime so an older
          # in-flight cross-school connect cannot outrace a school switch.
          CableTokenNonce.where("expires_at <= ?", now).delete_all
          CableTokenNonce.where(user_id: user.id, used_at: nil)
            .where.not(school_id: resolved.school_id)
            .update_all(used_at: now)
          CableTokenNonce.create!(user: user, school_id: resolved.school_id, nonce: nonce, expires_at: EXPIRES_IN.from_now)
        end
        return verifier.generate(
          { user_id: user.id, school_id: resolved.school_id, school_slug: resolved.school_slug, nonce: nonce },
          expires_in: EXPIRES_IN,
          purpose: PURPOSE
        )
      end

      CableTokenNonce.expired_or_used.delete_all
      CableTokenNonce.create!(user: user, nonce: nonce, expires_at: EXPIRES_IN.from_now)
      verifier.generate({ user_id: user.id, nonce: nonce }, expires_in: EXPIRES_IN, purpose: PURPOSE)
    end

    def consume(token)
      if SchoolContext.enabled?
        user, = consume_with_context(token)
        return user
      end

      payload = verifier.verified(token, purpose: PURPOSE)
      return nil unless payload

      user_id = payload.fetch("user_id")
      nonce = payload.fetch("nonce")

      CableTokenNonce.transaction do
        record = CableTokenNonce.lock.find_by(nonce: nonce, user_id: user_id)
        return nil if record.nil?
        return nil if record.used_at.present? || record.expires_at <= Time.current

        record.update!(used_at: Time.current)
      end

      User.find_by(id: user_id)
    rescue KeyError
      nil
    end

    def consume_with_context(token, expected_selector: nil)
      payload = verifier.verified(token, purpose: PURPOSE)
      return nil unless payload

      user_id = payload.fetch("user_id")
      nonce = payload.fetch("nonce")
      school_id = payload["school_id"]
      school_slug = payload["school_slug"]
      return nil unless school_id.is_a?(Integer) && school_slug.is_a?(String) && school_slug.present?
      return nil if expected_selector.present? && expected_selector.to_s != school_slug

      user = User.find_by(id: user_id)
      return nil if user.nil? || user.archived?

      consumed = CableTokenNonce.transaction do
        User.where(id: user.id).lock.pluck(:id)
        now = Time.current
        record = CableTokenNonce.lock.find_by(nonce: nonce, user_id: user_id, school_id: school_id)
        next false if record.nil?
        next false if record.used_at.present? || record.expires_at <= now
        next false if CableTokenNonce.where(user_id: user_id).where("id > ?", record.id).where.not(school_id: school_id).exists?

        record.update!(used_at: now)
        CableTokenNonce.where(user_id: user_id, used_at: nil)
          .where("id < ?", record.id)
          .where.not(school_id: school_id)
          .update_all(used_at: now)
        true
      end
      return nil unless consumed

      context = SchoolContext.resolve(user: user, selector: school_slug)
      return nil unless context&.school_id == school_id

      [ user, context ]
    rescue KeyError, SchoolContext::Denied
      nil
    end

    private

    def verifier
      Rails.application.message_verifier(:cable_token)
    end
  end
end
