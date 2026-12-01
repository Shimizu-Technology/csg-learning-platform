class UserMessagesChannel < ApplicationCable::Channel
  def self.stream_name(user, school_id: nil)
    return broadcasting_for(user) unless SchoolContext.enabled?
    raise ArgumentError, "school_id required for scoped user messages stream" unless school_id

    "school:#{school_id}:user_messages:#{user.id}"
  end

  def self.broadcast_to_user(user, payload, school_id: nil)
    unless SchoolContext.enabled?
      broadcast_to(user, payload)
      return
    end
    return unless school_id

    ActionCable.server.broadcast(stream_name(user, school_id: school_id), payload)
  end

  def subscribed
    if SchoolContext.enabled?
      context = fresh_school_context
      unless context
        reject
        close_unauthorized_connection!
        return
      end

      stream_from self.class.stream_name(current_user, school_id: context.school_id)
      return
    end

    stream_for current_user
  end

  def typing(data)
    return if MaintenanceMode.enabled? && !PlatformOwner.maintenance_exempt?(current_user)

    now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    return if data["active"] == true && @last_typing_broadcast_at && now - @last_typing_broadcast_at < 0.75

    if SchoolContext.enabled?
      context = fresh_school_context
      unless context
        close_unauthorized_connection!
        return
      end

      delivered = MessageTypingBroadcastService.call(
        user: current_user,
        target_type: data["target_type"],
        target_id: data["target_id"],
        active: data["active"],
        thread_root_id: data["thread_root_id"],
        context: context
      )
      @last_typing_broadcast_at = now if data["active"] == true && delivered
      return
    end

    delivered = MessageTypingBroadcastService.call(
      user: current_user,
      target_type: data["target_type"],
      target_id: data["target_id"],
      active: data["active"],
      thread_root_id: data["thread_root_id"]
    )
    @last_typing_broadcast_at = now if data["active"] == true && delivered
  end
end
