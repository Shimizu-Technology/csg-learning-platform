module Api
  module V1
    class OfficeHoursController < ApplicationController
      self.school_access = :required
      include GradingSupportSchoolBoundary

      class InvalidOfficeHourTime < StandardError; end

      LOCAL_TIME_PATTERN = /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\z/

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_cohort
      before_action -> { require_feature!("office_hours", @cohort) }
      before_action :authorize_cohort_read!, only: [ :index ]
      before_action :require_staff!, except: [ :index ]
      before_action :authorize_cohort_teacher!, except: [ :index ]
      before_action :set_office_hour, only: [ :update, :destroy ]

      # GET /api/v1/cohorts/:cohort_id/office_hours
      def index
        office_hours = OfficeHourSerializer.active_for(@cohort, context: current_school_context)
        payload = OfficeHourSerializer.collection_json(office_hours, upcoming_limit: 6)
        if current_school_observer?
          payload[:office_hours].each do |event|
            event.except!(:meeting_url, :created_by)
            event[:occurrences].each { |occurrence| occurrence.delete(:meeting_url) }
          end
          payload[:upcoming].each { |event| event.delete(:meeting_url) }
        elsif current_user.can_teach_cohort?(@cohort) && FeatureSwitches.enabled?(:attendance, cohort: @cohort, school: scoped_school_features)
          attach_attendance_occurrences(office_hours, payload[:office_hours])
        end
        render json: payload
      end

      # POST /api/v1/cohorts/:cohort_id/office_hours
      def create
        office_hour = @cohort.office_hours.new(office_hour_params)
        office_hour.created_by = current_user

        if office_hour.save
          render json: { office_hour: OfficeHourSerializer.as_json(office_hour) }, status: :created
        else
          render json: { errors: office_hour.errors.full_messages }, status: :unprocessable_entity
        end
      rescue InvalidOfficeHourTime => e
        render json: { errors: [ e.message ] }, status: :unprocessable_entity
      end

      # PATCH /api/v1/cohorts/:cohort_id/office_hours/:id
      def update
        if @office_hour.with_lock { @office_hour.update(office_hour_params) }
          render json: { office_hour: OfficeHourSerializer.as_json(@office_hour) }
        else
          render json: { errors: @office_hour.errors.full_messages }, status: :unprocessable_entity
        end
      rescue InvalidOfficeHourTime => e
        render json: { errors: [ e.message ] }, status: :unprocessable_entity
      end

      # DELETE /api/v1/cohorts/:cohort_id/office_hours/:id
      def destroy
        @office_hour.with_lock do
          if @office_hour.attendance_recorded?
            @office_hour.update!(active: false)
          else
            @office_hour.destroy!
          end
        end
        head :no_content
      end

      private

      def attach_attendance_occurrences(events, rows)
        now = Time.current
        window = (now - 14.days)..(now + 15.minutes)
        attendance_rows = events.zip(rows).filter_map do |event, row|
          next unless event.event_kind_live_class? && event.school_id == @cohort.school_id

          starts_at = event.previous_occurrence_starts(before: window.end, limit: 1, inclusive: true).last
          next unless starts_at && window.cover?(starts_at)

          row[:attendance_occurrence] = AttendanceSchedule.occurrence_json(event, starts_at)
        end
        return if attendance_rows.empty?

        recorded = AttendanceRecord.for_cohort(@cohort)
          .where(office_hour_id: attendance_rows.pluck(:office_hour_id), occurrence_starts_at: window)
          .group(:office_hour_id, :occurrence_starts_at).pluck(:office_hour_id, :occurrence_starts_at)
          .to_set { |event_id, starts_at| [ event_id, starts_at.utc.iso8601(6) ] }

        attendance_rows.each do |row|
          row[:recorded] = recorded.include?([ row[:office_hour_id], row[:starts_at] ])
        end
      end

      def set_cohort
        @cohort = school_cohorts.find(params[:cohort_id])
      end

      def set_office_hour
        @office_hour = school_office_hours.where(cohort_id: @cohort.id).find(params[:id])
      end

      def authorize_cohort_read!
        require_cohort_access!(@cohort)
      end

      def authorize_cohort_teacher!
        require_cohort_access!(@cohort, teacher: true)
      end

      def office_hour_params
        permitted = params.permit(:title, :description, :starts_at, :ends_at, :meeting_url, :timezone, :recurrence, :event_kind, :active)
        timezone = permitted[:timezone].presence || @office_hour&.timezone || default_school_timezone
        zone = Time.find_zone!(timezone)

        permitted[:timezone] = timezone
        permitted[:starts_at] = parse_time_in_zone(permitted[:starts_at], zone, "Start time") if permitted.key?(:starts_at)
        permitted[:ends_at] = parse_time_in_zone(permitted[:ends_at], zone, "End time") if permitted.key?(:ends_at)
        permitted
      rescue ArgumentError
        raise InvalidOfficeHourTime, "Timezone is invalid"
      end

      def parse_time_in_zone(raw_value, zone, label)
        return nil if raw_value.blank?

        raw = raw_value.to_s.strip
        return Time.iso8601(raw) if Iso8601TimeInput.explicit_offset?(raw)

        match = LOCAL_TIME_PATTERN.match(raw)
        raise InvalidOfficeHourTime, "#{label} is invalid" unless match

        year, month, day, hour, minute, second = match.captures.map { |part| part&.to_i }
        local_wall_time = Time.utc(year, month, day, hour, minute, second || 0)
        zone.tzinfo.local_to_utc(local_wall_time)
      rescue TZInfo::PeriodNotFound
        raise InvalidOfficeHourTime,
          "#{label} does not exist in #{zone.tzinfo.name} because clocks move forward; choose another time"
      rescue TZInfo::AmbiguousTime
        raise InvalidOfficeHourTime,
          "#{label} occurs twice in #{zone.tzinfo.name} because clocks move back; choose another time or include a UTC offset"
      rescue ArgumentError
        raise InvalidOfficeHourTime, "#{label} is invalid in #{zone.tzinfo.name}"
      end
    end
  end
end
