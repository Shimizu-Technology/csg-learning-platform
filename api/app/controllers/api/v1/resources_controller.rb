module Api
  module V1
    class ResourcesController < ApplicationController
      include FileSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # GET /api/v1/resources
      def index
        accessible = current_school_context ? current_user.accessible_cohorts(context: current_school_context) : current_user.accessible_cohorts
        cohorts = if current_school_staff?
          accessible.where(status: %i[active upcoming]).order(start_date: :desc)
        else
          accessible.order(start_date: :desc)
        end
        if params[:cohort_id].present?
          cohort_scope.find(params[:cohort_id]) if current_school_context
          unless accessible.exists?(id: params[:cohort_id])
            render_forbidden("Cannot access this cohort")
            return
          end
          cohorts = cohorts.respond_to?(:where) ? cohorts.where(id: params[:cohort_id]) : cohorts.select { |cohort| cohort.id.to_s == params[:cohort_id].to_s }
        end
        if cohorts.empty?
          render json: { resources: [] }
          return
        end

        render json: {
          resources: cohorts.flat_map do |cohort|
            enrollment = learner_enrollments.with_read_access.find_by(cohort: cohort) unless current_school_staff?
            next [] unless current_school_staff? || enrollment

            links = cohort.class_resources_for_read(enrollment).map.with_index do |resource, index|
              {
                id: current_school_staff? ? "cohort-#{cohort.id}-#{index + 1}" : index + 1,
                title: resource["title"],
                url: resource["url"],
                category: resource["category"] || "general",
                description: resource["description"],
                cohort_id: cohort.id,
                cohort_name: cohort.name
              }
            end
            files_allowed = params[:include_course_files] == "true" && (current_school_staff? || learner_enrollments.with_read_access.exists?(cohort_id: cohort.id))
            resource_scope = current_school_context ? current_school_context.scope(cohort.curriculum.curriculum_resources) : cohort.curriculum.curriculum_resources
            files = files_allowed ? resource_scope.ready.order(:id).select { |resource| current_school_staff? || enrollment&.resource_available_for_read?(resource) }.map { |resource| resource.resource_json.merge(cohort_id: cohort.id, cohort_name: cohort.name) } : []
            links + files
          end
        }
      end
    end
  end
end
