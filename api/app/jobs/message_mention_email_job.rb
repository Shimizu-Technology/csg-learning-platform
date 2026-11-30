class MessageMentionEmailJob < ApplicationJob
  queue_as :default

  def perform(message_id, mentioned_user_ids, skip_user_ids = [])
    return if mentioned_user_ids.blank?

    message = Message.includes(:author, :channel, :direct_conversation).find_by(id: message_id)
    return unless message
    return if message.deleted?
    if SchoolContext.enabled?
      destination = message.destination
      return if message.school_id.nil? || destination.nil? || destination.school_id != message.school_id
    end

    recipient_ids = Array(mentioned_user_ids).map(&:to_i).uniq - Array(skip_user_ids).map(&:to_i)
    blocked_user_ids = UserBlock.related_user_ids(message.author_id, recipient_ids)
    recipient_scope = SchoolContext.enabled? ? message.destination.recipients(context: nil) : message.destination.recipients

    recipient_scope.where(id: recipient_ids).where.not(id: blocked_user_ids).find_each do |user|
      next unless user.message_email_notifications_enabled?

      NotificationEmailService.send_message_mention(user: user, message: message)
    end
  end
end
