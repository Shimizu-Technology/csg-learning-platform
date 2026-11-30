# Live "online" updates for the staff student lists (cohort detail and the
# students page). A student's heartbeat reaches only the people allowed to see
# that student: admins and the instructors assigned to one of the student's
# cohorts. Students have no presence UI, so their subscriptions are rejected.
#
# Streams are evaluated when the subscription starts, from a fresh read of the
# user. Under activation, each forwarded event also rechecks fresh school
# membership and presence access so an idle revoked subscriber cannot receive
# stale presence events even if a disconnect signal was missed.
class PresenceChannel < ApplicationCable::Channel
  ADMIN_STREAM = "presence:admins".freeze

  def self.admin_stream(school_id = nil)
    return ADMIN_STREAM unless SchoolContext.enabled? && school_id

    "school:#{school_id}:#{ADMIN_STREAM}"
  end

  def self.cohort_stream(cohort_id, school_id: nil)
    return "presence:cohort:#{cohort_id}" unless SchoolContext.enabled? && school_id

    "school:#{school_id}:presence:cohort:#{cohort_id}"
  end

  def subscribed
    if SchoolContext.enabled?
      context = fresh_school_context
      unless context
        reject
        close_unauthorized_connection!
        return
      end

      user = User.find_by(id: current_user.id)
      return reject unless user && SchoolRecipients.eligible?(school: context, user: user, roles: SchoolRecipients::STAFF_ROLES)

      if SchoolRecipients.eligible?(school: context, user: user, roles: :admin)
        stream_presence(self.class.admin_stream(context.school_id), admin_only: true)
        return
      end

      context.assignments_for(user).pluck(:cohort_id).each do |cohort_id|
        stream_presence(self.class.cohort_stream(cohort_id, school_id: context.school_id), cohort_id: cohort_id)
      end
      return
    end

    user = User.find_by(id: current_user.id)
    return reject if user.nil? || user.archived? || !LegacyCsgMembership.authorize(user)&.staff?
    return stream_from(ADMIN_STREAM) if user.admin?

    # Same rule as User#accessible_cohorts for an instructor: assigned cohorts only.
    # An instructor with no assignments stays subscribed but receives nothing.
    user.cohort_instructor_assignments.pluck(:cohort_id).each do |cohort_id|
      stream_from self.class.cohort_stream(cohort_id)
    end
  end

  private

  def stream_presence(stream, admin_only: false, cohort_id: nil)
    stream_from(stream, coder: ActiveSupport::JSON) do |payload|
      unless presence_delivery_authorized?(admin_only: admin_only, cohort_id: cohort_id)
        stop_all_streams
        close_unauthorized_connection!
        next
      end

      transmit(payload)
    end
  end

  def presence_delivery_authorized?(admin_only: false, cohort_id: nil)
    context = fresh_school_context
    return false unless context

    user = User.find_by(id: current_user.id)
    return false unless user

    if admin_only
      SchoolRecipients.eligible?(school: context, user: user, roles: :admin)
    else
      return false unless SchoolRecipients.eligible?(school: context, user: user, roles: SchoolRecipients::STAFF_ROLES)
      return true if context.admin?

      cohort_id.present? && context.assignments_for(user).exists?(cohort_id: cohort_id)
    end
  end
end
