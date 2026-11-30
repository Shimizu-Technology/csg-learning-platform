module Api
  module V1
    class StaffPrivateMeetingsController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary
      include PrivateMeetingErrorHandling

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff_or_observer_read!, only: :index
      before_action :require_staff!, except: :index

      # Admins see every cohort's meetings. An instructor sees the meetings they
      # host, plus `other_cohorts`: the cohorts they teach where someone else
      # hosts meetings or no host is set yet, with who to ask (U-4.10). Hosts
      # stay admin-assigned; `other_cohorts` names people and never includes
      # another host's slots, bookings or students.
      def index
        return render_observer_history if current_school_observer?

        configs = school_private_meeting_configs.includes(:cohort, :instructor).order(created_at: :desc)
        configs = configs.where(instructor_id: current_user.id, cohort_id: school_staff_scope.visible_cohorts.select(:id)) unless current_school_admin?
        configs = configs.where(cohort_id: params[:cohort_id]) if params[:cohort_id].present?
        configs = configs.to_a
        cohort_ids = configs.map(&:cohort_id)
        slots = school_private_meeting_slots.active.where(private_meeting_config_id: configs.map(&:id)).includes(:instructor).order(:starts_at).to_a.group_by(&:private_meeting_config_id)
        # Capacity is independent of the student/history filter. Another
        # learner's confirmed booking still occupies its slot.
        occupied = school_private_meeting_bookings.where(cohort_id: cohort_ids, status: :confirmed)
          .pluck(:cohort_id, :private_meeting_slot_id).group_by(&:first)
          .transform_values { |pairs| pairs.map(&:last) }
        booking_scope = school_private_meeting_bookings.where(cohort_id: cohort_ids)
        booking_scope = booking_scope.where(instructor_id: current_user.id) unless current_school_admin?
        booking_scope = booking_scope.where(student_id: params[:student_id]) if params[:student_id].present?
        bookings = booking_scope.includes(:instructor, :student).order(:starts_at).to_a.group_by(&:cohort_id)
        no_store_scoped_staff_response!
        render json: {
          cohorts: configs.map do |config|
            cohort_bookings = bookings.fetch(config.cohort_id, [])
            booked_ids = occupied.fetch(config.cohort_id, [])
            {
              id: config.cohort_id,
              name: config.cohort.name,
              start_date: config.cohort.start_date,
              end_date: config.cohort.end_date,
              instructor_id: config.instructor_id,
              instructor_name: config.instructor.full_name,
              weeks: config.weeks,
              timezone: config.timezone,
              reschedule_cutoff_hours: config.reschedule_cutoff_hours,
              max_student_changes: config.max_student_changes,
              slots: slots.fetch(config.id, []).map { |slot| PrivateMeetingSerializer.slot(slot, booked_ids: booked_ids) },
              bookings: cohort_bookings.map { |booking| PrivateMeetingSerializer.booking(booking, staff: true) }
            }
          end,
          other_cohorts: other_cohorts(cohort_ids),
          admin_contacts: current_school_admin? ? [] : admin_contacts
        }
      end

      def update
        booking = school_private_meeting_bookings.includes(cohort: :private_meeting_config).find(params[:id])
        unless current_school_admin? || (booking.instructor_id == current_user.id && school_staff_scope.visible?(booking.cohort_id))
          render_forbidden("This meeting belongs to another instructor")
          return
        end

        actions = [ params[:slot_id].present?, params.key?(:zoom_url), params[:status].present? ]
        unless actions.count(true) == 1 && (params[:status].blank? || params[:status] == "canceled")
          render json: { error: "Change one meeting detail at a time" }, status: :unprocessable_entity
          return
        end

        if params[:slot_id].present?
          slot = school_private_meeting_slots.find(params[:slot_id])
          booking = PrivateMeetingScheduler.reschedule!(booking: booking, slot: slot, actor: current_user, context: current_school_context)
        elsif params.key?(:zoom_url)
          booking.update!(zoom_url: params[:zoom_url].presence)
          PrivateMeetingScheduler.event!(booking, current_user, "link_updated", {}, context: current_school_context)
        else
          PrivateMeetingScheduler.cancel!(booking: booking, actor: current_user, context: current_school_context)
        end
        render json: { booking: PrivateMeetingSerializer.booking(booking.reload, staff: true) }
      end

      private

      def render_observer_history
        cohorts = school_cohorts
        cohorts = cohorts.where(id: cohorts.find(params[:cohort_id]).id) if params[:cohort_id].present?
        bookings = school_private_meeting_bookings.where(cohort_id: cohorts.select(:id))
        bookings = bookings.where(student_id: school_member_user(params[:student_id]).id) if params[:student_id].present?
        bookings_by_cohort = bookings.includes(:instructor, :student).order(:starts_at).group_by(&:cohort_id)
        render json: { cohorts: cohorts.order(:name).map do |cohort|
          { id: cohort.id, name: cohort.name, bookings: bookings_by_cohort.fetch(cohort.id, []).map do |booking|
            PrivateMeetingSerializer.booking(booking, staff: true).except(:zoom_url, :reschedule_count)
          end }
        end }
      end

      # Running cohorts this instructor teaches with meetings switched on that
      # they don't host. Unconfigured self-paced courses stay out; configured
      # self-paced courses hosted by someone else appear so co-instructors know
      # who to ask.
      def other_cohorts(hosted_cohort_ids)
        return [] if current_school_admin?

        school = current_school_context ? scoped_school_features : FeatureSwitches.school
        school_staff_scope.visible_cohorts.where(status: %i[upcoming active]).where.not(id: hosted_cohort_ids)
          .includes(private_meeting_config: :instructor).order(:start_date, :id).to_a
          .reject { |cohort| !FeatureSwitches.for(cohort: cohort, school: school)["private_meetings"] || (cohort.self_paced? && !cohort.private_meeting_config&.enabled?) }
          .map do |cohort|
            host = cohort.private_meeting_config&.instructor
            { id: cohort.id, name: cohort.name, host: host && { id: host.id, full_name: host.full_name } }
          end
      end

      # Who can enable meetings or change the host: the school's admins.
      def admin_contacts
        admins = if current_school_context
          SchoolRecipients.admins(school: current_school_context)
        else
          User.not_archived.admin
        end
        admins.order(:first_name, :last_name, :id).limit(3).map { |admin| { id: admin.id, full_name: admin.full_name } }
      end
    end
  end
end
