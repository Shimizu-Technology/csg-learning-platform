module Api
  module V1
    class AuthoringClonesController < ApplicationController
      include CurriculumSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      after_action :no_store_staff_response!
      before_action :require_admin!

      def create
        result = AuthoringCloneService.new(
          user: current_user,
          kind: params[:kind],
          source_id: params[:id],
          attributes: clone_attributes,
          context: current_school_context
        ).call
        record = result.record
        json = { id: record.id, name: record.name }
        json[:curriculum_id] = record.curriculum_id unless record.is_a?(Curriculum)
        json[:status] = record.status unless record.is_a?(CurriculumModule)
        if record.is_a?(Cohort)
          school_features = current_school_context ? FeatureSwitches.for_setting(current_school_setting) : nil
          json.merge!(start_date: record.start_date, end_date: record.end_date, enrolled_count: 0,
            feature_overrides: record.settings.fetch("features", {}), features: FeatureSwitches.for_client(FeatureSwitches.for(cohort: record, school: school_features)))
        end
        json[:class_setup] = ClassTemplateCohortSetup.summary(record) if params[:kind] == "class_template"
        json[:class_setup] = ClassTemplateCohortSetup.summary(record, chat_issues: result.chat_issues) if result.chat_issues
        render json: { clone: json, replayed: result.replayed }, status: result.replayed ? :ok : :created
      rescue ActiveRecord::RecordNotFound
        raise unless current_school_context

        render json: { error: "The source or destination for this clone is unavailable in the selected school.", code: "clone_unavailable" },
          status: :not_found
      rescue AuthoringCloneService::Invalid => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      rescue AuthoringCloneService::Conflict => error
        render json: { errors: [ error.message ] }, status: :conflict
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      private

      def clone_attributes
        if params[:kind] == "class_template"
          params.slice(:name, :client_request_id, :start_date, :end_date, :dates, :staff, :staff_confirmed).to_unsafe_h
        else
          legacy = params.permit(:name, :client_request_id, :curriculum_id, :position, :start_date, :clone_curriculum).to_h
          return legacy unless params[:kind] == "cohort"

          legacy.merge(params.slice(:end_date, :staff_ids, :staff_confirmed).to_unsafe_h)
        end
      end
    end
  end
end
