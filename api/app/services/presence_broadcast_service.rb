# Sends a heartbeat to the staff who can see this user in a student list:
# instructors of each cohort the user is enrolled in, and admins. Staff cohort
# lists show every enrollment status (including dropped), but never archived
# users, so the same rule applies here. A user with no enrollments appears in
# no staff presence list and is not broadcast.
class PresenceBroadcastService
  def self.user_seen(user, context: nil)
    streams = streams_for(user, context: context)
    return if streams.empty?

    payload = { event: "presence.updated", user_id: user.id, last_seen_at: user.last_seen_at }
    streams.each { |stream| ActionCable.server.broadcast(stream, payload) }
  rescue StandardError => e
    Rails.logger.warn("PresenceBroadcastService: broadcast failed: #{e.class}: #{e.message}")
  end

  def self.streams_for(user, context: nil)
    return [] if user.archived?

    if SchoolContext.enabled?
      resolved = context || SchoolContext.current
      return [] unless resolved&.for_user?(user)
      return [] unless SchoolRecipients.eligible?(school: resolved, user: user)

      cohort_ids = Enrollment.for_school(context: resolved).where(user_id: user.id).distinct.pluck(:cohort_id)
      return [] if cohort_ids.empty?

      streams = cohort_ids.sort.map { |id| PresenceChannel.cohort_stream(id, school_id: resolved.school_id) }
      streams << PresenceChannel.admin_stream(resolved.school_id)
      return streams
    end

    cohort_ids = user.enrollments.distinct.pluck(:cohort_id)
    return [] if cohort_ids.empty?

    cohort_ids.sort.map { |id| PresenceChannel.cohort_stream(id) } << PresenceChannel::ADMIN_STREAM
  end
end
