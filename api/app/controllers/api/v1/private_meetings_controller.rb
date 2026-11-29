module Api
  module V1
    class PrivateMeetingsController < ApplicationController
      include PrivateMeetingErrorHandling

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_student!

      def index
        enrollments = current_user.enrollments.with_read_access.includes(cohort: [ :workspace, :support_instructor, { private_meeting_config: :instructor } ])
        confirmed_bookings = current_user.student_private_meeting_bookings.confirmed.select(:starts_at, :ends_at).to_a
        school = FeatureSwitches.school
        cohorts = enrollments.filter_map do |enrollment|
          cohort = enrollment.cohort
          config = cohort.private_meeting_config
          next unless config

          eligible = PrivateMeetingScheduler.eligible?(enrollment, features: FeatureSwitches.for(cohort: cohort, school: school))
          bookings = enrollment.private_meeting_bookings.includes(:instructor, private_meeting_booking_events: :actor).order(:starts_at).to_a
          upcoming_bookings = bookings.select { |booking| booking.confirmed? && booking.ends_at > Time.current }
          next unless eligible || upcoming_bookings.any?
          visible_bookings = eligible ? bookings : upcoming_bookings

          contact = messageable_contact_for(enrollment, config)

          if eligible
            slots = config.private_meeting_slots.active.where("starts_at >= ?", Time.current + config.reschedule_cutoff_hours.hours).includes(:instructor).order(:starts_at).to_a
            booked_ids = PrivateMeetingBooking.confirmed.where(private_meeting_slot_id: slots.map(&:id)).pluck(:private_meeting_slot_id)
            unavailable_ids = slots.filter_map do |slot|
              slot.id if confirmed_bookings.any? { |booking| booking.starts_at < slot.ends_at && slot.starts_at < booking.ends_at }
            end
            bookable_week_numbers = (1..config.weeks).select do |week|
              PrivateMeetingScheduler.student_can_book_week?(bookings: bookings, week: week, max_student_changes: config.max_student_changes)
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
            bookings: visible_bookings.map { |booking| PrivateMeetingSerializer.booking(booking) },
            slots: slots.map { |slot| PrivateMeetingSerializer.slot(slot, booked_ids: booked_ids | unavailable_ids) }
          }
        end
        render json: { cohorts: cohorts }
      end

      def create
        slot = PrivateMeetingSlot.find(params.require(:slot_id))
        require_feature!("private_meetings", slot.private_meeting_config.cohort)
        return if performed?
        booking = PrivateMeetingScheduler.book!(student: current_user, slot: slot)
        render json: { booking: PrivateMeetingSerializer.booking(booking) }, status: :created
      end

      def update
        booking = current_user.student_private_meeting_bookings.confirmed.find(params[:id])
        require_feature!("private_meetings", booking.cohort)
        return if performed?
        slot = PrivateMeetingSlot.find(params.require(:slot_id))
        require_feature!("private_meetings", slot.private_meeting_config.cohort)
        return if performed?
        booking = PrivateMeetingScheduler.reschedule!(booking: booking, slot: slot, actor: current_user)
        render json: { booking: PrivateMeetingSerializer.booking(booking) }
      end

      def destroy
        booking = current_user.student_private_meeting_bookings.confirmed.find(params[:id])
        PrivateMeetingScheduler.cancel!(booking: booking, actor: current_user)
        render json: { booking: PrivateMeetingSerializer.booking(booking.reload) }
      end

      private

      def messageable_contact_for(enrollment, config)
        cohort = enrollment.cohort
        return nil if cohort.completed? || cohort.archived? || !enrollment.instructor_support_active?

        candidates = [ config.instructor, cohort.support_instructor ].compact.uniq(&:id)
        eligible_ids = StaffContact.eligible_ids(enrollment, candidates.map(&:id))
        candidates.find { |candidate| eligible_ids.include?(candidate.id) }
      end
    end
  end
end
