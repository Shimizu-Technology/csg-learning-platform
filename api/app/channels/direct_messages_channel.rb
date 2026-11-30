class DirectMessagesChannel < ApplicationCable::Channel
  def self.stream_name(conversation, school_id: nil)
    return broadcasting_for(conversation) unless SchoolContext.enabled?

    sid = school_id || conversation.school_id
    raise ArgumentError, "school_id required for scoped direct conversation stream" unless sid

    "school:#{sid}:direct_messages:#{conversation.id}"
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

      conversation = context.scope(DirectConversation).find_by(id: params[:direct_conversation_id])
      if conversation&.visible_to?(current_user, context: context)
        stream_from self.class.stream_name(conversation, school_id: context.school_id)
      else
        reject
      end
      return
    end

    conversation = DirectConversation.find_by(id: params[:direct_conversation_id])

    if conversation&.visible_to?(current_user)
      stream_for conversation
    else
      reject
    end
  end
end
