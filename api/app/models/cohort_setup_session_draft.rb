class CohortSetupSessionDraft < ApplicationRecord
  class HostUnavailable < StandardError; end
  class InvalidActivation < StandardError; end
  class AlreadyActivated < StandardError; end

  SUMMARY_FIELDS = %i[id event_kind title description starts_at ends_at recurrence activated_event_id].freeze

  belongs_to :school
  belongs_to :cohort
  belongs_to :created_by, class_name: "User"
  belongs_to :activated_event, class_name: "OfficeHour", optional: true

  attr_readonly :school_id, :cohort_id

  validate :activated_event_matches_draft

  def activate!(host:, context:, meeting_url: nil, verified: false, starts_at: nil, ends_at: nil)
    raise HostUnavailable, "Session host is unavailable" unless context.owns?(self) && context.for_user?(host)

    self.class.transaction do
      # Account deletion takes the same user lock before changing status.
      User.lock("FOR NO KEY UPDATE").find_by(id: host.id)
      unless ClassTemplateCohortSetup.eligible_staff(context).exists?(user_id: host.id) &&
          SupportStaffAccess.can_teach_cohort?(host, cohort)
        raise HostUnavailable, "Session host is unavailable"
      end

      lock!
      next activated_event if activated_event_id

      raise InvalidActivation, "Verify the new join link before activating" unless verified == true

      start_time = self.starts_at || Iso8601TimeInput.parse_strict(starts_at)
      end_time = self.ends_at || Iso8601TimeInput.parse_strict(ends_at)
      raise InvalidActivation, "Enter a valid start and end time" unless start_time && end_time

      event = cohort.office_hours.create!(
        school_id: school_id, created_by: host, title: title, description: description,
        starts_at: start_time, ends_at: end_time, event_kind: event_kind, recurrence: recurrence,
        timezone: cohort.class_setup_snapshot.fetch("time_zone"), meeting_url: meeting_url.to_s.strip
      )
      update!(activated_event: event, starts_at: start_time, ends_at: end_time)
      event
    end
  end

  def discard!
    with_lock do
      raise AlreadyActivated, "Manage the activated session from the schedule" if activated_event_id

      destroy!
    end
  end

  private

  def activated_event_matches_draft
    return unless activated_event
    return if activated_event.school_id == school_id && activated_event.cohort_id == cohort_id && activated_event.event_kind == event_kind

    errors.add(:activated_event, "must belong to this cohort and match the draft's session type")
  end
end
