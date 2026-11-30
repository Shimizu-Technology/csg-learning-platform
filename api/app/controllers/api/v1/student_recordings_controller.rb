module Api
  module V1
    class StudentRecordingsController < ApplicationController
      include FileSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # GET /api/v1/recordings
      # Returns the first-class recording library plus any unmigrated links
      # across all of the student's active cohorts.
      def index
        accessible = current_school_context ? current_user.accessible_cohorts(context: current_school_context) : current_user.accessible_cohorts
        if params[:cohort_id].present?
          cohort_scope.find(params[:cohort_id]) if current_school_context
          unless accessible.exists?(id: params[:cohort_id])
            render_forbidden("Cannot access this cohort")
            return
          end
          # Exact history links can open an assigned past cohort as well.
          cohorts = accessible.where(id: params[:cohort_id]).order(start_date: :desc).to_a
        else
          cohorts = current_school_staff? ? accessible.where(status: %i[active upcoming]) : accessible
          cohorts = cohorts.order(start_date: :desc).to_a
        end
        cohorts.select! { |cohort| school_feature_switches_for(cohort)["recordings"] } unless current_school_staff?
        if cohorts.empty?
          render json: { recordings: [], s3_recordings: [], items: [] }
          return
        end

        read_enrollments = current_school_staff? ? {} : learner_enrollments.with_read_access.where(cohort_id: cohorts.map(&:id)).includes(:cohort).index_by(&:cohort_id)
        # Preload the schedule once for the whole list, never once per recording.
        scheduled = read_enrollments.values.select { |enrollment| !enrollment.cohort.self_paced? && !enrollment.cohort.alumni? && school_feature_switches_for(enrollment.cohort)["student_experience_v2"] == true }
        ActiveRecord::Associations::Preloader.new(records: scheduled, associations: [ { module_assignments: :curriculum_module }, :lesson_assignments, { cohort: [ :cohort_module_schedules, { curriculum: { modules: { lessons: :content_blocks } } } ] } ]).call
        @course_weeks = scheduled.to_h { |enrollment| [ enrollment.cohort_id, CourseWeeks.groups(enrollment.cohort, AssignedLearningContent.new(enrollment)) ] }
        recordings_base = current_school_context ? current_school_context.scope(Recording) : Recording.all
        migrated_keys = recordings_base.where(cohort_id: cohorts.map(&:id)).where.not(legacy_key: nil).pluck(:cohort_id, :legacy_key).to_set
        legacy = cohorts.flat_map do |cohort|
          next [] unless current_school_staff? || read_enrollments[cohort.id]

          Array((cohort.settings || {})["recordings"]).map.with_index do |r, i|
            next if migrated_keys.include?([ cohort.id, "settings-#{i + 1}" ])
            next unless current_school_staff? || cohort.content_link_available_for_read?(r, read_enrollments[cohort.id], date_key: "date")

            {
              # Legacy recordings don't have DB ids. Use an explicit synthetic
              # string id so merged multi-cohort playlists never depend on a
              # numeric spacing scheme or hidden per-cohort item-count ceiling.
              id: "legacy-#{cohort.id}-#{i + 1}",
              destination: RecordDestination.from_path(LearningDestination.recording(recording_id: i, cohort_id: cohort.id, source: "legacy")),
              destination_path: LearningDestination.recording(recording_id: i, cohort_id: cohort.id, source: "legacy"),
              cohort_id: cohort.id,
              cohort_name: cohort.name,
              title: r["title"],
              **learning_link(cohort, r["date"]),
              url: r["url"],
              date: r["date"],
              description: r["description"],
              recorded_date: r["date"],
              source: recording_source_for(r["url"])
            }
          end.compact
        end

        library_recordings = recordings_base.where(cohort_id: cohorts.map(&:id))
        library_recordings = library_recordings.student_visible unless current_school_staff?
        library_recordings = library_recordings.includes(:cohort).order(:cohort_id, :position)
        library_recordings = library_recordings.select { |recording| read_enrollments[recording.cohort_id]&.recording_available_for_read?(recording) } unless current_school_staff?
        progress_map = if current_school_staff?
          {}
        else
          watch_scope = current_school_context ? current_school_context.scope(current_user.watch_progresses) : current_user.watch_progresses
          watch_scope
            .where(recording_id: library_recordings.map(&:id))
            .index_by(&:recording_id)
        end

        library_list = library_recordings.map do |r|
          wp = progress_map[r.id]
          {
            id: r.id,
            destination: RecordDestination.build(kind: "recording", id: r.id, context: { cohort_id: r.cohort_id }),
            destination_path: LearningDestination.recording(recording_id: r.id, cohort_id: r.cohort_id),
            legacy_item_key: r.legacy_key&.match?(/\Asettings-[1-9]\d*\z/) ? "legacy-#{r.cohort_id}-#{r.legacy_key.delete_prefix('settings-')}" : nil,
            cohort_id: r.cohort_id,
            cohort_name: r.cohort.name,
            title: r.title,
            **learning_link(r.cohort, r.recorded_date),
            description: r.description,
            duration_seconds: r.duration_seconds,
            duration_display: r.duration_display,
            file_size_display: r.file_size_display,
            recorded_date: r.recorded_date&.strftime("%Y-%m-%d"),
            created_at: r.created_at,
            source: r.source_kind,
            url: r.source_url,
            status: r.status,
            watch_progress: wp ? {
              last_position_seconds: wp.last_position_seconds,
              total_watched_seconds: wp.total_watched_seconds,
              progress_percentage: wp.progress_percentage,
              completed: wp.completed,
              last_watched_at: wp.last_watched_at
            } : nil
          }
        end

        render json: {
          recordings: legacy,
          s3_recordings: library_list.select { |recording| recording[:source] == "uploaded" },
          items: normalized_recording_items(library_list, legacy)
        }
      end

      private

      # Keep the library link at the dated course week. Explicit lesson
      # attachments appear on the corresponding lesson pages.
      def learning_link(cohort, date)
        return {} unless school_feature_switches_for(cohort)["student_experience_v2"] == true

        recorded_on = Date.parse(date.to_s) if date.present?
        week = CourseWeeks.on(recorded_on, @course_weeks.fetch(cohort.id, [])) if recorded_on
        { learning_path: "/materials?cohort_id=#{cohort.id}#{week ? "&week=#{week}" : ""}", learning_label: week ? "Open Week #{week} in Learn" : "Open Learn" }
      rescue Date::Error
        { learning_path: "/materials?cohort_id=#{cohort.id}", learning_label: "Open Learn" }
      end

      def normalized_recording_items(library, external)
        library_items = library.map do |recording|
          recording.merge(
            item_key: "recording-#{recording[:id]}"
          )
        end

        external_items = external.map do |recording|
          recording.merge(
            item_key: recording[:id],
            source: recording[:source]
          )
        end

        library_items + external_items
      end

      def recording_source_for(url)
        Recording.source_kind_for(url)
      end
    end
  end
end
