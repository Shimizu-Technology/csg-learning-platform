module Api
  module V1
    class ClassTemplatesController < ApplicationController
      include CohortSchoolBoundary
      include CurriculumSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!
      before_action :require_class_templates!
      after_action :no_store_staff_response!

      rescue_from ClassTemplateDefaults::Invalid, ActiveRecord::RecordInvalid do |error|
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      def index
        staff = ClassTemplateCohortSetup.eligible_staff(current_school_context).includes(:user).map do |membership|
          { id: membership.user_id, name: membership.user.full_name, role: membership.role }
        end
        render json: {
          templates: template_scope.heads.order(:name, :id).map { |template| template_json(template) },
          staff: staff.sort_by { |member| [ member.fetch(:name).downcase, member.fetch(:id) ] },
          time_zone: LearningCalendar.time_zone(school_id: current_school_context.school_id)
        }
      end

      def create
        saved = with_school_admin_write do
          require_class_templates!
          save_version!(template_key: SecureRandom.uuid, version: 1)
        end
        render json: { template: template_json(saved) }, status: :created
      end

      def update
        with_current_version do |head|
          saved = save_version!(template_key: head.template_key, version: head.version + 1)
          render json: { template: template_json(saved) }, status: :created
        end
      end

      def destroy
        with_current_version do |latest|
          latest.update!(archived_at: Time.current)
          head :no_content
        end
      end

      private

      def template_scope
        current_school_context.scope(ClassTemplate)
      end

      def require_class_templates!
        ClassTemplateCohortSetup.require_enabled!(current_school_context)
      end

      def template_json(template)
        # Older immutable template versions may still contain unused checklist items.
        template.as_json(only: %i[id template_key name curriculum_id version])
          .merge("defaults" => template.defaults.except("checklist"))
      end

      def with_current_version
        with_school_admin_write do
          require_class_templates!
          selected = template_scope.find(params[:id])
          latest = selected.head
          unless latest.id == selected.id && !latest.archived_at
            return render json: { errors: [ "This template has changed. Reload and try again." ] }, status: :conflict
          end

          yield latest
        end
      end

      def save_version!(template_key:, version:)
        curriculum = current_school_context.scope(Curriculum).where.not(status: :archived).lock.find(params[:curriculum_id])
        raw = params[:defaults]
        raw = raw.to_unsafe_h if raw.is_a?(ActionController::Parameters)
        defaults = ClassTemplateDefaults.new(raw, modules: current_school_context.scope(curriculum.modules)).call
        name = params[:name].is_a?(String) ? params[:name].strip : nil
        template_scope.create!(name: name, curriculum: curriculum, defaults: defaults, created_by: current_user,
          template_key: template_key, version: version)
      end
    end
  end
end
