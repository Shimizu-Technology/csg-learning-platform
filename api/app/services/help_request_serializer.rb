class HelpRequestSerializer
  # Lists pass `blocks: LearningDestination.help_request_blocks(requests)`.
  # The staff record page passes its `viewer` and school `context` too, for
  # the hint helper conversations Ask Leon linked.
  def self.as_json(help_request, include_student: false, include_follow_up: false, blocks: nil, viewer: nil, context: nil)
    context_path = LearningDestination.help_request(help_request, blocks: blocks)
    context_destination = RecordDestination.from_path(context_path)
    payload = {
      id: help_request.id,
      cohort: { id: help_request.cohort_id, name: help_request.cohort.name },
      context_type: help_request.context_type,
      context_source: help_request.context_source,
      context_id: help_request.context_id,
      context_label: help_request.context_label,
      context_path: context_path,
      context_destination: context_destination,
      destination: include_student ? RecordDestination.build(kind: "help_request", id: help_request.id) : context_destination,
      category: help_request.category,
      urgency: help_request.urgency,
      status: help_request.status,
      message: help_request.message,
      staff_response: help_request.staff_response,
      acknowledged_at: help_request.acknowledged_at,
      resolved_at: help_request.resolved_at,
      canceled_at: help_request.canceled_at,
      created_at: help_request.created_at,
      updated_at: help_request.updated_at,
      owner: help_request.owner && {
        id: help_request.owner.id,
        full_name: help_request.owner.full_name
      },
      # Oldest first, staff replies and the learner's follow-ups together.
      # Requests resolved before replies existed have none; their one response
      # is `staff_response`.
      replies: help_request.replies.map { |reply| reply_json(reply) }
    }
    if include_student
      payload[:student] = {
        id: help_request.student.id,
        full_name: help_request.student.full_name,
        email: help_request.student.email
      }
    end
    # The record page only (one request), so lists never load plans per row.
    payload[:follow_up] = follow_up_json(help_request) if include_student && include_follow_up
    if include_student && include_follow_up && viewer && context
      payload[:conversation_links] = StudyHelper::ConversationAccess.help_request_links(viewer, context, help_request)
    end
    payload
  end

  def self.reply_json(reply)
    {
      id: reply.id,
      body: reply.body,
      resolved_request: reply.resolved_request,
      from_student: reply.from_student?,
      author: { id: reply.author.id, full_name: reply.author.full_name },
      created_at: reply.created_at
    }
  end

  # Staff only: the latest follow-up plan started from this request, when the
  # cohort runs follow-up plans. Students never see follow-up plans.
  def self.follow_up_json(help_request)
    school = SchoolContext.enabled? ? FeatureSwitches.for_setting(SchoolSetting.for_context(SchoolContext.current)) : nil
    return nil unless FeatureSwitches.for(cohort: help_request.cohort, school: school)["interventions"]

    scope = help_request.interventions.joins(:enrollment).where(enrollments: { cohort_id: help_request.cohort_id })
    scope = scope.where(school_id: help_request.school_id, enrollments: { school_id: help_request.school_id }) if SchoolContext.enabled? && help_request.school_id
    plan = scope.order(created_at: :desc, id: :desc).first
    plan && {
      id: plan.id,
      status: plan.status,
      destination: RecordDestination.build(kind: "follow_up", id: plan.id)
    }
  end
end
