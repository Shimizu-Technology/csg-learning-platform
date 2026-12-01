# The notification ID is shared by the queued job and both providers. Record
# the activation decision on that row without changing its content or read state.
class LegacyPushSettlement
  BATCH_SIZE = 500
  SOURCE_PARENTS = {
    "Announcement" => :cohort,
    "Message" => %i[channel direct_conversation],
    "LearnerNudge" => { enrollment: :cohort },
    "PrivateMeetingBookingEvent" => { private_meeting_booking: :cohort },
    "Enrollment" => :cohort,
    "Submission" => [ :content_block, { enrollment: :cohort } ],
    "HelpRequest" => :cohort,
    "Intervention" => { enrollment: :cohort },
    "CoursePurchase" => :cohort
  }.freeze

  def self.pending
    pending = Notification.where(notifiable_type: "Announcement", notifiable_id: Announcement.push_pending.select(:id))
      .or(Notification.where(notifiable_type: "LearnerNudge", notifiable_id: LearnerNudge.push_pending.select(:id)))
      .or(Notification.where(notifiable_type: "Message", notifiable_id: Message.visible
        .where(delivery_push_requested: true, notifications_delivered_at: nil).select(:id)))
      .or(Notification.where(id: SubmissionGradeNotificationIntent.where(status: "sent").where.not(push_available_at: nil).select(:notification_id)))

    # Solid Queue lives in the primary database in this app. Arguments are
    # Active Job's serialized payload. Match the entire source/notice tuple.
    pending.or(Notification.where(<<~SQL.squish, "PushNotificationJob"))
      (notifications.notifiable_type, notifications.notifiable_id::text, notifications.id::text) IN (
        SELECT job.payload->'arguments'->>0, job.payload->'arguments'->>1, notice.id
        FROM (
          SELECT arguments::jsonb AS payload FROM solid_queue_jobs
          WHERE finished_at IS NULL AND class_name = ?
        ) job
        CROSS JOIN LATERAL jsonb_array_elements_text(
          CASE WHEN jsonb_typeof(job.payload->'arguments'->2) = 'array'
            THEN job.payload->'arguments'->2 ELSE '[]'::jsonb END
        ) AS notice(id)
      )
    SQL
  end

  def self.run(scope = pending, apply: false)
    new(apply:).run(scope)
  end

  def self.unsettled(scope)
    scope.where(school_id: nil, legacy_push_retirement_reason: nil)
  end

  def self.delivery_scope(scope)
    members = SchoolMembership.active.where.not(role: :observer).where(
      "school_memberships.school_id = notifications.school_id AND school_memberships.user_id = notifications.user_id"
    )
    scope.where(legacy_push_retirement_reason: nil, school_id: School.where(slug: SchoolContext.active_slugs).select(:id))
      .where(user_id: User.not_archived.select(:id)).where(members.arel.exists)
  end

  def initialize(apply:)
    @apply = apply
  end

  def run(scope)
    counts = Hash.new(0)
    self.class.unsettled(scope).in_batches(of: BATCH_SIZE) do |batch|
      if @apply
        Notification.transaction { settle(batch.order(:id).lock.to_a, counts) }
      else
        settle(batch.to_a, counts)
      end
    end
    counts
  end

  private

  def settle(notices, counts)
    return if notices.empty?

    active_memberships = SchoolMembership.active.where(user_id: notices.map(&:user_id)).pluck(:user_id, :school_id, :role).group_by(&:first)
    unarchived_ids = User.not_archived.where(id: notices.map(&:user_id)).pluck(:id).to_set
    notices.group_by(&:notifiable_type).each do |type, group|
      parents = SOURCE_PARENTS[type]
      model = type.safe_constantize
      records = if model && model < ApplicationRecord
        source = model.where(id: group.map(&:notifiable_id))
        source = source.preload(*Array.wrap(parents)) if parents
        source.index_by(&:id)
      else
        {}
      end
      group.group_by do |notice|
        record = records[notice.notifiable_id]
        outcome(record, parents, active_memberships.fetch(notice.user_id, []), unarchived_ids.include?(notice.user_id))
      end.each do |result, rows|
        counts[result.is_a?(Integer) ? "stamped_school_#{result}" : result] += rows.size
        next unless @apply

        changes = result.is_a?(Integer) ? { school_id: result } : { legacy_push_retirement_reason: result }
        Notification.where(id: rows.map(&:id)).update_all(changes)
      end
    end
  end

  def outcome(record, parents, memberships, unarchived)
    return "missing_notifiable" unless record
    return "no_school_push_contract" unless parents

    school_id = record.is_a?(CoursePurchase) ? record.cohort&.school_id : record.school_id
    # Other push paths require the source itself to have been ownership stamped.
    # A cohort alone cannot make an unstamped message or enrollment routable.
    return "unscoped_notifiable" unless school_id
    return "inconsistent_source_school" unless source_matches?(record, school_id)
    return "ambiguous_recipient" if memberships.size > 1
    return "ineligible_recipient" unless unarchived && memberships.any? { |_, sid, role| sid == school_id && role != "observer" }

    school_id
  end

  def source_matches?(record, school_id)
    case record
    when Message
      record.destination&.school_id == school_id
    when Announcement
      record.cohort_id.nil? || record.cohort&.school_id == school_id
    when Enrollment, HelpRequest, CoursePurchase
      record.cohort&.school_id == school_id
    when PrivateMeetingBookingEvent
      booking = record.private_meeting_booking
      booking&.school_id == school_id && booking.cohort&.school_id == school_id
    when LearnerNudge, Intervention
      enrollment = record.enrollment
      enrollment&.school_id == school_id && enrollment.cohort&.school_id == school_id
    when Submission
      record.content_block&.school_id == school_id &&
        (record.enrollment_id.nil? || (record.enrollment&.school_id == school_id && record.enrollment.cohort&.school_id == school_id))
    end
  end
end
