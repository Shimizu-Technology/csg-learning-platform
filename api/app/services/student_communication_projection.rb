# A bounded history of communication staff are already permitted to open.
# Cohort teaching access never grants membership in another person's DM.
class StudentCommunicationProjection
  LIMIT = 10

  def initialize(enrollment:, viewer:, context: SchoolContext.current)
    @enrollment = enrollment
    @viewer = viewer
    @context = context
  end

  def call
    @blocked = @viewer.blocked_relationship_user_ids - [ @viewer.id ]
    unblocked = !@blocked.include?(@enrollment.user_id)
    can_message = unblocked
    if SchoolContext.enabled?
      return empty_payload(can_message: false) unless @context&.for_user?(@viewer) && @context.owns?(@enrollment)

      can_message &&= @context.memberships.active.exists?(user_id: @enrollment.user_id)

      conversations = DirectConversation.visible_for(@viewer, context: @context).where(cohort_id: @enrollment.cohort_id)
        .where(id: @context.scope(DirectConversationMember).where(user_id: @enrollment.user_id).select(:direct_conversation_id))
      messages = @context.scope(Message).visible.where(direct_conversation_id: conversations.select(:id))
        .includes(:author, :message_attachments).order(created_at: :desc, id: :desc).limit(LIMIT)
      channels = Channel.visible_for(@viewer, context: @context).where(cohort_id: @enrollment.cohort_id)
      activity = @context.scope(Message).visible.where(channel_id: channels.select(:id), author_id: @enrollment.user_id)
        .includes(:author, :channel, :message_attachments).order(created_at: :desc, id: :desc).limit(LIMIT)
      meetings = PrivateMeetingBooking.where(enrollment_id: @enrollment.id)
      meetings = meetings.where(instructor_id: @viewer.id) unless @context.admin?
      channel_ids_with_activity = @context.scope(Message).visible.where(author_id: @enrollment.user_id).select(:channel_id)
    else
      conversations = DirectConversation.visible_for(@viewer).where(cohort_id: @enrollment.cohort_id)
        .where(id: DirectConversationMember.where(user_id: @enrollment.user_id).select(:direct_conversation_id))
      messages = Message.visible.where(direct_conversation_id: conversations.select(:id))
        .includes(:author, :message_attachments).order(created_at: :desc, id: :desc).limit(LIMIT)
      channels = Channel.visible_for(@viewer).where(cohort_id: @enrollment.cohort_id)
      activity = Message.visible.where(channel_id: channels.select(:id), author_id: @enrollment.user_id)
        .includes(:author, :channel, :message_attachments).order(created_at: :desc, id: :desc).limit(LIMIT)
      meetings = PrivateMeetingBooking.where(enrollment_id: @enrollment.id)
      meetings = meetings.where(instructor_id: @viewer.id) unless @viewer.admin?
      channel_ids_with_activity = Message.visible.where(author_id: @enrollment.user_id).select(:channel_id)
    end
    {
      can_message: can_message,
      channels: channels.where(id: channel_ids_with_activity).order(:position, :id).map { |channel| { id: channel.id, name: channel.name } },
      messages: messages.map { |message| message_json(message).merge(can_open: unblocked) },
      channel_activity: activity.map { |message| message_json(message).merge(can_open: true, channel_name: message.channel.name) },
      meetings: meetings.includes(:instructor).order(starts_at: :desc, id: :desc).limit(LIMIT).map { |meeting|
        { id: meeting.id, starts_at: meeting.starts_at, ends_at: meeting.ends_at, status: meeting.status, instructor_name: meeting.instructor.full_name }
      }
    }
  end

  private

  def empty_payload(can_message:)
    { can_message: can_message, channels: [], messages: [], channel_activity: [], meetings: [] }
  end

  def message_json(message)
    blocked = @blocked.include?(message.author_id)
    { id: message.id, body: MessageJson.preview(message, blocked: blocked), blocked: blocked, created_at: message.created_at, author_name: message.author.full_name,
      direct_conversation_id: message.direct_conversation_id, channel_id: message.channel_id, parent_message_id: message.parent_message_id }
  end
end
