module Api
  module V1
    # A report is filed against content in the selected school and stamped
    # with that school, whose admins moderate it and get its alert. The
    # platform owner can open and moderate any school's report, and lists
    # every school's with all_schools=true. Flag-off keeps CSG's global queue.
    class ContentReportsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_moderator!, only: [ :index, :show, :update ]

      OPEN_STATUSES = %w[pending reviewing].freeze
      RESOLVED_STATUSES = %w[actioned dismissed].freeze
      # Without a view the list keeps its original shape for installed clients:
      # the 200 most recent reports, newest first.
      LEGACY_LIMIT = 200
      PER_PAGE = 25
      MAX_PER_PAGE = 100

      # GET /api/v1/content_reports
      # view=open: pending and reviewing, oldest first (the queue).
      # view=resolved: actioned and dismissed, most recently resolved first, paginated.
      # user_id: only reports by or about that person (L-3.2 "person → reports"),
      # with `person` naming them. An unknown person lists nothing.
      def index
        view = params[:view].to_s
        reports = moderated_reports(all_schools: params[:all_schools] == "true")
        reports = reports.where(status: params[:status]) if ContentReport.statuses.key?(params[:status])
        person = safety_person
        reports = reports.where(reporter_id: person.id).or(reports.where(reported_user_id: person.id)) if person
        reports = reports.none if person == false
        reports = case view
        when "open" then reports.where(status: OPEN_STATUSES).order(created_at: :asc, id: :asc)
        when "resolved" then reports.where(status: RESOLVED_STATUSES).order(Arel.sql("content_reports.resolved_at DESC NULLS LAST"), id: :desc)
        else reports.recent_first
        end
        per_page = view.in?(%w[open resolved]) ? per_page_param : LEGACY_LIMIT
        page = view.in?(%w[open resolved]) ? page_param : 1
        total_count = view.in?(%w[open resolved]) ? reports.count : [ reports.count, LEGACY_LIMIT ].min
        page_reports = reports.includes(:reporter, :reported_user, :reviewed_by, message: { channel: :cohort, direct_conversation: :cohort })
          .offset((page - 1) * per_page).limit(per_page).to_a
        access = conversation_access(page_reports)
        load_school_roles(page_reports)
        render json: {
          content_reports: page_reports.map { |report| report_json(report, access, include_resolution_note: true) },
          meta: pagination_json(total_count, page, per_page),
          **(person ? { person: { id: person.id, full_name: person.full_name } } : {})
        }
      end

      # GET /api/v1/content_reports/:id — one report, for a Safety link to a
      # report that isn't in the list being shown (an alert for a report since resolved).
      def show
        report = moderated_reports.includes(:reporter, :reported_user, :reviewed_by, message: { channel: :cohort, direct_conversation: :cohort }).find(params[:id])
        render json: { content_report: report_json(report, conversation_access([ report ]), include_resolution_note: true) }
      end

      def create
        message = report_params[:message_id].present? ? reportable_messages.find(report_params[:message_id]) : nil
        unless message.nil? || message.destination.visible_to?(current_user)
          render_forbidden("Message is not visible")
          return
        end

        reported_user = message&.author || User.not_archived.find(report_params[:reported_user_id])
        unless message || shares_visible_workspace?(reported_user)
          # Activated, someone outside the school looks the same as no one.
          raise ActiveRecord::RecordNotFound if SchoolContext.enabled?

          render_forbidden("User is not visible")
          return
        end

        report = find_or_initialize_report(message, reported_user)
        created = report.new_record?
        report.assign_attributes(reason: report_params[:reason], details: report_params[:details]) if created
        report.school_id = current_school_context.school_id if created && SchoolContext.enabled?
        report.save!
        # A repeat of the same report is not news; only a new one alerts admins.
        AdminAlertJob.perform_later("ContentReport", report.id) if created
        render_filed_report(report, message, reported_user)
      rescue ActiveRecord::RecordNotUnique
        # A second request can arrive between the lookup and insert. The partial
        # unique indexes are the source of truth, so return the report that won
        # the race instead of surfacing a 500 to the reporter.
        report = find_open_report(message, reported_user)
        render_filed_report(report, message, reported_user)
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      def update
        report = moderated_reports.includes(:reporter, :reported_user, :reviewed_by, message: { channel: :cohort, direct_conversation: :cohort }).find(params[:id])
        status = review_params[:status].to_s
        unless %w[reviewing actioned dismissed].include?(status)
          render json: { errors: [ "Status must be reviewing, actioned, or dismissed" ] }, status: :unprocessable_entity
          return
        end

        report.status = status
        report.reviewed_by = current_user
        report.resolution_note = review_params[:resolution_note].to_s.strip.presence if review_params.key?(:resolution_note)
        report.resolved_at = Time.current if report.status_actioned? || report.status_dismissed?
        report.save!
        render json: { content_report: report_json(report, conversation_access([ report ]), include_resolution_note: true) }
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      private

      def require_moderator!
        return require_admin! unless SchoolContext.enabled?
        # The owner reaches every school's reports, so each use is logged.
        return require_platform_owner! if PlatformOwner.granted_to?(current_user)
        return if current_school_admin?

        render_forbidden("Admin access required")
      end

      # Flag-off: CSG's and unowned reports, never another school's (after a
      # rollback). Activated: the selected school's, or for the platform owner
      # any school's (in the list only when asked).
      def moderated_reports(all_schools: true)
        return ContentReport.legacy_csg unless SchoolContext.enabled?
        return ContentReport.all if all_schools && PlatformOwner.granted_to?(current_user)

        current_school_context.scope(ContentReport)
      end

      def reportable_messages
        SchoolContext.enabled? ? current_school_context.scope(Message) : Message
      end

      # The person in `user_id`: the user, false when the id names nobody, or nil when absent.
      # Activated, a school admin can only name someone who joined the school.
      def safety_person
        return nil if params[:user_id].blank?

        id = Integer(params[:user_id].to_s, 10, exception: false)
        people = User.all
        if SchoolContext.enabled? && !(params[:all_schools] == "true" && PlatformOwner.granted_to?(current_user))
          people = people.where(id: current_school_context.memberships.where.not(state: :pending).select(:user_id))
        end
        (id&.positive? && people.find_by(id: id)) || false
      end

      def page_param
        params.fetch(:page, 1).to_i.clamp(1, 10_000)
      end

      def per_page_param
        params.fetch(:per_page, PER_PAGE).to_i.clamp(1, MAX_PER_PAGE)
      end

      def pagination_json(total_count, page, per_page)
        total_pages = (total_count.to_f / per_page).ceil
        { page: page, per_page: per_page, total_count: total_count, total_pages: total_pages, has_next_page: page < total_pages, has_prev_page: page > 1 }
      end

      def conversation_access(reports)
        ContentReportConversation.access(current_user, reports)
      end

      def report_params
        params.require(:content_report).permit(:message_id, :reported_user_id, :reason, :details)
      end

      def review_params
        params.require(:content_report).permit(:status, :resolution_note)
      end

      def shares_visible_workspace?(reported_user)
        if SchoolContext.enabled?
          return SchoolRecipients.eligible?(user: reported_user, school: current_school_context) if current_school_staff?
        elsif current_user.staff?
          return true
        end

        Workspace.visible_for(current_user).any? do |workspace|
          workspace.recipient_users.reorder(nil).exists?(id: reported_user.id)
        end
      end

      def find_or_initialize_report(message, reported_user)
        return current_user.content_reports.find_or_initialize_by(message: message, reported_user: reported_user) if message

        find_open_report(message, reported_user) || current_user.content_reports.build(message: message, reported_user: reported_user)
      end

      def find_open_report(message, reported_user)
        scope = current_user.content_reports.where(message: message, reported_user: reported_user)
        return scope.first if message

        scope.where(status: %i[pending reviewing]).first
      end

      # The reporter's view of what they filed. Activated, the open report a
      # repeat finds can belong to another school (person reports dedupe per
      # reporter across schools) or predate activation. Then nothing of that
      # report is returned, not even its ID or timestamp: the receipt is built
      # from this request alone, validated like a new report, with a
      # placeholder ID (clients only confirm receipt).
      def render_filed_report(report, message, reported_user)
        unless SchoolContext.enabled? && report.school_id != current_school_context.school_id
          return render json: { content_report: report_json(report) }, status: :created
        end

        receipt = ContentReport.new(reporter: current_user, message: message, reported_user: reported_user,
          school_id: current_school_context.school_id, reason: report_params[:reason], details: report_params[:details])
        return render json: { errors: receipt.errors.full_messages }, status: :unprocessable_entity unless receipt.valid?

        roles = SchoolRecipients.roles_by_user_id(user_ids: [ current_user.id, reported_user.id ], school: current_school_context)
        person = ->(user) { { id: user.id, full_name: user.full_name, email: user.email, role: roles[user.id] } }
        render json: { content_report: {
          id: 0, reason: receipt.reason, details: receipt.details, status: "pending",
          created_at: Time.current, resolved_at: nil,
          reporter: person.call(current_user), reported_user: person.call(reported_user),
          message: nil, reviewed_by: nil
        } }, status: :created
      end

      def report_json(report, access = nil, include_resolution_note: false)
        access ||= conversation_access([ report ])
        load_school_roles([ report ]) if @school_roles.nil?
        payload = {
          id: report.id,
          reason: report.reason,
          details: report.details,
          status: report.status,
          created_at: report.created_at,
          resolved_at: report.resolved_at,
          reporter: user_json(report.reporter, report.school_id),
          reported_user: user_json(report.reported_user, report.school_id),
          message: report.message && {
            id: report.message.id,
            body: report.message.body.to_s.truncate(500),
            channel_id: report.message.channel_id,
            direct_conversation_id: report.message.direct_conversation_id,
            created_at: report.message.created_at,
            conversation: ContentReportConversation.json(report.message, access)
          },
          reviewed_by: report.reviewed_by && user_json(report.reviewed_by, report.school_id)
        }
        payload[:resolution_note] = report.resolution_note if include_resolution_note
        payload
      end

      def user_json(user, school_id = nil)
        role = SchoolContext.enabled? ? @school_roles[[ school_id, user.id ]] : user.role
        { id: user.id, full_name: user.full_name, email: user.email, role: role }
      end

      # Activated, a person's role is their active role in the report's school
      # (nil without one). The global role is CSG's and would show one school's
      # staff to another school's admins. Only the platform owner reads roles
      # outside the selected school.
      def load_school_roles(reports)
        return @school_roles = {} unless SchoolContext.enabled?

        user_ids = reports.flat_map { |report| [ report.reporter_id, report.reported_user_id, report.reviewed_by_id ] }.compact.uniq
        school_ids = reports.map(&:school_id).compact.uniq
        school_ids &= [ current_school_context.school_id ] unless PlatformOwner.granted_to?(current_user)
        @school_roles = SchoolMembership.active.where(school_id: school_ids, user_id: user_ids)
          .pluck(:school_id, :user_id, :role).to_h { |school_id, user_id, role| [ [ school_id, user_id ], role ] }
      end
    end
  end
end
