class ChannelMessagesChannel < ApplicationCable::Channel
  def self.stream_name(channel, school_id: nil)
    return broadcasting_for(channel) unless SchoolContext.enabled?

    sid = school_id || channel.school_id
    raise ArgumentError, "school_id required for scoped channel stream" unless sid

    "school:#{sid}:channel_messages:#{channel.id}"
  end

  def subscribed
    if SchoolContext.enabled?
      context = fresh_school_context
      return reject if context&.observer?

      unless context
        reject
        close_unauthorized_connection!
        return
      end

      channel = context.scope(Channel).find_by(id: params[:channel_id])
      if channel&.visible_to?(current_user, context: context)
        stream_from self.class.stream_name(channel, school_id: context.school_id)
      else
        reject
      end
      return
    end

    channel = Channel.find_by(id: params[:channel_id])

    if channel&.visible_to?(current_user)
      stream_for channel
    else
      reject
    end
  end
end
