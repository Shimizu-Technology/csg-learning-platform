module Api
  module V1
    class AnnouncementsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!, only: [ :create, :update, :destroy ]
      before_action :set_announcement, only: [ :show, :update, :destroy ]
      before_action :authorize_announcement_management!, only: [ :create, :update, :destroy ]

      # "Also email" on a cohort Update (CohortEmails::UpdateEmail).
      rescue_from CohortEmails::ScheduleApprover::Conflict do |error|
        status = error.is_a?(CohortEmails::ScheduleApprover::Unavailable) ? :unprocessable_entity : :conflict
        render json: { error: error.message, code: error.code }, status: status
      end

      # GET /api/v1/announcements
      def index
        audience_scope = apply_audience_filters(base_announcements_scope)
        unless current_school_staff?
          if SchoolContext.enabled?
            school_features = FeatureSwitches.for_setting(current_school_setting)
            enabled_ids = current_user.accessible_cohorts.select { |cohort| FeatureSwitches.for(cohort: cohort, school: school_features)["announcements"] }.map(&:id)
            audience_scope = audience_scope.where(cohort_id: enabled_ids + (FeatureSwitches.for(cohort: announcement_context_cohort, school: school_features)["announcements"] ? [ nil ] : []))
          else
            enabled_ids = current_user.accessible_cohorts.select { |cohort| FeatureSwitches.for(cohort: cohort)["announcements"] }.map(&:id)
            audience_scope = audience_scope.where(cohort_id: enabled_ids + (FeatureSwitches.for(cohort: announcement_context_cohort)["announcements"] ? [ nil ] : []))
          end
        end
        announcements = apply_sort(apply_read_filter(audience_scope)).order(id: :desc)
        total_count = announcements.count
        paged_announcements = announcements
          .offset((page_param - 1) * per_page_param)
          .limit(per_page_param)
          .to_a
        preload_update_email_statuses(paged_announcements)
        unread_projection = AnnouncementUnreadProjection.new(current_user, audience_scope, context: current_school_context)
        notification_index = unread_projection.notifications
          .where(notifiable_id: paged_announcements.map(&:id))
          .index_by(&:notifiable_id)

        render json: {
          announcements: paged_announcements.map { |announcement| announcement_json(announcement, notification_index[announcement.id]) },
          unread_count: unread_projection.count,
          meta: pagination_json(total_count)
        }
      end

      # GET /api/v1/announcements/:id
      def show
        require_feature!("announcements", @announcement.cohort || announcement_context_cohort)
        return if performed?

        unless can_view?(@announcement) || can_manage_view?(@announcement)
          render_forbidden("Announcement is not visible")
          return
        end

        notification_scope = SchoolContext.enabled? ? current_school_context.scope(current_user.notifications) : current_user.notifications
        notification = notification_scope.find_by(notifiable: @announcement)
        notification&.mark_read! unless maintenance_read_only_request?
        render json: { announcement: announcement_json(@announcement, notification, read_summary: read_summary(@announcement)) }
      end

      # POST /api/v1/announcements
      def create
        announcement = Announcement.new(announcement_params)
        announcement.school_id = current_school_context.school_id if SchoolContext.enabled?
        announcement.author = current_user
        announcement.client_request_id = client_request_id
        unless announcement.draft? || announcement.published?
          render json: { errors: [ "A new update is posted or saved as a draft" ] }, status: :unprocessable_entity
          return
        end
        return if schedule_invalid?
        if schedule_param.present?
          unless announcement.draft?
            render json: { errors: [ "Post an update now or schedule it as a draft, not both" ] }, status: :unprocessable_entity
            return
          end
          schedule(announcement)
        end
        if params[:client_request_id].present? && client_request_id.nil?
          render json: { errors: [ "Client request id must be 8 to 64 letters, digits, dashes or underscores" ] }, status: :unprocessable_entity
          return
        end
        if (replayed = replayed_announcement)
          render json: { announcement: announcement_json(replayed) }, status: :created
          return
        end

        email = update_email
        email.refuse_request!
        # Push and fan-out intents commit with the publication. Large audiences
        # are delivered asynchronously and recovered by the hourly tick.
        announcement.push_requested_at = Time.current if announcement.published? && send_push?
        paused = nil
        saved = Announcement.transaction do
          if (email_mode = email.involved?(announcement))
            cohort = current_school_context.cohorts.find_by(id: announcement.cohort_id) if announcement.cohort?
            email.lock_prefix!(announcement, cohort_ids: [ announcement.cohort_id ],
              recipient_cohort: (cohort if announcement.published?))
            email.lock_cohort_rows!(cohort)
          end
          # Only a valid post is charged to the school's daily budget.
          if announcement.published?
            next false unless announcement.valid?
            next false if (paused = paused_send(announcement))
          end
          email.prepare!(announcement, posting: announcement.published?, admin: current_school_admin?) if email_mode
          next false unless announcement.save

          email.commit!(announcement) if email_mode
          announce(announcement) if announcement.published?
          true
        end

        if saved
          render json: { announcement: announcement_json(announcement) }, status: :created
        elsif paused
          render json: { errors: [ paused.message ] }, status: :unprocessable_entity
        else
          render json: { errors: announcement.errors.full_messages }, status: :unprocessable_entity
        end
      rescue ActiveRecord::RecordNotUnique
        # Another request with the same client id committed first; its
        # transaction, notifications included, is the one that counts.
        replayed = replayed_announcement
        raise unless replayed

        render json: { announcement: announcement_json(replayed) }, status: :created
      end

      # PATCH /api/v1/announcements/:id
      def update
        return if schedule_invalid?

        email = update_email
        email.refuse_request!
        paused = nil
        outcome = with_update_email(email) do |email_mode|
          Announcement.transaction do
            if email_mode
              permitted_cohort = announcement_params[:cohort_id] if @announcement.draft?
              target = current_school_context.cohorts.find_by(id: permitted_cohort.presence || @announcement.cohort_id)
              posting = (@announcement.draft? || @announcement.published_at.nil?) && params[:status].to_s == "published"
              email.lock_prefix!(@announcement, cohort_ids: [ @announcement.cohort_id, target&.id ],
                recipient_cohort: (target if posting))
            end
            @announcement.lock!
            refresh_management_authorization!
            # A draft or scheduled update in a cohort these staff can no longer
            # act on (their assignment went, or it moved to a cohort they don't
            # teach) is the same 404 as a missing id. Everything else keeps 403.
            next :not_found if hidden_draft?(@announcement)
            next :not_editor unless @announcement.editable_by?(current_user, context: current_school_context)
            next :cannot_manage unless can_manage?(@announcement)

            never_posted = @announcement.draft? || @announcement.published_at.nil?
            # The tick may have posted it while this request waited for the lock.
            next :already_posted if params.key?(:scheduled_for) && !@announcement.draft?

            permitted = announcement_params
            if SchoolContext.enabled? && permitted[:cohort_id].present? && !current_school_context&.cohorts&.exists?(id: permitted[:cohort_id])
              next :cohort_not_found
            end

            retry_with_update_email!(email, email_mode:,
              posting: never_posted && permitted[:status].to_s == "published",
              target_cohort_id: (@announcement.draft? ? permitted[:cohort_id].presence : nil) || @announcement.cohort_id)

            @announcement.assign_attributes(permitted)
            # The audience it would have after this request.
            next :cannot_manage unless can_manage?(@announcement)

            if never_posted && @announcement.published?
              # Posted now, not at the scheduled time. The push intent is saved
              # in the same UPDATE that posts it.
              @announcement.assign_attributes(scheduled_for: nil, scheduled_by: nil, scheduled_send_push: false)
              @announcement.push_requested_at = Time.current if send_push?
            elsif params.key?(:scheduled_for)
              schedule(@announcement)
            end

            @announcement.record_edit(current_user)
            copy_changed = !@announcement.draft? && (@announcement.will_save_change_to_title? || @announcement.will_save_change_to_body?)
            # Only a valid post is charged to the school's daily budget.
            if never_posted && @announcement.published?
              next :invalid unless @announcement.valid?
              next :paused if (paused = paused_send(@announcement))
            end
            if email_mode
              email.lock_cohort_rows!(@announcement.cohort)
              email.prepare!(@announcement, posting: never_posted && @announcement.published?,
                scheduling: params.key?(:scheduled_for) && @announcement.draft? && @announcement.scheduled_for.present?,
                admin: current_school_admin?)
            end
            next :invalid unless @announcement.save

            email.commit!(@announcement) if email_mode
            if never_posted && @announcement.published?
              announce(@announcement)
            elsif copy_changed
              # Notifications already sent show the current words; nobody is told again.
              notification_scope = SchoolContext.enabled? ? current_school_context.scope(Notification) : Notification
              notification_scope.where(notifiable: @announcement).update_all(title: @announcement.title, body: @announcement.body, updated_at: Time.current)
            end
            :saved
          end
        end

        case outcome
        when :saved then render json: { announcement: announcement_json(@announcement) }
        when :not_found then render_not_found
        when :cohort_not_found then render json: { error: "Cohort not found" }, status: :not_found
        when :not_editor then render_forbidden("Only the author or an admin can change this update")
        when :cannot_manage then render_forbidden("Cannot manage this announcement")
        when :already_posted then render json: { errors: [ "This update has already been posted, so its schedule can't change" ] }, status: :unprocessable_entity
        when :paused then render json: { errors: [ paused.message ] }, status: :unprocessable_entity
        else render json: { errors: @announcement.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # DELETE /api/v1/announcements/:id
      def destroy
        # Under the row lock, so a draft being posted at the same moment is
        # archived after it posts rather than deleted, and the checks see the
        # audience the row has now.
        email = update_email
        refusal = with_update_email(email) do |email_mode|
          Announcement.transaction do
            email.lock_prefix!(@announcement, cohort_ids: [ @announcement.cohort_id ]) if email_mode
            @announcement.lock!
            retry_with_update_email!(email, email_mode:)
            refresh_management_authorization!
            if hidden_draft?(@announcement)
              :not_found
            elsif own_refused_draft?(@announcement)
              @announcement.destroy!
              nil
            elsif !can_manage?(@announcement)
              "Cannot manage this announcement"
            elsif !@announcement.draft?
              was_archived = @announcement.archived?
              @announcement.update!(status: :archived, archived_at: Time.current)
              if email_mode && !was_archived
                email.lock_cohort_rows!(@announcement.cohort)
                email.stop!(@announcement)
              end
              nil
            elsif @announcement.editable_by?(current_user, context: current_school_context)
              @announcement.destroy!
              nil
            else
              "Only the author or an admin can delete this draft"
            end
          end
        end
        return render_not_found if refusal == :not_found
        return render_forbidden(refusal) if refusal

        render json: { announcement: announcement_json(@announcement) }
      end

      private

      def authorize_announcement_management!
        if SchoolContext.enabled? && action_name == "create" && announcement_params[:cohort_id].present?
          unless current_school_context.cohorts.exists?(id: announcement_params[:cohort_id])
            render json: { error: "Cohort not found" }, status: :not_found
            return
          end
        end

        announcement = @announcement || Announcement.new(announcement_params)
        return if can_manage?(announcement)
        return if action_name == "destroy" && own_refused_draft?(announcement)

        render_forbidden("Cannot manage this announcement")
      end

      # Can post to this audience: admins anywhere, instructors in the
      # cohorts they teach (StaffCohortScope).
      def can_manage?(announcement)
        if SchoolContext.enabled?
          return false unless current_school_context&.for_user?(current_user) && current_school_context.staff?
          return true if staff_scope.admin?

          return announcement.cohort? && announcement.cohort_id.present? && staff_scope.visible?(announcement.cohort_id)
        end

        return false unless current_user.staff? && !current_user.archived?
        return true if staff_scope.admin?

        announcement.cohort? && announcement.cohort_id.present? && staff_scope.visible?(announcement.cohort_id)
      end

      def hidden_draft?(announcement)
        active_staff = SchoolContext.enabled? ? current_school_staff? : (current_user.staff? && !current_user.archived?)
        announcement.draft? && active_staff && !can_manage_view?(announcement)
      end

      def own_refused_draft?(announcement)
        active_staff = SchoolContext.enabled? ? current_school_staff? : (current_user.staff? && !current_user.archived?)
        active_staff && announcement.draft? && announcement.schedule_failure.present? && announcement.author_id == current_user.id
      end

      def can_manage_view?(announcement)
        return true if own_refused_draft?(announcement)

        can_manage?(announcement) && (!announcement.draft? || announcement.editable_by?(current_user, context: current_school_context))
      end

      def can_edit?(announcement)
        announcement.editable_by?(current_user, context: current_school_context) && can_manage?(announcement)
      end

      def can_archive?(announcement)
        announcement.published? && can_manage?(announcement)
      end

      def staff_scope
        @staff_scope ||= StaffCohortScope.new(current_user, context: current_school_context)
      end

      def refresh_management_authorization!
        if SchoolContext.enabled?
          slug = current_school_context&.school_slug
          refreshed = User.uncached do
            @current_user = User.find(current_user.id)
            SchoolContext.resolve(user: @current_user, selector: slug) if slug.present?
          rescue SchoolContext::Denied
            nil
          end
          SchoolContext::Request.context = refreshed
          assignments = User.uncached do
            refreshed ? refreshed.assignments_for(@current_user).includes(:cohort).to_a : []
          end
          @staff_scope = StaffCohortScope.new(@current_user, context: refreshed, taught_cohort_ids: assignments.map(&:cohort_id))
          if (assignment = assignments.find { |item| item.cohort_id == @announcement.cohort_id })
            @announcement.cohort = assignment.cohort
          end
          return
        end

        # Both the identity's role/archive state and its cohort assignments
        # may have changed since the before_action. Read both afresh in one
        # statement, bypassing the early check's query and association caches.
        @current_user = User.uncached do
          User.eager_load(cohort_instructor_assignments: :cohort).where(id: current_user.id).load.first!
        end
        assignments = current_user.cohort_instructor_assignments
        @staff_scope = StaffCohortScope.new(current_user, taught_cohort_ids: assignments.map(&:cohort_id))
        # Reuse the cohort loaded by the fresh check for validation and
        # fan-out, keeping publishing at five statements under the row lock.
        if (assignment = assignments.find { |item| item.cohort_id == @announcement.cohort_id })
          @announcement.cohort = assignment.cohort
        end
      end

      # The school's daily announcement budget and spam hold (W5-SEND-BUDGET).
      # Returns the refusal, or nil when the update may be posted. The check
      # runs in its own savepoint and fails open, and the charge is written
      # only after this request's publish transaction commits.
      def paused_send(announcement)
        school_id = announcement.school_id || (School::CSG_ID unless SchoolContext.enabled?)
        decision = SendBudget.consume(school_id, :announcements, charge_on: :commit)
        decision unless decision.allowed?
      end

      def update_email
        @update_email ||= CohortEmails::UpdateEmail.new(context: current_school_context, actor: current_user,
          request: CohortEmails::UpdateEmail.request(params[:cohort_email]))
      end

      # Runs the save once, with the email locks when the Update's email is
      # involved. If email involvement, the stored confirmer/signer, or the
      # locked cohort changes between the unlocked read and the row lock,
      # restarts from L1 in documented lock order rather than locking late.
      def with_update_email(email)
        attempts = 0
        email_mode = email.involved?(@announcement)
        begin
          yield email_mode
        rescue CohortEmails::UpdateEmail::Retry
          attempts += 1
          if attempts > 2
            raise CohortEmails::UpdateEmail::Conflict.new("update_email_reconfirm", "Confirm the email again, or turn it off, before posting.")
          end
          @announcement.reload
          email.involve!
          email_mode = true
          retry
        end
      end

      def retry_with_update_email!(email, email_mode:, posting: false, target_cohort_id: nil)
        if email_mode
          email.verify_locked_prefix!(@announcement, posting:, target_cohort_id:)
          return
        end
        return unless CohortEmails::UpdateEmail.enabled_for?(current_school_context) && @announcement.cohort_email_options.present?

        raise CohortEmails::UpdateEmail::Retry
      end

      # What admins see about each Update's email, read once per page.
      def preload_update_email_statuses(announcements)
        return unless update_email_visible?

        @update_email_statuses = CohortEmails::UpdateEmail.statuses(announcements, context: current_school_context)
      end

      def update_email_visible?
        return @update_email_visible if defined?(@update_email_visible)

        @update_email_visible = current_school_admin? && CohortEmails::UpdateEmail.enabled_for?(current_school_context)
      end

      def update_email_status(announcement)
        return unless announcement.has_attribute?(:cohort_email_options) && announcement.cohort_email_options.present? && update_email_visible?

        @update_email_statuses ||= {}
        unless @update_email_statuses.key?(announcement.id)
          @update_email_statuses.merge!(CohortEmails::UpdateEmail.statuses([ announcement ], context: current_school_context))
        end
        @update_email_statuses[announcement.id]
      end

      # Record durable delivery work inside the publish transaction.
      def announce(announcement)
        NotificationDeliveryService.announcement_published(announcement, push: announcement.push_requested_at.present?)
      end

      def set_announcement
        base = SchoolContext.enabled? ? current_school_context.scope(Announcement) : Announcement.legacy_csg
        @announcement = base.drafts_visible_to(current_user, context: current_school_context).find_by(id: params[:id])
        @announcement = nil if @announcement && hidden_draft?(@announcement)
        render_not_found unless @announcement
      end

      def render_not_found
        render json: { error: "Update not found" }, status: :not_found
      end

      CLIENT_REQUEST_ID = /\A[A-Za-z0-9_-]{8,64}\z/

      def client_request_id
        value = params[:client_request_id]
        value if value.is_a?(String) && CLIENT_REQUEST_ID.match?(value)
      end

      def replayed_announcement
        return unless client_request_id

        scope = SchoolContext.enabled? ? current_school_context.scope(Announcement) : Announcement.legacy_csg
        scope.find_by(author_id: current_user.id, client_request_id: client_request_id)
      end

      def schedule_param
        return @schedule_param if defined?(@schedule_param)

        raw = params[:scheduled_for]
        @schedule_param = if raw.nil? || raw == ""
          nil
        elsif raw.is_a?(String) && Iso8601TimeInput.explicit_offset?(raw)
          begin
            Time.iso8601(raw.strip)
          rescue ArgumentError
            :invalid
          end
        else
          :invalid
        end
      end

      def schedule_invalid?
        return false unless schedule_param == :invalid

        render json: { errors: [ "Send time must be an ISO 8601 time with a UTC offset" ] }, status: :unprocessable_entity
        true
      end

      def schedule(announcement)
        if schedule_param
          announcement.scheduled_for = schedule_param
          announcement.scheduled_by = current_user
          announcement.scheduled_send_push = send_push? if params.key?(:send_push)
        else
          announcement.assign_attributes(scheduled_for: nil, scheduled_by: nil, scheduled_send_push: false)
        end
      end

      def read_summary(announcement)
        return nil if announcement.draft? || !can_manage_view?(announcement)

        scope = SchoolContext.enabled? ? current_school_context.scope(Notification) : Notification
        notified, read = scope.where(notifiable: announcement).pick(Arel.sql("COUNT(*)"), Arel.sql("COUNT(read_at)"))
        { notified: notified.to_i, read: read.to_i }
      end

      def announcement_params
        permitted = params.permit(:title, :body, :audience, :cohort_id, :status, :pinned)
        permitted[:cohort_id] = nil if permitted.key?(:audience) && permitted[:audience] != "cohort"
        permitted
      end

      def send_push?
        ActiveModel::Type::Boolean.new.cast(params[:send_push])
      end

      def announcement_context_cohort
        current_user.accessible_cohorts.find_by(id: params[:cohort_id]) if params[:cohort_id].present?
      end

      def base_announcements_scope
        scope = if current_school_staff? && params[:scope] == "manage"
          if SchoolContext.enabled?
            base = current_school_context.scope(Announcement)
            managed = if current_school_admin?
              base
            else
              base.where(audience: :cohort, cohort_id: current_school_context.assignments_for(current_user).select(:cohort_id))
                .or(base.draft.where(author_id: current_user.id).where.not(schedule_failure: nil))
            end
            managed.drafts_visible_to(current_user, context: current_school_context)
          else
            base = Announcement.legacy_csg
            managed = if current_user.admin?
              base
            else
              base.where(audience: :cohort, cohort_id: current_user.cohort_instructor_assignments.select(:cohort_id))
                .or(base.draft.where(author_id: current_user.id).where.not(schedule_failure: nil))
            end
            managed.drafts_visible_to(current_user)
          end
        else
          Announcement.visible_for(current_user, context: current_school_context)
        end

        scope.includes(:cohort, :author, :edited_by)
      end

      def apply_audience_filters(scope)
        scoped = scope
        scoped = scoped.where(audience: params[:audience]) if Announcement.audiences.key?(params[:audience].to_s)

        if current_school_staff? && params[:scope] == "manage"
          case params[:status].to_s
          when "scheduled" then scoped = scoped.scheduled
          when "draft" then scoped = scoped.unscheduled_drafts
          else scoped = scoped.where(status: params[:status]) if Announcement.statuses.key?(params[:status].to_s)
          end
        else
          scoped = scoped.where.not(status: :archived)
        end

        if params[:cohort_id].present?
          cohort_filter = SchoolContext.enabled? ? current_school_context.cohorts.where(id: params[:cohort_id]).select(:id) : params[:cohort_id]
          if params[:scope] == "manage"
            scoped = scoped.where(cohort_id: cohort_filter)
          else
            # Reader context includes school-wide notices; audience=cohort is
            # the explicit exact-cohort filter. Management stays exact.
            scoped = scoped.where(cohort_id: cohort_filter).or(scoped.where(audience: :global))
          end
        end
        scoped
      end

      def apply_read_filter(scope)
        return scope unless %w[read unread].include?(params[:read].to_s)

        notification_scope = SchoolContext.enabled? ? current_school_context.scope(current_user.notifications) : current_user.notifications
        unread_notification_ids = notification_scope.announcement.unread.select(:notifiable_id)

        if params[:read] == "read"
          scope.where.not(id: unread_notification_ids)
        else
          scope.where(id: unread_notification_ids)
        end
      end

      def apply_sort(scope)
        case params[:sort]
        when "published_asc"
          scope.order(pinned: :desc, published_at: :asc, created_at: :asc)
        when "created_desc"
          scope.order(created_at: :desc)
        when "created_asc"
          scope.order(created_at: :asc)
        when "updated_desc"
          scope.order(updated_at: :desc)
        when "updated_asc"
          scope.order(updated_at: :asc)
        when "scheduled_asc"
          scope.order(scheduled_for: :asc, id: :asc)
        else
          scope.ordered
        end
      end

      def page_param
        params.fetch(:page, 1).to_i.clamp(1, 10_000)
      end

      def per_page_param
        params.fetch(:per_page, 20).to_i.clamp(1, 100)
      end

      def pagination_json(total_count)
        total_pages = (total_count.to_f / per_page_param).ceil

        {
          page: page_param,
          per_page: per_page_param,
          total_count: total_count,
          total_pages: total_pages,
          has_next_page: page_param < total_pages,
          has_prev_page: page_param > 1
        }
      end

      def can_view?(announcement)
        Announcement.visible_for(current_user, context: current_school_context).where(id: announcement.id).exists?
      end

      def announcement_json(announcement, notification = nil, read_summary: nil)
        scheduled_for = announcement.scheduled_for if announcement.draft?
        # Preserve precision used by cohort email consent without changing ordinary timestamps.
        scheduled_for = scheduled_for.iso8601(6) if scheduled_for && scheduled_for.usec % 1_000 != 0

        {
          id: announcement.id,
          title: announcement.title,
          body: announcement.body,
          audience: announcement.audience,
          status: announcement.status,
          pinned: announcement.pinned,
          published_at: announcement.published_at,
          archived_at: announcement.archived_at,
          cohort_id: announcement.cohort_id,
          cohort_name: announcement.cohort&.name,
          author: announcement.author && {
            id: announcement.author.id,
            full_name: announcement.author.full_name,
            email: announcement.author.email
          },
          read_at: notification&.read_at,
          unread: notification.present? && !notification.read?,
          edited_at: announcement.edited_at,
          edited_by: announcement.edited_by && {
            id: announcement.edited_by.id,
            full_name: announcement.edited_by.full_name
          },
          can_edit: can_edit?(announcement),
          can_archive: can_archive?(announcement),
          # Only while it waits: once posted, published_at says when it went out.
          scheduled_for: scheduled_for,
          scheduled_send_push: announcement.scheduled? && announcement.scheduled_send_push,
          schedule_time_zone: Announcement.schedule_time_zone(context: current_school_context),
          schedule_failure: announcement.draft? ? announcement.schedule_failure : nil,
          read_summary: read_summary,
          created_at: announcement.created_at,
          updated_at: announcement.updated_at
        }.tap do |json|
          # Only for school admins while the school's cohort email is on.
          status = update_email_status(announcement)
          json[:cohort_email] = status if status
        end
      end
    end
  end
end
