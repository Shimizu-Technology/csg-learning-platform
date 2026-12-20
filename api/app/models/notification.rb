class Notification < ApplicationRecord
  include ProviderEmailProvenance

  attr_readonly :school_id

  enum :notification_type, {
    announcement: 0,
    message: 1,
    direct_message: 2,
    recording: 3,
    redo: 4,
    system: 5,
    submission: 6,
    help_request: 7,
    intervention: 8,
    # Admin alerts (L-3.5): new Safety items and course purchases.
    content_report: 9,
    data_deletion_request: 10,
    course_purchase: 11,
    # Review requests, reviews and comments on files in a student's folder.
    cohort_file: 12,
    # Leon's alert for a worrying message to the hint helper (unscoped, owner only).
    study_helper_alert: 13
  }

  ADMIN_ONLY_TYPES = %w[content_report data_deletion_request course_purchase].freeze
  # Delivery alerts, send holds (W5-SIGNALS), and AI budget warnings are system notices for admins.
  ADMIN_ONLY_NOTIFIABLES = %w[SchoolDeliveryAlert CohortEmailAttentionItem AiSpendLedger].freeze

  belongs_to :school, optional: true
  belongs_to :user
  belongs_to :actor, class_name: "User", optional: true
  belongs_to :notifiable, polymorphic: true

  def self.pending_counts_for(user, contexts:)
    excluded_authors = [ user.id, *user.blocked_relationship_user_ids ]
    cursor_join = sanitize_sql_array([
      "INNER JOIN direct_conversation_members current_members ON current_members.direct_conversation_id = messages.direct_conversation_id AND current_members.user_id = ? AND current_members.school_id = messages.school_id",
      user.id
    ])
    notifications = contexts.map do |context|
      user.notifications.visible_to(user, context: context).unread.where.not(notification_type: :direct_message)
    end
    unread_dms = contexts.map do |context|
      conversations = DirectConversation.visible_for(user, context: context)
      messages = context.scope(Message).visible.where(direct_conversation_id: conversations.select(:id))
        .where.not(author_id: excluded_authors).joins(cursor_join)
      MessageReadCursor.after_joined(messages, "current_members")
    end
    notification_counts = counts_by_school(notifications, "notifications")
    dm_counts = counts_by_school(unread_dms, "messages")
    contexts.index_by(&:school_id).transform_values do |context|
      {
        unread_notification_count: notification_counts.fetch(context.school_id, 0),
        unread_dm_count: dm_counts.fetch(context.school_id, 0)
      }
    end
  end

  # Each branch applies that school's role and visibility predicates. One
  # round trip per counter keeps the membership picker independent of school count.
  def self.counts_by_school(scopes, table)
    sql = scopes.map do |scope|
      scope.reselect("#{table}.school_id", "COUNT(*)").reorder(nil).group("#{table}.school_id").to_sql
    end.join(" UNION ALL ")
    with_connection { |connection| connection.select_rows(sql).to_h }
  end
  private_class_method :counts_by_school

  # Called under the notification row lock after a writer validates a newer
  # occurrence and resolves its school and recipient from the source.
  def reopen_legacy_push!(school_id:)
    self.class.where(id: id).update_all(school_id: school_id, legacy_push_retirement_reason: nil,
      legacy_push_retirement_audit: { reason: legacy_push_retirement_reason, reopened_at: Time.current.iso8601(6) })
    reload
  end

  # Platform routing is valid only for an unscoped alert to the current owner.
  def self.platform_routed_pushes
    owner = PlatformOwner.user
    return none unless owner

    unscoped_alerts = where(school_id: nil, user_id: owner.id)
    unscoped_alerts.where(notifiable_type: "DataDeletionRequest", notification_type: :data_deletion_request)
      .or(unscoped_alerts.where(notifiable_type: "CoursePurchase", notification_type: :course_purchase,
        notifiable_id: CoursePurchase.needs_fulfillment_attention.where(school_id: nil).select(:id)))
      .or(unscoped_alerts.where(notifiable_type: "CoursePaymentEvent", notification_type: :course_purchase,
        notifiable_id: CoursePaymentEvent.where(school_id: nil).select(:id)))
      .or(unscoped_alerts.where(notifiable_type: "StudyHelperFlag", notification_type: :study_helper_alert))
  end

  def push_delivery_allowed?
    return legacy_push_retirement_reason.nil? if school_id

    self.class.platform_routed_pushes.exists?(id: id)
  end

  def push_school_fields(payload, native: false, multi_school: nil)
    return payload unless SchoolContext.enabled?

    event_school = school || School.find_by(id: notifiable.try(:school_id))
    return payload unless event_school

    brand = SchoolBranding.for_school(event_school)
    multi_school = SchoolBranding.multiple_notification_schools?(user) if multi_school.nil?
    slug = brand.slug

    title = SchoolBranding.notification_title(payload[:title], brand, user, multi_school: multi_school)
    if !brand.deployment? && !multi_school && !payload[:body].to_s.start_with?("#{brand.product_name} · ")
      payload = payload.merge(body: [ brand.product_name, payload[:body].presence ].compact.join(" · "))
    end
    if native
      payload.merge(title: title, data: payload.fetch(:data).merge(school_slug: slug))
    else
      payload.merge(title: title, school_slug: slug).tap do |fields|
        fields[:icon] = brand.logo_url if brand.logo_url.present?
      end
    end
  end

  validates :notification_type, presence: true
  validates :title, presence: true
  validates :path, presence: true
  validate :actor_belongs_to_school

  scope :recent, -> { order(created_at: :desc) }
  scope :unread, -> { where(read_at: nil) }
  scope :visible_to, lambda { |user, context: SchoolContext.current|
    visible = where.not(notifiable_type: "School").or(where(notifiable_type: "School").where.not("path LIKE ?", "#{LearnerWorkExport::PENDING_PREFIX}%"))
    # A newer release saves these, and this one can't open them after a rollback.
    visible = visible.where.not(notifiable_type: "CoursePaymentEvent")
    if SchoolContext.enabled?
      context = SchoolContext.required(context, "Notification.visible_to")
      next none unless context&.for_user?(user) && !context.observer?

      scope = visible.where(school_id: context.school_id)
      visible_message_ids = context.scope(Message).where(channel_id: Channel.visible_for(user, context: context).select(:id))
        .or(context.scope(Message).where(direct_conversation_id: DirectConversation.visible_for(user, context: context).select(:id))).select(:id)
      scope = scope.where.not(notifiable_type: "Message")
        .or(scope.where(notifiable_type: "Message", notifiable_id: visible_message_ids))
      visible_announcement_ids = Announcement.visible_for(user, context: context).select(:id)
      refused_draft_ids = context.scope(Announcement).draft.where(author_id: user.id).where.not(schedule_failure: [ nil, "" ]).select(:id)
      scope = scope.where.not(notifiable_type: "Announcement")
        .or(scope.where(notifiable_type: "Announcement", notifiable_id: visible_announcement_ids))
        .or(scope.where(notifiable_type: "Announcement", notifiable_id: refused_draft_ids, notification_type: :system, user_id: user.id))
      blocked_actor_ids = user.blocked_relationship_user_ids
      scope = blocked_actor_ids.empty? ? scope : scope.where.not(notification_type: %i[message direct_message], actor_id: blocked_actor_ids)
      owned_case_ids = if context.staff?
        cases = Intervention.joins(:enrollment)
          .where(enrollments: { school_id: context.school_id, cohort_id: context.accessible_cohorts(user).select(:id) })
        cases.where(owner_id: user.id).or(cases.trigger_type_attendance.where(school_id: context.school_id)).select(:id)
      else
        Intervention.none.select(:id)
      end
      if context.admin?
        if CohortEmailAttentionItem.table_exists?
          attention_ids = CohortEmails::AttentionManager.visible_in_school(context.school_id).select(:id)
          scope = scope.where.not(notifiable_type: "CohortEmailAttentionItem")
            .or(scope.where(notifiable_type: "CohortEmailAttentionItem", notifiable_id: attention_ids))
        end
      else
        scope = scope.where.not(notification_type: ADMIN_ONLY_TYPES).where.not(notifiable_type: ADMIN_ONLY_NOTIFIABLES)
      end
      scope = if context.staff?
        scope.where.not(notifiable_type: "CohortFile")
          .or(scope.where(notifiable_type: "CohortFile", notifiable_id: CohortFile.where(cohort_id: context.accessible_cohorts(user).select(:id)).select(:id)))
      else
        readable_file = CohortFile.student_visible.where(student_id: [ nil, user.id ]).where("cohort_files.id = notifications.notifiable_id")
          .where(Enrollment.for_school(context: context).with_read_access.where(user_id: user.id).where("enrollments.cohort_id = cohort_files.cohort_id")
            .where("enrollments.status <> ? OR COALESCE(enrollments.paused_at, enrollments.read_cutoff_at) >= notifications.created_at",
              Enrollment.statuses.fetch("paused")).arel.exists)
        scope.where.not(notifiable_type: "CohortFile").or(scope.where(notifiable_type: "CohortFile").where(readable_file.arel.exists))
      end
      scope = scope.where.not(notifiable_type: "Intervention")
        .or(scope.where(notifiable_type: "Intervention", notifiable_id: owned_case_ids))
      if PlatformOwner.granted_to?(user)
        scope = scope.or(where(school_id: nil, user_id: user.id, notifiable_type: "AiSpendLedger"))
          .or(where(school_id: nil, user_id: user.id, notifiable_type: "StudyHelperFlag", notification_type: :study_helper_alert))
          .or(where(school_id: nil, user_id: user.id, notifiable_type: %w[CoursePurchase CoursePaymentEvent], notification_type: :course_purchase))
      end
      next scope
    end

    visible_message_ids = Message.where(channel_id: Channel.visible_for(user).select(:id))
      .or(Message.where(direct_conversation_id: DirectConversation.visible_for(user).select(:id))).select(:id)
    scope = where.not(notifiable_type: "Message")
      .or(where(notifiable_type: "Message", notifiable_id: visible_message_ids))
    scope = scope.merge(visible).where.not(notifiable_type: "CohortEmailAttentionItem")
      .where.not(notifiable_type: "School", notifiable_id: School.where.not(id: School::CSG_ID).select(:id))
      .where.not(notifiable_type: "Announcement", notifiable_id: Announcement.outside_legacy_csg.select(:id))
    blocked_actor_ids = user.blocked_relationship_user_ids
    scope = blocked_actor_ids.empty? ? scope : scope.where.not(notification_type: %i[message direct_message], actor_id: blocked_actor_ids)
    owned_case_ids = if user.staff?
      cases = Intervention.joins(:enrollment).where(enrollments: { cohort_id: user.accessible_cohorts.select(:id) })
      cases.where(owner_id: user.id).or(cases.trigger_type_attendance.where(school_id: School::CSG_ID)).select(:id)
    else
      Intervention.none.select(:id)
    end
    # An admin alert stays with the role: someone who is no longer an admin stops seeing it.
    scope = scope.where.not(notification_type: ADMIN_ONLY_TYPES).where.not(notifiable_type: ADMIN_ONLY_NOTIFIABLES) unless user.admin?
    # A file notice stays with access to the file: staff of its cohort, or the
    # student whose student-visible folder item it is, while still enrolled,
    # and for a paused student only events from before the pause.
    scope = if user.staff?
      scope.where.not(notifiable_type: "CohortFile")
        .or(scope.where(notifiable_type: "CohortFile", notifiable_id: CohortFile.where(cohort_id: user.accessible_cohorts.select(:id)).select(:id)))
    else
      readable_file = CohortFile.student_visible.where(student_id: [ nil, user.id ]).where("cohort_files.id = notifications.notifiable_id")
        .where(Enrollment.with_read_access.where(user_id: user.id).where("enrollments.cohort_id = cohort_files.cohort_id")
          .where("enrollments.status <> ? OR COALESCE(enrollments.paused_at, enrollments.read_cutoff_at) >= notifications.created_at",
            Enrollment.statuses.fetch("paused")).arel.exists)
      scope.where.not(notifiable_type: "CohortFile").or(scope.where(notifiable_type: "CohortFile").where(readable_file.arel.exists))
    end
    scope.where.not(notifiable_type: "Intervention")
      .or(scope.where(notifiable_type: "Intervention", notifiable_id: owned_case_ids))
  }

  # Keep the wire path compatible with installed clients; exact context is additive.
  def legacy_path
    return LearnerWorkExport::PROFILE_PATH if learner_work_archive?

    # Installed mobile builds route help requests only by the bare path.
    return path.split(/[?#]/, 2).first if path.match?(%r{\A/(?:lessons/\d+|recordings|(?:admin/)?meetings|admin/help-requests/\d+)(?:[?#]|$)})

    path
  end

  def staff_recipient?
    return user.staff? unless SchoolContext.enabled?
    return false unless school_id

    SchoolMembership.active.exists?(school_id: school_id, user_id: user_id, role: SchoolRecipients::STAFF_ROLES)
  end

  def destination_path(staff_viewer: nil)
    return LearnerWorkExport::PROFILE_PATH if learner_work_archive?

    if notifiable.is_a?(Submission) || notifiable.is_a?(HelpRequest)
      staff = staff_viewer.nil? ? staff_recipient? : staff_viewer
    end
    return LearningDestination.submission(notifiable) if notifiable.is_a?(Submission) && !staff
    return LearningDestination.help_request(notifiable, open: true) if notifiable.is_a?(HelpRequest) && !staff
    # Older staff rows stored the bare request path; every row opens it with its cohort and student.
    return NotificationDeliveryService.staff_help_request_path(notifiable) if notifiable.is_a?(HelpRequest)
    if notifiable.is_a?(PrivateMeetingBookingEvent)
      booking = notifiable.private_meeting_booking
      return "#{legacy_path}?cohort_id=#{booking.cohort_id}&booking_id=#{booking.id}&week=#{booking.week_number}"
    end
    # The update's cohort travels with it, so the page doesn't fall back to the last cohort viewed (L-1.10).
    if notification_type == "announcement"
      cohort_id = notifiable.try(:cohort_id)
      return cohort_id ? "/announcements/#{notifiable_id}?cohort_id=#{cohort_id}" : "/announcements/#{notifiable_id}"
    end

    path
  end

  def destination(resolved_path = destination_path)
    # A file notice's path names the item to open (`file`, and `student` for
    # staff), which no record descriptor carries; clients follow the path.
    return nil if notifiable_type == "CohortFile"
    # The cohort descriptor has no Communication tab or attention anchor.
    return nil if notifiable_type == "CohortEmailAttentionItem"

    if notifiable.is_a?(Recording)
      return RecordDestination.build(kind: "recording", id: notifiable.id, context: { cohort_id: notifiable.cohort_id })
    end
    descriptor = RecordDestination.from_path(resolved_path)
    if descriptor && notifiable_type == "Message"
      descriptor[:anchor]["message_id"] = notifiable_id
    end
    descriptor
  end

  def read?
    read_at.present?
  end

  def mark_read!
    update!(read_at: Time.current) unless read?
  end

  private

  def learner_work_archive?
    system? && notifiable_type == "School" && path.end_with?("#download-my-work")
  end

  def actor_belongs_to_school
    return unless SchoolContext.enabled? && school_id.present? && actor_id.present?
    return if SchoolMembership.exists?(school_id: school_id, user_id: actor_id)

    errors.add(:actor, "must belong to the same school")
  end
end
