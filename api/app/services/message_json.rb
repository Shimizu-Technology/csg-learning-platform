class MessageJson
  class << self
    # `sources` is MessageSource.preload's result when rendering a list.
    def render(message, current_user: nil, stream_url: false, read_receipts: nil, sources: nil, blocked: nil, reply_count: nil, school_roles: nil, school_id: nil, context: SchoolContext.current, preauthorized_attachment_urls: nil)
      blocked = current_user.present? && message.author_id != current_user.id && current_user.blocked_relationship_with?(message.author) if blocked.nil?
      attachments = blocked ? [] : message.message_attachments.to_a
      attachment_urls = preauthorized_attachment_urls
      if attachment_urls.nil? && !blocked && stream_url && SchoolContext.enabled? && attachments.any? &&
          S3Service.configured? && !message.deleted? && context&.for_user?(current_user) && !context.observer? &&
          context.owns?(message) && message.destination.visible_to?(current_user, context: context)
        attachment_urls = scoped_attachment_urls(message, context: context, actor: current_user)
      end

      effective_school_id = if SchoolContext.enabled?
        school_id || context&.school_id || message.school_id
      end
      {
        id: message.id,
        channel_id: message.channel_id,
        direct_conversation_id: message.direct_conversation_id,
        parent_message_id: message.parent_message_id,
        body: blocked ? "" : message.body.to_s,
        mention_user_ids: blocked ? [] : Array(message.mention_user_ids),
        edited_at: message.edited_at,
        deleted_at: message.deleted_at,
        pinned_at: message.pinned_at,
        pinned_by_id: message.pinned_by_id,
        created_at: message.created_at,
        updated_at: message.updated_at,
        mine: current_user && message.author_id == current_user.id,
        blocked: blocked,
        author: user_json(message.author, school_roles: school_roles, school_id: effective_school_id),
        attachments: attachments.map { |attachment| attachment_json(attachment, stream_url: stream_url, scoped_url: attachment_urls&.[](attachment.id)) },
        reactions: blocked ? [] : reaction_json(message, current_user),
        reply_count: reply_count.nil? ? reply_count(message) : reply_count,
        sent_via_label: message.sent_via_label,
        source: (blocked || message.deleted?) ? nil : MessageSource.json(message, viewer: current_user, preloaded: sources, context: context)
      }.tap do |json|
        json[:client_message_id] = message.client_message_id if message.author_id == current_user&.id
        json[:read_receipts] = read_receipts if read_receipts
      end
    end

    def latest(message, current_user: nil, blocked: nil)
      return nil unless message

      blocked = current_user.present? && message.author_id != current_user.id && current_user.blocked_relationship_with?(message.author) if blocked.nil?

      {
        id: message.id,
        body: preview(message, blocked: blocked),
        created_at: message.created_at,
        author_id: message.author_id,
        author_name: message.author.full_name
      }
    end

    def preview(message, blocked: false)
      blocked ? "Message hidden" : (message.body.presence || attachment_preview(message))
    end

    # A broadcast supplies an audience already checked by destination policy.
    def scoped_attachment_urls(message, context:, actor: nil, require_actor: true)
      return {} if message.deleted? || !S3Service.configured?

      message.message_attachments.each_with_object({}) do |attachment, urls|
        urls[attachment.id] = StorageGrant.presign_read!(context: context, actor: actor, record: attachment,
          s3_key: attachment.s3_key, purpose: "message_attachment_read", expires_in: 900, require_actor: require_actor)
      rescue StorageGrant::Denied
        next
      end
    end

    private

    def attachment_preview(message)
      count = message.message_attachments.size
      return "Attachment" if count == 1

      "#{count} attachments"
    end

    def attachment_json(attachment, stream_url: false, scoped_url: nil)
      json = {
        id: attachment.id,
        filename: attachment.filename,
        content_type: attachment.content_type,
        byte_size: attachment.byte_size,
        image: attachment.image?
      }
      if SchoolContext.enabled?
        json[:url] = scoped_url if scoped_url
      elsif stream_url && S3Service.configured?
        json[:url] = S3Service.generate_presigned_url(attachment.s3_key, expires_in: 900)
      end
      json
    end

    def reaction_json(message, current_user)
      message.message_reactions.group_by(&:emoji).map do |emoji, reactions|
        {
          emoji: emoji,
          count: reactions.size,
          reacted: current_user ? reactions.any? { |reaction| reaction.user_id == current_user.id } : false,
          users: reactions.map { |reaction| reaction_user_json(reaction.user) }
        }
      end
    end

    def reply_count(message)
      if message.association(:replies).loaded?
        message.replies.count { |reply| reply.deleted_at.nil? }
      else
        message.replies.visible.count
      end
    end

    def reaction_user_json(user)
      {
        id: user.id,
        full_name: user.full_name,
        avatar_url: user.avatar_url
      }
    end

    def user_json(user, school_roles: nil, school_id: nil)
      role = if SchoolContext.enabled?
        if school_roles&.key?(user.id)
          school_roles[user.id]
        elsif school_id
          SchoolMembership.active.where(school_id: school_id, user_id: user.id).pick(:role) || "student"
        else
          "student"
        end
      else
        user.role
      end
      {
        id: user.id,
        full_name: user.full_name,
        role: role,
        avatar_url: user.avatar_url
      }
    end
  end
end
