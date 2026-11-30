class MessageTypingBroadcastService
  class << self
    def call(user:, target_type:, target_id:, active:, thread_root_id: nil, context: nil)
      return false unless active == true || active == false

      if SchoolContext.enabled?
        resolved = context || SchoolContext.current
        return false unless resolved&.for_user?(user)
        return false unless SchoolRecipients.eligible?(school: resolved, user: user)

        target = find_target(target_type, target_id, context: resolved)
        return false unless target&.can_post?(user, context: resolved)

        normalized_thread_root_id = normalize_thread_root_id(target, thread_root_id, school_id: resolved.school_id)
        return false if thread_root_id.present? && normalized_thread_root_id.nil?

        payload = typing_payload(target: target, user: user, active: active, thread_root_id: normalized_thread_root_id)
        excluded_ids = excluded_user_ids(user)

        target.recipients(context: resolved).where.not(id: excluded_ids).find_each do |recipient|
          UserMessagesChannel.broadcast_to_user(recipient, payload, school_id: resolved.school_id)
        end
        return true
      end

      target = find_target(target_type, target_id)
      return false unless target&.can_post?(user)

      normalized_thread_root_id = normalize_thread_root_id(target, thread_root_id)
      return false if thread_root_id.present? && normalized_thread_root_id.nil?

      payload = typing_payload(target: target, user: user, active: active, thread_root_id: normalized_thread_root_id)
      excluded_ids = excluded_user_ids(user)

      target.recipients.where.not(id: excluded_ids).find_each do |recipient|
        UserMessagesChannel.broadcast_to(recipient, payload)
      end
      true
    end

    private

    def typing_payload(target:, user:, active:, thread_root_id:)
      {
        event: "typing",
        channel_id: target.is_a?(Channel) ? target.id : nil,
        direct_conversation_id: target.is_a?(DirectConversation) ? target.id : nil,
        thread_root_id: thread_root_id,
        active: active,
        user: {
          id: user.id,
          full_name: user.full_name,
          avatar_url: user.avatar_url
        }
      }
    end

    def excluded_user_ids(user)
      excluded_ids = UserBlock.where(blocker_id: user.id)
        .or(UserBlock.where(blocked_user_id: user.id))
        .pluck(:blocker_id, :blocked_user_id)
        .flatten
        .uniq
      excluded_ids << user.id unless excluded_ids.include?(user.id)
      excluded_ids
    end

    def find_target(target_type, target_id, context: nil)
      id = Integer(target_id, exception: false)
      return nil unless id&.positive?

      case target_type
      when "channel"
        context ? context.scope(Channel).find_by(id: id) : Channel.find_by(id: id)
      when "dm"
        context ? context.scope(DirectConversation).find_by(id: id) : DirectConversation.find_by(id: id)
      end
    end

    def normalize_thread_root_id(target, thread_root_id, school_id: nil)
      return nil if thread_root_id.blank?

      id = Integer(thread_root_id, exception: false)
      return nil unless id&.positive?

      scope = target.messages.visible
      scope = scope.where(school_id: school_id) if school_id
      scope.where(id: id, parent_message_id: nil).pick(:id)
    end
  end
end
