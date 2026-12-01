module Api
  module V1
    class PrivateMeetingsController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary
      include PrivateMeetingErrorHandling

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_student!

      def index
        enrollments = school_enrollments.where(user_id: current_user.id).with_read_access.includes(cohort: [ :workspace, :support_instructor, { private_meeting_config: :instructor } ])
        confirmed_bookings = school_private_meeting_bookings.where(student_id: current_user.id).confirmed.select(:starts_at, :ends_at).to_a
        school = current_school_context ? scoped_school_features : FeatureSwitches.school
        cohorts = enrollments.filter_map do |enrollment|
          cohort = enrollment.cohort
          config = cohort.private_meeting_config
          next unless config
          next if current_school_context && !current_school_context.owns?(config)

          eligible = PrivateMeetingScheduler.eligible?(enrollment, features: FeatureSwitches.for(cohort: cohort, school: school), context: current_school_context)
          bookings_scope = school_private_meeting_bookings.where(enrollment_id: enrollment.id)
          bookings = bookings_scope.includes(:instructor, private_meeting_booking_events: :actor).order(:starts_at).to_a
          upcoming_bookings = bookings.select { |booking| booking.confirmed? && booking.ends_at > Time.current }
          next unless eligible || upcoming_bookings.any?
          visible_bookings = eligible ? bookings : upcoming_bookings

          contact = messageable_contact_for(enrollment, config)

          if eligible
            slots = school_private_meeting_slots.where(private_meeting_config_id: config.id).active.where("starts_at >= ?", Time.current + config.reschedule_cutoff_hours.hours).includes(:instructor).order(:starts_at).to_a
            booked_ids = school_private_meeting_bookings.confirmed.where(private_meeting_slot_id: slots.map(&:id)).pluck(:private_meeting_slot_id)
            unavailable_ids = slots.filter_map do |slot|
              slot.id if confirmed_bookings.any? { |booking| booking.starts_at < slot.ends_at && slot.starts_at < booking.ends_at }
            end
            bookable_week_numbers = (1..config.weeks).select do |week|
              PrivateMeetingScheduler.student_can_book_week?(bookings: bookings, week: week, max_student_changes: config.max_student_changes, school_id: cohort.school_id)
            end
          else
            slots = []
            booked_ids = []
            unavailable_ids = []
            bookable_week_numbers = []
          end
          {
            id: cohort.id,
            name: cohort.name,
            start_date: cohort.start_date,
            end_date: cohort.end_date,
            instructor_id: config.instructor_id,
            instructor_name: config.instructor.full_name,
            message_instructor_id: contact&.id,
            message_instructor_name: contact&.full_name,
            booking_enabled: eligible,
            weeks: config.weeks,
            timezone: config.timezone,
            duration_minutes: config.duration_minutes,
            reschedule_cutoff_hours: config.reschedule_cutoff_hours,
            max_student_changes: config.max_student_changes,
            bookable_week_numbers: bookable_week_numbers,
            bookings: visible_bookings.map { |booking| PrivateMeetingSerializer.booking(booking, class_zone: config.timezone, viewer: current_user) },
            slots: slots.map { |slot| PrivateMeetingSerializer.slot(slot, booked_ids: booked_ids | unavailable_ids, class_zone: config.timezone, viewer: current_user) }
          }
        end
        render json: { cohorts: cohorts }
      end

      def create
        slot = school_private_meeting_slots.includes(private_meeting_config: :cohort).find(params.require(:slot_id))
        require_feature!("private_meetings", slot.private_meeting_config.cohort)
        return if performed?
        booking = PrivateMeetingScheduler.book!(student: current_user, slot: slot, context: current_school_context)
        render json: { booking: PrivateMeetingSerializer.booking(booking) }, status: :created
      end

      def update
        booking = school_private_meeting_bookings.where(student_id: current_user.id).confirmed.find(params[:id])
        require_feature!("private_meetings", booking.cohort)
        return if performed?
        slot = school_private_meeting_slots.includes(private_meeting_config: :cohort).find(params.require(:slot_id))
        require_feature!("private_meetings", slot.private_meeting_config.cohort)
        return if performed?
        booking = PrivateMeetingScheduler.reschedule!(booking: booking, slot: slot, actor: current_user, context: current_school_context)
        render json: { booking: PrivateMeetingSerializer.booking(booking) }
      end

      def destroy
        booking = school_private_meeting_bookings.where(student_id: current_user.id).confirmed.find(params[:id])
        PrivateMeetingScheduler.cancel!(booking: booking, actor: current_user, context: current_school_context)
        render json: { booking: PrivateMeetingSerializer.booking(booking.reload) }
      end

      private

      def messageable_contact_for(enrollment, config)
        cohort = enrollment.cohort
        return nil if cohort.completed? || cohort.archived? || !enrollment.instructor_support_active?

        candidates = [ config.instructor, cohort.support_instructor ].compact.uniq(&:id)
        eligible_ids = StaffContact.eligible_ids(enrollment, candidates.map(&:id), context: current_school_context)
        candidates.find { |candidate| eligible_ids.include?(candidate.id) }
      end
    end
  end
end
