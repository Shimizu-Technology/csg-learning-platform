module Api
  module V1
    # The selected school's audit ledger (W5-AUDIT). School admins read their
    # own school; with the flag off that is CSG. The platform owner can pass
    # all_schools=true. Observers are denied by the boundary manifest.
    class SchoolAuditEventsController < ApplicationController
      PER_PAGE = 50
      MAX_PER_PAGE = 100
      MAX_PAGE = 10_000
      FORMER_MEMBER = "Former member".freeze
      PLATFORM_OWNER = "Platform owner".freeze
      UNNAMED_MEMBER = "Unnamed member".freeze

      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :authorize_ledger!

      # GET /api/v1/school_audit_events
      def index
        scope = all_schools? ? SchoolAuditEvent.all : SchoolAuditEvent.where(school_id: ledger_school_id)
        scope = scope.where(action: scalar(:event_action)) if scalar(:event_action)
        if scalar(:actor_id)
          actor_id = Integer(scalar(:actor_id), 10, exception: false)
          scope = actor_id ? scope.where(actor_id: actor_id) : scope.none
        end
        scope = scope.where(actor_kind: scalar(:actor_kind)) if scalar(:actor_kind)
        total_count = scope.count
        rows = scope.order(created_at: :desc, id: :desc).offset((page - 1) * per_page).limit(per_page).to_a
        actors = visible_actor_names(rows.filter_map(&:actor_id).uniq)

        render json: {
          events: rows.map { |row| event_json(row, actors[row.actor_id]) },
          meta: { page: page, per_page: per_page, total_count: total_count,
            total_pages: [ (total_count.to_f / per_page).ceil, MAX_PAGE ].min, all_schools: all_schools? }
        }
      end

      private

      def authorize_ledger!
        return if performed?
        return if all_schools? && PlatformOwner.granted_to?(current_user)
        return render_forbidden("Platform owner access required") if all_schools?

        require_admin!
      end

      def all_schools? = ActiveModel::Type::Boolean.new.cast(scalar(:all_schools)) == true

      def ledger_school_id = current_school_context&.school_id || School::CSG_ID

      # Names come from first and last name only (never the email fallback in
      # User#full_name). A school ledger names only current members: accounts
      # that are archived or no longer active in the school show FORMER_MEMBER.
      # With the flag off that is the legacy CSG roster; the platform owner's
      # all-schools view names any account that is not archived.
      def visible_actor_names(ids)
        return {} if ids.empty?

        people = User.not_archived.where(id: ids)
        unless all_schools?
          people = if current_school_context
            people.where(id: SchoolMembership.active.where(school_id: ledger_school_id).select(:user_id))
          else
            LegacyCsgMembership.roster(people)
          end
        end
        people.pluck(:id, :first_name, :last_name).to_h do |id, first_name, last_name|
          [ id, [ first_name, last_name ].compact_blank.join(" ").presence || UNNAMED_MEMBER ]
        end
      end

      # The platform owner can act in a school without belonging to it.
      def fallback_actor_name(row) = row.actor_kind == "platform_owner" ? PLATFORM_OWNER : FORMER_MEMBER

      # Query values are scalars; arrays and hashes are ignored.
      def scalar(key)
        value = params[key]
        value.to_s.presence if value.is_a?(String) || value.is_a?(Numeric)
      end

      def page = scalar(:page).to_i.clamp(1, MAX_PAGE)

      def per_page
        requested = scalar(:per_page).to_i
        requested.positive? ? [ requested, MAX_PER_PAGE ].min : PER_PAGE
      end

      def event_json(row, actor)
        {
          id: row.id,
          school_id: row.school_id,
          action: row.action,
          actor: { id: row.actor_id, kind: row.actor_kind, label: row.actor_label,
            full_name: row.actor_id && (actor || fallback_actor_name(row)) },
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
