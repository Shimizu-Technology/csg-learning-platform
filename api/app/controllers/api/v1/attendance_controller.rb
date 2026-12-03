module Api
  module V1
    class AttendanceController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_cohort, except: :observer_notifications
      before_action :require_attendance!, except: :observer_notifications
      before_action :require_teacher!, only: %i[session update_session summary schedule learner]
      before_action :require_observer!, only: %i[observer_summary observer_learner observer_notifications]
      before_action :set_session, only: %i[session update_session]

      def session
        render json: @session.payload
      end

      def update_session
        render json: @session.save!(marks)
      rescue AttendanceSession::RosterChanged => error
        render json: { error: error.message }, status: :conflict
      rescue ArgumentError, ActiveRecord::RecordInvalid => error
        render json: { error: error.message }, status: :unprocessable_entity
      end

      def summary
        render_summary(@cohort.roster(context: current_school_context).where(school_id: @cohort.school_id))
      end

      def schedule
        before = params[:before].present? ? parse_occurrence(params[:before]) : nil
        if params[:before].present? && !before
          return render json: { error: "Invalid attendance date" }, status: :unprocessable_entity
        end

        render json: AttendanceSchedule.new(@cohort).history(before: [ before, 15.minutes.from_now ].compact.min)
      end

      def me
        return render_forbidden("Only a learner can access their own attendance") unless policy.read_own?

        enrollment = school_enrollments.with_read_access.find_by!(school_id: @cohort.school_id, cohort_id: @cohort.id, user_id: current_user.id)
        render json: learner_payload(enrollment, hide_threshold: true)
      end

      def learner
        render json: learner_payload(roster_enrollment)
      end

      def observer_summary
        render_summary(@cohort.roster(context: current_school_context).where(school_id: @cohort.school_id))
      end

      def observer_learner
        enrollment = roster_enrollment
        payload = learner_payload(enrollment)
        record_observer_access!(@cohort, kind: "attendance_learner", row_count: payload[:history].size)
        render json: payload
      end

      def observer_notifications
        setting = current_school_setting
        cohort_ids = current_school_context.accessible_cohorts(current_user).to_a.select do |cohort|
          FeatureSwitches.enabled?(:attendance, cohort: cohort, school: scoped_school_features)
        end.map(&:id)
        if cohort_ids.empty?
          return render_forbidden("Attendance is disabled for this school", code: "feature_disabled")
        end
        notifications = if AttendanceSettings.notify_observers?(setting)
          current_school_context.scope(current_user.notifications).where(notification_type: :intervention,
            notifiable_type: "Intervention", notifiable_id: observer_intervention_ids(cohort_ids))
            .where("notifications.path LIKE ?", "/cohorts/%/attendance/learners/%").order(updated_at: :desc, id: :desc).limit(30)
            .map { |notice| notice.as_json(only: %i[id title body path updated_at]) }
        else
          []
        end
        render json: { notifications: notifications }
      end

      private

      def set_cohort
        response.headers["Cache-Control"] = "private, no-store"
        @cohort = school_cohorts.find(params.require(:cohort_id))
      end

      def require_attendance!
        return if FeatureSwitches.enabled?(:attendance, cohort: @cohort, school: scoped_school_features)

        render_forbidden("Attendance is disabled for this course", code: "feature_disabled")
      end

      def policy
        AttendancePolicy.new(current_user, @cohort, context: current_school_context)
      end

      def require_teacher!
        render_forbidden("Cannot manage attendance for this cohort") unless policy.take?
      end

      def require_observer!
        return if current_school_observer? && (@cohort.nil? || policy.observe?)

        render_forbidden("Cannot view observer attendance")
      end

      def set_session
        event = @cohort.office_hours.where(school_id: @cohort.school_id, event_kind: :live_class).find(params[:office_hour_id])
        starts_at = parse_occurrence(params[:occurrence])
        raise ActiveRecord::RecordNotFound unless starts_at && starts_at <= 15.minutes.from_now

        recorded = AttendanceRecord.for_cohort(@cohort).exists?(office_hour_id: event.id, occurrence_starts_at: starts_at)
        raise ActiveRecord::RecordNotFound unless recorded || (event.active? && event.scheduled_occurrence?(starts_at))

        @session = AttendanceSession.new(cohort: @cohort, event: event, starts_at: starts_at, actor: current_user, school_setting: current_school_setting, context: current_school_context)
      end

      def parse_occurrence(value)
        Time.iso8601(value).utc if value.is_a?(String) && Iso8601TimeInput.explicit_offset?(value)
      rescue ArgumentError
        nil
      end

      def marks
        rows = params[:records]
        raise ArgumentError, "Provide the full attendance roster" unless rows.is_a?(Array)

        rows.each_with_object({}) do |row, result|
          unless row.is_a?(ActionController::Parameters) && row[:enrollment_id].is_a?(Integer) &&
            AttendanceRecord.statuses.key?(row[:status]) && (row[:note].nil? || row[:note].is_a?(String))
            raise ArgumentError, "Each mark needs an enrollment, attendance status, and optional note"
          end

          id = row[:enrollment_id]
          raise ArgumentError, "An enrollment appears more than once" if result.key?(id)

          result[id] = { status: row[:status], note: row[:note]&.strip&.presence }
        end
      end

      def roster_enrollment
        @cohort.roster(context: current_school_context).where(school_id: @cohort.school_id).includes(:user).find(params[:enrollment_id])
      end

      def counts
        @counts ||= AttendanceCounts.new(@cohort, school_setting: current_school_setting)
      end

      def render_summary(scope)
        enrollments = scope.includes(:user).to_a
        names = AttendanceRosterNames.for(enrollments, school_id: current_school_context&.school_id)
        enrollments.sort_by! { |enrollment| [ names.fetch(enrollment.id).downcase, enrollment.id ] }
        summaries = counts.for_enrollments(enrollments.map(&:id))
        learners = enrollments.map do |enrollment|
          { enrollment_id: enrollment.id, full_name: names.fetch(enrollment.id), **summaries.fetch(enrollment.id) }
        end
        record_observer_access!(@cohort, kind: "attendance_summary", row_count: learners.size)
        render json: { learners: learners }
      end

      def learner_payload(enrollment, hide_threshold: false)
        summary = counts.for_enrollments([ enrollment.id ]).fetch(enrollment.id)
        summary.delete(:absence_threshold) if hide_threshold && !summary[:at_or_over_attendance_threshold]
        name = AttendanceRosterNames.for([ enrollment ], school_id: current_school_context&.school_id).fetch(enrollment.id)
        { full_name: name, cohort_name: @cohort.name, summary: summary, history: counts.history(enrollment.id) }
      end

      def observer_intervention_ids(cohort_ids)
        visible_enrollments = Enrollment.roster_for_school(context: current_school_context).where(cohort_id: cohort_ids)
        current_school_context.scope(Intervention).trigger_type_attendance.where(enrollment_id: visible_enrollments.select(:id)).select(:id)
      end
    end
  end
end
