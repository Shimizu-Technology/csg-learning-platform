module Api
  module V1
    class ActivityEventsController < ApplicationController
      CATEGORIES = {
        "account" => %w[account_signed_in],
        "learning" => %w[checkpoint_completed checkpoint_reopened video_started video_completed recording_started recording_completed],
        "work" => %w[submission_created submission_updated submission_graded help_request_replied],
        "content" => ActivityEvent::CONTENT_TYPES
      }.freeze

      # Feeds and histories stay inside the selected school (school_activity).
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :validate_activity_filters!

      # GET /api/v1/activity_events (personal history unless feed is explicit)
      def index
        scope = authorized_activity_scope
        return if performed?

        # The recording boundary belongs to the authorized feed, not its current
        # learner/actor/date/category filters or page. No synthetic backfill.
        recorded_since = scope.minimum(:created_at)
        scope = filtered_activity_scope(scope)
        return if performed?

        limit = @filters.fetch(:limit, 40)
        rows = scope.includes(:actor, :subject_user, cohort: :cohort_module_schedules).order(id: :desc).limit(limit + 1).to_a
        has_more = rows.length > limit
        rows = rows.first(limit)
        records = records_for(rows)
        preload_learning_access(rows, records)
        @activity_subject = RecordDetail::ActivitySubject.new(viewer: current_user, events: rows) if current_school_staff?
        roles = activity_roles(rows)

        render json: {
          activity_events: rows.map { |event|
            record = records[[ event.record_type, event.record_id ]]
            destination = destination_for(event, record)
            show_subject = !current_school_staff? || destination.present?
            {
              id: event.id,
              event_type: event.event_type,
              actor: { id: event.actor_id, name: event.actor.full_name, role: roles[event.actor_id] },
              subject_user_id: event.subject_user_id,
              subject_user: { id: event.subject_user_id, name: event.subject_user.full_name, role: roles[event.subject_user_id] },
              cohort_id: event.cohort_id,
              cohort_name: event.cohort&.name,
              record_type: event.record_type,
              record_id: show_subject ? event.record_id : nil,
              record_label: show_subject ? record_label(record) : nil,
              destination: destination,
              evidence: event.evidence,
              created_at: event.created_at
            }
          },
          next_before_id: has_more ? rows.last.id : nil,
          recorded_since: recorded_since&.iso8601(6)
        }
      end

      private

      # Events carry no school. Under activation an event belongs to the school
      # through its cohort. Without one, only a sign-in by an active member is
      # shown: a cohort's deletion nulls the cohort on content events, which
      # would otherwise follow a dual member into every school. A sign-in is
      # account-wide, so a dual member's shows in each of their schools until
      # activity_events carries a school. Flag off, every event, as before.
      def school_activity(scope)
        return scope unless SchoolContext.enabled?

        context = current_school_context
        scope.where(cohort_id: context.cohorts.select(:id))
          .or(scope.where(cohort_id: nil, event_type: "account_signed_in", subject_user_id: context.memberships.active.select(:user_id)))
      end

      # The stored role flag off; under activation each person's role in the
      # selected school (nil without a membership there). One query.
      def activity_roles(rows)
        people = rows.flat_map { |event| [ event.actor, event.subject_user ] }.uniq(&:id)
        return people.to_h { |user| [ user.id, user.role ] } unless current_school_context

        current_school_context.memberships.where(user_id: people.map(&:id)).pluck(:user_id, :role).to_h
      end

      # Flag off, CSG and unowned cohorts only (LegacyCsgOwned).
      def activity_cohorts
        current_school_context ? current_school_context.cohorts : Cohort.legacy_csg
      end

      # People in the selected school; a foreign id is a 404 like a missing one.
      def activity_users
        current_school_context ? User.where(id: current_school_context.memberships.select(:user_id)) : User.all
      end

      def subject_enrollments(user)
        current_school_context ? current_school_context.enrollments_for(user) : user.enrollments
      end

      def school_student?(user)
        return user.student? unless current_school_context

        current_school_context.memberships.student.exists?(user_id: user.id)
      end

      def validate_activity_filters!
        @filters = {}
        { feed: %w[cohort school], category: CATEGORIES.keys, event_type: ActivityEvent::TYPES }.each do |key, allowed|
          next unless params.key?(key)
          next if params[:feed].blank? && key != :feed && params[key].blank?
          return invalid_activity_filter!("Invalid #{key}") unless allowed.include?(params[key])

          @filters[key] = params[key]
        end
        %i[user_id actor_id cohort_id before_id limit].each do |key|
          next unless params.key?(key)
          value = params[key]
          # Existing personal clients use blank optional filters and clamped
          # page sizes. Keep those semantics; collection feeds are strict.
          if params[:feed].blank?
            next if value.blank?
            if key == :limit
              @filters[key] = value.to_i.clamp(1, 100)
              next
            elsif key == :before_id
              @filters[key] = value.to_i if value.to_i.positive?
              next
            end
          end
          maximum = key == :limit ? 100 : 9_223_372_036_854_775_807
          unless value.is_a?(String) && value.match?(/\A[1-9][0-9]*\z/) && value.length <= 19 && value.to_i <= maximum
            return invalid_activity_filter!("#{key} must be a positive integer up to #{maximum}")
          end
          @filters[key] = value.to_i
        end
        %i[since until].each do |key|
          next unless params.key?(key)
          value = params[key]
          unless value.is_a?(String) && value.match?(/\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z/) && !value.start_with?("0000-")
            return invalid_activity_filter!("#{key} must be an ISO date (YYYY-MM-DD)")
          end
          @filters[key] = Date.iso8601(value)
        end
        if @filters[:since] && @filters[:until] && @filters[:since] > @filters[:until]
          return invalid_activity_filter!("since must be on or before until")
        end
        if @filters[:feed] == "cohort" && !@filters[:cohort_id]
          invalid_activity_filter!("cohort_id is required for the cohort feed")
        end
      rescue Date::Error
        invalid_activity_filter!("since and until must be valid ISO dates (YYYY-MM-DD)")
      end

      def invalid_activity_filter!(message)
        render json: { error: message }, status: :unprocessable_entity
      end

      def authorized_activity_scope
        case @filters[:feed]
        when "school"
          require_admin!
          school_activity(ActivityEvent.all) unless performed?
        when "cohort"
          cohort = activity_cohorts.find(@filters[:cohort_id])
          return unless require_cohort_access!(cohort, teacher: true)

          ActivityEvent.where(cohort_id: cohort.id)
        else
          personal_activity_scope
        end
      end

      # Preserve the no-feed account-history authorization and cohort semantics.
      def personal_activity_scope
        subject = @filters[:user_id] ? activity_users.find(@filters[:user_id]) : current_user
        unless current_school_admin? || subject.id == current_user.id ||
            (current_school_role == "instructor" && school_student?(subject) && subject_enrollments(subject).where(cohort_id: current_user.accessible_cohorts.select(:id)).exists?)
          render_forbidden("Cannot view this activity")
          return
        end

        scope = school_activity(ActivityEvent.where(subject_user: subject))
        if @filters[:cohort_id]
          unless subject_enrollments(subject).exists?(cohort_id: @filters[:cohort_id])
            render json: { error: "Student is not enrolled in this cohort" }, status: :not_found
            return
          end
          if current_school_role == "instructor" && !current_user.can_teach_cohort?(activity_cohorts.find(@filters[:cohort_id]))
            render_forbidden("Cannot access this cohort")
            return
          end
          scope = scope.where(cohort_id: @filters[:cohort_id])
        elsif current_school_role == "instructor" && subject.id != current_user.id
          scope = scope.where(cohort_id: current_user.accessible_cohorts.select(:id))
        end
        scope
      end

      def filtered_activity_scope(scope)
        if @filters[:feed] && @filters[:user_id]
          learner = activity_users.find(@filters[:user_id])
          unless school_student?(learner)
            invalid_activity_filter!("user_id must identify a learner")
            return
          end
          scope = scope.where(subject_user_id: learner.id)
        end
        if @filters[:feed] == "school" && @filters[:cohort_id]
          scope = scope.where(cohort_id: activity_cohorts.find(@filters[:cohort_id]).id)
        end
        scope = scope.where(actor_id: @filters[:actor_id]) if @filters[:actor_id]
        scope = scope.where(event_type: @filters[:event_type]) if @filters[:event_type]
        scope = scope.where(event_type: CATEGORIES.fetch(@filters[:category])) if @filters[:category]
        # Content audit events (lesson editing grants) describe staff, not
        # learning; feeds built around learners only show them when asked.
        scope = scope.where.not(event_type: ActivityEvent::CONTENT_TYPES) unless @filters[:category] || @filters[:event_type]
        zone = LearningCalendar.time_zone(school_id: current_school_context&.school_id) if @filters[:since] || @filters[:until]
        scope = scope.where("activity_events.created_at >= ?", @filters[:since].in_time_zone(zone)) if @filters[:since]
        scope = scope.where("activity_events.created_at < ?", (@filters[:until] + 1).in_time_zone(zone)) if @filters[:until]
        scope = scope.where("activity_events.id < ?", @filters[:before_id]) if @filters[:before_id]
        scope
      end

      # Batch record loading. Staff feeds expose subject labels and ids only
      # when the detail page subject check allows a link. Learner history keeps
      # its existing labels and ids even when learning access has expired.
      def records_for(rows)
        records = {}
        { "ContentBlock" => ContentBlock.includes(lesson: :curriculum_module),
          "Recording" => Recording.all,
          "Submission" => Submission.includes({ enrollment: { cohort: :cohort_module_schedules } }, content_block: { lesson: :curriculum_module }) }.each do |type, scope|
          ids = rows.filter_map { |event| event.record_id if event.record_type == type }
          scope.where(id: ids).each { |record| records[[ type, record.id ]] = record }
        end
        records
      end

      def preload_learning_access(rows, records)
        return if current_school_staff?

        cohorts = (rows.filter_map(&:cohort) + records.values.grep(Submission).filter_map { |record| record.enrollment&.cohort }).index_by(&:id)
        @read_enrollments = subject_enrollments(current_user).with_read_access
          .where(cohort_id: cohorts.keys)
          .includes(:lesson_assignments, module_assignments: :curriculum_module)
          .index_by(&:cohort_id)
        @read_enrollments.each_value { |enrollment| enrollment.association(:cohort).target = cohorts.fetch(enrollment.cohort_id) }
        @release_dates = CohortLearningDateLookup.releases_for_cohorts(@read_enrollments.values.map(&:cohort))
        now = Time.current
        @learning_calendar = @read_enrollments.values.map(&:school_id).uniq.index_with do |school_id|
          zone = LearningCalendar.time_zone(school_id: school_id)
          { on: now.in_time_zone(zone).to_date, zone: zone }
        end
        @module_assignments = @read_enrollments.transform_values { |enrollment| enrollment.module_assignments.index_by(&:module_id) }
        @lesson_assignments = @read_enrollments.transform_values { |enrollment| enrollment.lesson_assignments.index_by(&:lesson_id) }
      end

      def record_label(record)
        record.is_a?(Submission) ? record.content_block.display_title(fallback: "Exercise") : record&.title
      end

      def destination_for(event, record)
        return if event.event_type == "account_signed_in" || record.nil?

        cohort = event.cohort || (record.enrollment&.cohort if record.is_a?(Submission))
        return unless cohort
        if current_school_staff?
          return unless @activity_subject.link(event, record)
        else
          return unless current_user.id == event.subject_user_id
        end
        enrollment = @read_enrollments[cohort.id] unless current_school_staff?
        return unless current_school_staff? || enrollment

        context = { cohort_id: cohort.id, student_id: event.subject_user_id }
        case record
        when Submission
          return unless record.user_id == event.subject_user_id && record.enrollment&.cohort_id == cohort.id
          return context.merge(RecordDestination.build(kind: "submission", id: record.id, context: context)).merge(submission_id: record.id) if current_school_staff?

          block = record.content_block
        when ContentBlock
          block = record
        when Recording
          return unless record.cohort_id == cohort.id && (current_school_staff? || record.published?)

          return context.merge(RecordDestination.build(kind: "recording", id: record.id, context: context)).merge(recording_id: record.id, destination_path: LearningDestination.recording(recording_id: record.id, cohort_id: cohort.id))
        end
        return unless block

        lesson = block.lesson
        return unless lesson.curriculum_module.curriculum_id == cohort.curriculum_id
        unless current_school_staff?
          assignment = @module_assignments[cohort.id][lesson.module_id]
          lesson_assignment = @lesson_assignments[cohort.id][lesson.id]
          return unless LessonReadAccess.readable?(enrollment, lesson, assignment, lesson_assignment, release_dates: @release_dates.fetch(cohort.id, {}), **@learning_calendar.fetch(enrollment.school_id))
        end
        context.merge(RecordDestination.build(kind: "lesson", id: lesson.id, context: context, anchor: { block_id: block.id })).merge(lesson_id: lesson.id, content_block_id: block.id,
          destination_path: LearningDestination.lesson(lesson_id: lesson.id, cohort_id: cohort.id, block_id: block.id))
      end
    end
  end
end
