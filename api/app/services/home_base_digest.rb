# A bounded, explicit allowlist for Leon's unattended morning brief.
class HomeBaseDigest
  LIMIT = 20

  def initialize(user, now: Time.current, context: SchoolContext.current)
    @user = user
    @now = now
    @context = SchoolContext.enabled? ? SchoolContext.required(context, "HomeBaseDigest") : nil
    @cohort_ids = if SchoolContext.enabled?
      @context ? @context.accessible_cohorts(user).select(:id) : Cohort.none.select(:id)
    else
      user.accessible_cohorts.select(:id)
    end
    @blocked_user_ids = user.blocked_relationship_user_ids
  end

  def call
    {
      generated_at: @now.iso8601,
      unread_direct_messages: direct_messages,
      unread_mentions: mentions,
      help_requests: help_requests,
      grading: grading,
      upcoming_private_meetings: meetings,
      due_interventions: due_cases(school_rows(Intervention).due(@now), :next_follow_up_at),
      due_recovery_plans: due_cases(school_rows(RecoveryPlan).due(@now), :next_check_in_at)
    }
  end

  private

  def school_rows(model)
    return model unless SchoolContext.enabled?

    @context ? @context.scope(model) : model.none
  end

  def direct_messages
    return [] if SchoolContext.enabled? && @context.nil?

    conversations = DirectConversation.visible_for(@user, context: @context)
    unread = joined_unread(school_rows(Message).visible.where(direct_conversation_id: conversations.select(:id)), :direct)
    ids = unread.group(:direct_conversation_id)
      .order(Arel.sql("MAX(messages.created_at) DESC, MAX(messages.id) DESC")).limit(LIMIT).pluck(:direct_conversation_id)
    counts = unread.where(direct_conversation_id: ids).group(:direct_conversation_id).count
    titles = conversation_titles_for(conversations, ids)
    ids.filter_map do |id|
      next unless titles.key?(id) && counts[id].to_i.positive?
      latest = unread.where(direct_conversation_id: id).includes(:author).order(created_at: :desc, id: :desc).first
      # Reading/archiving/deleting in the app may change the queue between queries.
      next unless latest

      {
        conversation_id: id, conversation: safe_text(titles.fetch(id)),
        unread_count: counts.fetch(id), latest_message_at: latest.created_at.iso8601,
        **message_fields(latest), age_seconds: age(latest.created_at)
      }
    end
  end

  def conversation_titles_for(conversations, ids)
    return {} if ids.empty?

    if @context
      visible_ids = conversations.where(id: ids).pluck(:id)
      return {} if visible_ids.empty?

      members_by_conversation = @context.scope(DirectConversationMember)
        .where(direct_conversation_id: visible_ids)
        .where.not(user_id: @user.id)
        .includes(:user)
        .order(:user_id)
        .group_by(&:direct_conversation_id)
      visible_ids.index_with do |id|
        members_by_conversation.fetch(id, []).filter_map { |member| member.user&.full_name }.join(", ")
      end
    else
      conversations.where(id: ids).includes(:users).each_with_object({}) do |conversation, titles|
        titles[conversation.id] = conversation.title_for(@user)
      end
    end
  end

  def mentions
    return [] if SchoolContext.enabled? && @context.nil?

    unread = joined_unread(school_rows(Message).visible.where(channel_id: Channel.visible_for(@user, context: @context).select(:id)), :channel)
      .where.not(author_id: @blocked_user_ids).includes(:author, :channel)
    rows = []
    # Bound memory even when a channel has a long unread history without mentions.
    unread.find_each(cursor: [ :created_at, :id ], order: [ :desc, :desc ], batch_size: 100) do |message|
      next unless MessageMentions.user_ids_for(message, [ @user ]).include?(@user.id) || MessageMentions.channel_mention?(message)

      rows << { message_id: message.id, channel_id: message.channel_id, channel: safe_text(message.channel.name),
                created_at: message.created_at.iso8601, age_seconds: age(message.created_at), **message_fields(message) }
      break if rows.size >= LIMIT
    end
    rows
  end

  def joined_unread(scope, kind)
    if kind == :direct
      table, foreign_key, alias_name = "direct_conversation_members", "direct_conversation_id", "current_members"
    else
      table, foreign_key, alias_name = "channel_read_states", "channel_id", "message_read_states"
    end
    join = if @context
      ApplicationRecord.sanitize_sql_array([
        "LEFT JOIN #{table} #{alias_name} ON #{alias_name}.#{foreign_key} = messages.#{foreign_key} AND #{alias_name}.user_id = ? AND #{alias_name}.school_id = ?",
        @user.id, @context.school_id
      ])
    else
      ApplicationRecord.sanitize_sql_array([
        "LEFT JOIN #{table} #{alias_name} ON #{alias_name}.#{foreign_key} = messages.#{foreign_key} AND #{alias_name}.user_id = ?",
        @user.id
      ])
    end
    MessageReadCursor.after_joined(scope.where.not(author_id: @user.id).joins(join), alias_name)
  end

  def message_fields(message)
    blocked = @blocked_user_ids.include?(message.author_id)
    { sender_name: safe_text(message.author.full_name), snippet: blocked ? "Message hidden" : safe_text(message.body) }
  end

  def help_requests
    school_rows(HelpRequest).active_queue.where(cohort_id: @cohort_ids).includes(:student).queue_order.order(:id).limit(LIMIT).map do |request|
      { id: request.id, student_name: safe_text(request.student.full_name), cohort_id: request.cohort_id,
        status: request.status, urgency: request.urgency, owner_id: request.owner_id,
        created_at: request.created_at.iso8601, age_seconds: age(request.created_at) }
    end
  end

  def grading
    return [] if SchoolContext.enabled? && @context.nil?

    enrollments = @context ? Enrollment.for_school(context: @context) : Enrollment
    scope = school_rows(Submission).where(enrollment_id: enrollments.where(cohort_id: @cohort_ids).select(:id))
    # Select latest across ALL attempts before excluding graded work.
    latest = scope.select("DISTINCT ON (enrollment_id, user_id, content_block_id) submissions.id")
      .order(:enrollment_id, :user_id, :content_block_id, created_at: :desc, id: :desc)
    cohort_names = school_rows(Cohort).where(id: @cohort_ids).pluck(:id, :name).to_h
    module_names = if @context
      CurriculumModule.where(curriculum_id: @context.scope(Curriculum).select(:id)).pluck(:id, :name).to_h
    else
      CurriculumModule.pluck(:id, :name).to_h
    end
    school_rows(Submission).where(id: latest, grade: nil).joins(:enrollment, content_block: :lesson)
      .group("enrollments.cohort_id", "lessons.module_id")
      .order(Arel.sql("MIN(submissions.created_at), enrollments.cohort_id, lessons.module_id")).limit(LIMIT)
      .pluck("enrollments.cohort_id", "lessons.module_id", Arel.sql("COUNT(*)"), Arel.sql("MIN(submissions.created_at)")).map do |cohort_id, module_id, count, oldest|
        { cohort_id: cohort_id, cohort: safe_text(cohort_names[cohort_id]), module_id: module_id, module: safe_text(module_names[module_id]), count: count, oldest_waiting_at: oldest.iso8601,
          oldest_waiting_age_seconds: age(oldest) }
      end
  end

  def meetings
    school_rows(PrivateMeetingBooking).confirmed.where(instructor_id: @user.id, cohort_id: @cohort_ids, starts_at: @now..(@now + 2.days))
      .includes(:student).order(:starts_at, :id).limit(LIMIT).map do |meeting|
        { id: meeting.id, student_name: safe_text(meeting.student.full_name), cohort_id: meeting.cohort_id,
          starts_at: meeting.starts_at.iso8601, ends_at: meeting.ends_at.iso8601 }
      end
  end

  def due_cases(scope, date_field)
    return [] if SchoolContext.enabled? && @context.nil?

    scoped = scope.where(owner_id: @user.id).joins(:enrollment).where(enrollments: { cohort_id: @cohort_ids })
    scoped = scoped.where(enrollments: { school_id: @context.school_id }) if @context
    scoped.includes(enrollment: :user).order(date_field, :id).limit(LIMIT).map do |record|
      due = record.public_send(date_field)
      { id: record.id, student_name: safe_text(record.enrollment.user.full_name), cohort_id: record.enrollment.cohort_id,
        due_at: due.iso8601, overdue_seconds: age(due) }
    end
  end

  def age(timestamp)
    [ (@now - timestamp).to_i, 0 ].max
  end

  # No contact details from message previews or user-controlled labels.
  def safe_text(value)
    normalized = MarkdownExcerpt.call(value.to_s, max_length: Float::INFINITY)
    redacted = normalized.gsub(/[^\s@]+@[^\s@]+\.[^\s@]+/, "[email redacted]")
      .gsub(/(?<!\w)\+?\d[\d ().-]{5,}\d(?!\w)/, "[phone redacted]")
    redacted.truncate(200, omission: "…")
  end
end
