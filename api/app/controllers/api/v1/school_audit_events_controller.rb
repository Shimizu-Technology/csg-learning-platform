module Api
  module V1
    # The selected school's audit ledger (W5-AUDIT). School admins read their
    # own school; with the flag off that is CSG. The platform owner can pass
    # all_schools=true. Observers are denied by the boundary manifest.
    class SchoolAuditEventsController < ApplicationController
      PER_PAGE = 50
      MAX_PER_PAGE = 100

      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :authorize_ledger!

      # GET /api/v1/school_audit_events
      def index
        scope = all_schools? ? SchoolAuditEvent.all : SchoolAuditEvent.where(school_id: ledger_school_id)
        scope = scope.where(action: params[:event_action].to_s) if params[:event_action].present?
        scope = scope.where(actor_id: params[:actor_id].to_i) if params[:actor_id].present?
        scope = scope.where(actor_kind: params[:actor_kind].to_s) if params[:actor_kind].present?
        total_count = scope.count
        rows = scope.order(created_at: :desc, id: :desc).offset((page - 1) * per_page).limit(per_page).to_a
        actors = User.where(id: rows.filter_map(&:actor_id).uniq).index_by(&:id)

        render json: {
          events: rows.map { |row| event_json(row, actors[row.actor_id]) },
          meta: { page: page, per_page: per_page, total_count: total_count,
            total_pages: (total_count.to_f / per_page).ceil, all_schools: all_schools? }
        }
      end

      private

      def authorize_ledger!
        return if performed?
        return if all_schools? && PlatformOwner.granted_to?(current_user)
        return render_forbidden("Platform owner access required") if all_schools?

        require_admin!
      end

      def all_schools? = ActiveModel::Type::Boolean.new.cast(params[:all_schools]) == true

      def ledger_school_id = current_school_context&.school_id || School::CSG_ID

      def page = [ params[:page].to_i, 1 ].max

      def per_page
        requested = params[:per_page].to_i
        requested.positive? ? [ requested, MAX_PER_PAGE ].min : PER_PAGE
      end

      def event_json(row, actor)
        {
          id: row.id,
          school_id: row.school_id,
          action: row.action,
          actor: { id: row.actor_id, kind: row.actor_kind, label: row.actor_label, full_name: actor&.full_name },
          subject: { type: row.subject_type, id: row.subject_id },
          changes: row.changeset,
          details: row.details,
          request_id: row.request_id,
          created_at: row.created_at
        }
      end
    end
  end
end
