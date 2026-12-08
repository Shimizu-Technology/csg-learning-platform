module Api
  module V1
    class UsersController < ApplicationController
      rescue_from SchoolDirectory::ObserverRoleConflict do |error|
        render json: { error: error.message, code: "observer_role_conflict" }, status: :unprocessable_entity
      end

      rescue_from SchoolDirectory::InvalidChange do |error|
        render json: { error: error.message }, status: :unprocessable_entity
      end

      USERS_PER_PAGE = 50
      MAX_USERS_PER_PAGE = 100

      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff!, only: [ :index, :show ]
      before_action :require_admin!, only: [ :create, :update, :destroy, :resend_invite, :unarchive ]
      before_action :set_user, only: [ :show, :update, :destroy, :resend_invite, :unarchive ]

      # GET /api/v1/users
      def index
        include_archived = ActiveModel::Type::Boolean.new.cast(params[:include_archived])
        include_enrollments = ActiveModel::Type::Boolean.new.cast(params[:include_enrollments])
        if include_archived && !current_school_admin?
          render_forbidden("Admin access required to include archived users")
          return
        end

        users = directory_users(include_archived)
        if current_school_role == "instructor"
          cohort_ids = school_assignments(current_user).select(:cohort_id)
          peer_ids = CohortInstructorAssignment.where(cohort_id: cohort_ids).select(:user_id)
          student_ids = Enrollment.where(cohort_id: cohort_ids).select(:user_id)
          users = users.where(id: student_ids).or(users.where(id: peer_ids)).or(filter_directory_role(users, :admin))
        end
        if ActiveModel::Type::Boolean.new.cast(params[:people_search])
          # Keep management access unchanged while making messaging discovery
          # honor blocks in either direction, including for staff.
          enrollment_scope = current_school_context ? Enrollment.where(cohort_id: current_school_context.cohorts.select(:id)) : Enrollment
          users = users.where(school_memberships: { state: :active }) if current_school_context
          users = filter_directory_role(users.not_archived, :student).where(id: enrollment_scope.select(:user_id))
            .where.not(id: current_user.blocked_relationship_user_ids)
        end
        # The id tie-break keeps pages stable when names repeat.
        users = order_directory(users)

        if params[:role].present?
          users = filter_directory_role(users, params[:role])
        end

        # Every current web and mobile caller (including installed mobile
        # builds) reads the whole list, so pagination is opt-in: send page or
        # per_page to get one page plus a meta block.
        paginated = params[:page].present? || params[:per_page].present?
        if paginated
          total_count = current_school_context ? users.count(:id) : users.count
          users = users.offset((page_param - 1) * per_page_param).limit(per_page_param)
        end
        users = users.includes(enrollments: :cohort) if include_enrollments && !current_school_context
        teachable_ids = teachable_cohort_ids if include_enrollments

        response_json = {
          users: users.map { |user|
            payload = user_json(user)
            if include_enrollments
              enrollments = school_enrollments(user)
              enrollments = enrollments.select { |enrollment| teachable_ids.include?(enrollment.cohort_id) } if teachable_ids
              payload[:enrollments] = enrollments.map { |enrollment|
                {
                  id: enrollment.id,
                  cohort_id: enrollment.cohort_id,
                  cohort_name: enrollment.cohort.name,
                  cohort_status: enrollment.cohort.effective_status,
                  access_expires_at: enrollment.access_expires_at,
                  status: enrollment.status,
                  enrolled_at: enrollment.enrolled_at,
                  completed_at: enrollment.completed_at
                }
              }
            end
            payload
          }
        }
        response_json[:meta] = pagination_json(total_count) if paginated
        render json: response_json
      end

      # POST /api/v1/users
      def create
        email = user_create_params[:email].to_s.strip.downcase
        if email.blank?
          return render json: { errors: [ "Email is required" ] }, status: :unprocessable_entity
        end

        return create_school_member(email) if current_school_context
        if params[:role].to_s.strip.casecmp?("observer")
          return render json: { errors: [ "Observer invitations require an active school" ] }, status: :unprocessable_entity
        end

        user = User.where("LOWER(email) = ?", email).first || User.new(email: email)
        is_new = user.new_record?
        if !is_new && !LegacyCsgMembership.csg_people(User.all).exists?(user.id)
          Rails.logger.info("[LegacyCsgMembership] invitation suppressed for foreign-only account user_id=#{user.id} actor_id=#{current_user.id}")
          return acknowledge_school_invitation
        end

        neutral_response = is_new && SchoolMembership.exists?
        requested_role = params[:role].to_s.strip.downcase.presence || "student"
        existing_role = LegacyCsgMembership.role_for(user) unless is_new
        if !is_new && existing_role != requested_role
          staff = %w[instructor admin].include?(existing_role)
          message = if requested_role == "student" && staff
            "This email belongs to a staff account. Manage their role in Team before adding them as a student."
          else
            "This account already exists. Change its role explicitly in Team."
          end
          return render json: { error: message, code: staff ? "staff_account_exists" : "account_role_conflict" }, status: :conflict
        end
        user.clerk_id = "pending_#{SecureRandom.uuid}" if user.clerk_id.blank?
        was_archived = user.archived?
        user.archived_at = nil if was_archived
        user.role = User.roles.key?(requested_role) ? requested_role : :student if is_new
        user.github_username = user_create_params[:github_username] if user_create_params[:github_username].present?

        restored = false
        saved = User.transaction do
          next false unless user.save

          restored = LegacyCsgMembership.restore!(user) unless is_new
          true
        end
        return render json: { errors: user.errors.full_messages }, status: :unprocessable_entity unless saved

        warnings = github_username_warnings(user) unless neutral_response
        skip = ActiveModel::Type::Boolean.new.cast(params[:skip_invite])
        send_clerk_invitation_and_email(user) if should_send_invite?(user, is_new: is_new, restoring: was_archived || restored, skip: skip)
        return acknowledge_school_invitation if neutral_response

        render json: { user: user_json(user), **warnings }, status: :created
      end

      # POST /api/v1/users/:id/resend_invite
      def resend_invite
        if current_school_context
          return render json: { error: "User has no pending school invitation" }, status: :unprocessable_entity unless @membership.pending?

          unless dispatch_school_invitation(@membership)
            invitation = school_invitation_json(@membership.reload)
            return render json: { error: invitation[:error] || "The school invitation could not be sent. Try again.",
              code: "school_invite_delivery_failed", invitation: invitation }, status: :service_unavailable
          end

          return render json: { message: "School invitation sent", invitation: school_invitation_json(@membership) }
        end

        if @user.archived?
          return render json: { error: "Archived users must be added again before an invite can be sent" }, status: :unprocessable_entity
        end

        if @user.clerk_id.blank? || !@user.clerk_id.start_with?("pending_")
          return render json: { error: "User has already signed in — no invite needed" }, status: :unprocessable_entity
        end

        invitation = dispatch_invitation(@user)
        if invitation.status == "accepted"
          render json: { error: "User has already signed in — no invite needed" }, status: :unprocessable_entity
        elsif invitation.status == "failed"
          render json: { error: invitation.error, invitation: invitation_json(@user) }, status: :service_unavailable
        else
          render json: { message: "Invite queued for #{@user.email}", invitation: invitation_json(@user) }
        end
      end

      # GET /api/v1/users/:id
      def show
        enrollments = school_enrollments(@user).includes(cohort: :curriculum)
        if current_school_role == "instructor"
          teachable_ids = teachable_cohort_ids
          enrollments = enrollments.select { |enrollment| teachable_ids.include?(enrollment.cohort_id) }
          unless enrollments.any? || directory_role(@user) == "admin" ||
              (directory_role(@user) == "instructor" && school_assignments(@user).where(cohort_id: school_assignments(current_user).select(:cohort_id)).exists?)
            render_forbidden("Cannot access this user")
            return
          end
        end
        render json: {
          user: user_json(@user),
          enrollments: enrollments.map { |e|
            {
              id: e.id,
              cohort_id: e.cohort_id,
              cohort_name: e.cohort.name,
              status: e.status,
              enrolled_at: e.enrolled_at,
              completed_at: e.completed_at
            }
          }
        }
      end

      # PATCH /api/v1/users/:id
      def update
        return update_school_member if current_school_context

        attributes = user_params
        updated = @user.with_lock do
          next false unless @user.update(attributes)

          if attributes.key?(:role) && !@user.saved_change_to_role?
            LegacyCsgMembership.sync!(@user, explicit_role: true)
          end
          true
        end
        if updated
          render json: { user: user_json(@user), **github_username_warnings(@user) }
        else
          render json: { errors: @user.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # DELETE /api/v1/users/:id
      def destroy
        if current_school_context
          membership = directory.revoke(@user.id)
          return render json: { message: "Membership revoked", action: "archived", user: user_json(@user, membership: membership) }
        end

        if @user.id == current_user.id
          return render json: { error: "You cannot archive yourself" }, status: :unprocessable_entity
        end

        if @user.archived?
          return render json: { message: "User already archived", action: "archived", user: user_json(@user) }
        end

        # Cohort email writers lock the user row before adding a reference, so
        # the check and the delete see the same history.
        deleted = @user.with_lock do
          @user.safe_to_hard_delete?.tap { |safe| safe ? @user.destroy! : @user.archive! }
        end
        if deleted
          render json: { message: "Pending invite deleted", action: "deleted" }
        else
          render json: { message: "User archived", action: "archived", user: user_json(@user) }
        end
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotDestroyed, ActiveRecord::RecordNotSaved => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      rescue ActiveRecord::InvalidForeignKey, ActiveRecord::DeleteRestrictionError
        # Backstop: safe_to_hard_delete? should have chosen archiving instead.
        render json: { errors: [ "This user still has linked records. Archive them instead." ] }, status: :unprocessable_entity
      end

      # PATCH /api/v1/users/:id/unarchive
      def unarchive
        if current_school_context
          membership = directory.restore(@user.id)
          return render json: { message: "School membership updated", user: user_json(@user, membership: membership) }
        end

        restored = @user.with_lock do
          was_archived = @user.archived?
          @user.unarchive! if was_archived
          LegacyCsgMembership.restore!(@user) || was_archived
        end
        unless restored
          return render json: { message: "User already active", user: user_json(@user) }
        end

        invitation = dispatch_invitation(@user) if @user.invite_pending?

        render json: {
          message: restored_user_message(invitation),
          user: user_json(@user),
          invitation: invitation && invitation_json(@user)
        }.compact
      end

      private

      def set_user
        if current_school_context
          scope = current_school_context.memberships.joins(:user).merge(SchoolDirectory.visible_memberships)
          scope = scope.where(state: :active) unless current_school_admin?
          @membership = scope.find_by!(user_id: params[:id])
          @user = @membership.user
        else
          @user = LegacyCsgMembership.csg_people(User.all).find(params[:id])
        end
      end

      def directory = SchoolDirectory.new(current_school_context)

      def directory_users(include_archived)
        unless current_school_context
          people = include_archived ? LegacyCsgMembership.csg_people(User.all) : User.not_archived
          return people.includes(:csg_membership)
        end

        states = if include_archived
          SchoolMembership::STATES
        elsif current_school_admin?
          %w[active pending]
        else
          %w[active]
        end
        directory.people(states: states)
      end

      def directory_role(user)
        return LegacyCsgMembership.role_for(user) unless current_school_context

        user == @user ? @membership.role : user.school_role
      end

      def order_directory(users)
        return users.order(:last_name, :first_name, :id) unless current_school_context

        users.order(
          Arel.sql("CASE WHEN school_memberships.state = 'active' THEN users.last_name END"),
          Arel.sql("CASE WHEN school_memberships.state = 'active' THEN users.first_name END"),
          :id
        )
      end

      def filter_directory_role(users, role)
        return LegacyCsgMembership.with_role(users, role) unless current_school_context

        users.where(school_memberships: { role: role })
      end

      def school_enrollments(user)
        return user.enrollments unless current_school_context

        state = user == @user ? @membership.state : user.school_state
        return user.enrollments.none unless state == "active"

        current_school_context.enrollments_for(user)
      end

      def school_assignments(user)
        return user.cohort_instructor_assignments unless current_school_context

        current_school_context.assignments_for(user)
      end

      def create_school_member(email)
        role = params[:role].to_s.strip.downcase.presence || "student"
        membership = directory.invite(email: email, role: role)
        if membership.nil? || membership.pending?
          skip = ActiveModel::Type::Boolean.new.cast(params[:skip_invite])
          dispatch_school_invitation(membership) if membership && !skip
          return acknowledge_school_invitation
        end

        render json: { user: user_json(membership.user, membership: membership) }, status: :created
      rescue SchoolDirectory::RoleConflict => error
        render json: { error: error.message, code: "school_membership_role_conflict" }, status: :conflict
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      def dispatch_school_invitation(membership)
        SchoolInvitationDispatch.new(membership: membership, invited_by: current_user).call
      end

      def school_invitation_json(membership)
        sent_at = membership.current_invitation_sent_at
        status = sent_at ? "sent" : "not_sent"
        error = UserInviteEmailService::SUPPRESSED_MESSAGE if membership.invitation_suppressed? && !sent_at
        { status: status, state: status, sent_at: sent_at, expires_at: sent_at && sent_at + User::INVITE_LINK_LIFETIME, error: error }
      end

      def acknowledge_school_invitation
        render json: { message: "School invitation request received" }, status: :accepted
      end

      def update_school_member
        attributes = user_params.to_h
        profile_attributes = attributes.except(:role)
        unchanged_names = @membership.active? && profile_attributes.all? do |key, value|
          %w[first_name last_name].include?(key) && value == @user[key]
        end
        unless attributes.key?(:role) && (profile_attributes.empty? || unchanged_names)
          return render json: { error: "Update only the school membership role here" }, status: :unprocessable_entity
        end

        membership = directory.update(@user.id, role: attributes[:role])
        render json: { user: user_json(@user, membership: membership) }
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      end

      def page_param
        params.fetch(:page, 1).to_i.clamp(1, 10_000)
      end

      def per_page_param
        params.fetch(:per_page, USERS_PER_PAGE).to_i.clamp(1, MAX_USERS_PER_PAGE)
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

      # The cohorts whose enrollments an instructor may see, in one query,
      # matching User#can_teach_cohort? (admins see every enrollment, so
      # callers only use this for instructors). nil means "no filter".
      def teachable_cohort_ids
        return nil unless current_school_role == "instructor"

        school_assignments(current_user).pluck(:cohort_id).to_set
      end

      def github_username_warnings(user)
        user.github_username_warning ? { warnings: [ user.github_username_warning ] } : {}
      end

      def user_params
        params.permit(:first_name, :last_name, :role, :github_username, :avatar_url)
      end

      def user_create_params
        params.permit(:email, :github_username)
      end

      def send_clerk_invitation_and_email(user)
        dispatch_invitation(user)
      end

      def dispatch_invitation(user)
        UserInvitationDispatchService.new(user: user, invited_by: current_user).call
      end

      def should_send_invite?(user, is_new:, restoring:, skip:)
        return false if skip
        return true if is_new

        restoring && user.invite_pending?
      end

      def user_json(user, membership: @membership)
        payload = {
          id: user.id,
          email: user.email,
          first_name: user.first_name,
          last_name: user.last_name,
          full_name: user.full_name,
          role: current_school_context ? user.role : LegacyCsgMembership.role_for(user),
          github_username: user.github_username,
          avatar_url: user.avatar_url,
          handle: user.handle,
          last_sign_in_at: user.last_sign_in_at,
          last_seen_at: user.last_seen_at,
          archived_at: user.archived_at,
          invite_pending: user.invite_pending?,
          invite_delivery_status: user.invite_delivery_status,
          invite_state: user.invite_state,
          invite_sent_at: user.invite_sent_at,
          invite_expires_at: user.invite_expires_at,
          invite_last_error: user.invite_last_error,
          created_at: user.created_at
        }

        return payload unless current_school_context

        state = membership ? membership.state : user.school_state
        changed_at = membership ? membership.updated_at : user.school_membership_updated_at
        sent_at = membership ? membership.current_invitation_sent_at : user.school_invitation_sent_at
        suppressed = membership ? membership.invitation_suppressed? : user.try(:school_invitation_suppressed) == true
        delivery_status = state == "active" ? "accepted" : (sent_at ? "sent" : "not_sent")
        expires_at = sent_at && sent_at + User::INVITE_LINK_LIFETIME
        payload.merge(
          role: membership ? membership.role : user.school_role,
          archived_at: state == "revoked" ? changed_at : nil,
          membership_state: state,
          invite_pending: state == "pending",
          invite_state: expires_at && expires_at <= Time.current ? "expired" : delivery_status,
          invite_delivery_status: delivery_status,
          invite_sent_at: sent_at, invite_expires_at: expires_at,
          invite_last_error: (UserInviteEmailService::SUPPRESSED_MESSAGE if suppressed && !sent_at),
          last_seen_at: nil, last_sign_in_at: nil
        ).tap do |data|
          unless state == "active"
            data.merge!(first_name: nil, last_name: nil, full_name: user.email.split("@").first,
              avatar_url: nil, github_username: nil, handle: nil, created_at: changed_at)
          end
        end
      end

      def invitation_json(user)
        {
          status: user.invite_delivery_status,
          state: user.invite_state,
          sent_at: user.invite_sent_at,
          expires_at: user.invite_expires_at,
          error: user.invite_last_error
        }
      end

      def restored_user_message(invitation)
        return "User restored" unless invitation
        return "User restored; invitation needs to be retried" if invitation.status == "failed"

        "User restored and invite queued"
      end
    end
  end
end
