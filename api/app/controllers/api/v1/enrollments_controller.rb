module Api
  module V1
    class EnrollmentsController < ApplicationController
      include CohortSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin_or_observer_read!, only: %i[index show]
      before_action :require_admin!, except: %i[index show]
      before_action :set_cohort, only: [ :index, :create, :bulk ]
      before_action :set_enrollment, only: :show

      ENROLL_BEFORE_DISPATCH = "Enroll this learner before sending an invitation".freeze

      # GET /api/v1/cohorts/:cohort_id/enrollments
      def index
        enrollments = @cohort.roster(context: current_school_context).includes(:user)
        active_ids = current_school_context&.memberships&.active&.where(user_id: enrollments.select(:user_id))&.pluck(:user_id)&.to_set
        render json: {
          enrollments: enrollments.map { |e| enrollment_json(e, hide_name: active_ids ? !active_ids.include?(e.user_id) : false) }
        }
      end

      # GET /api/v1/enrollments/:id
      def show
        render json: { enrollment: enrollment_json(@enrollment, include_progress: true, hide_name: name_hidden?(@enrollment.user_id)) }
      end

      # POST /api/v1/cohorts/:cohort_id/enrollments
      def create
        user, enrollment = with_school_admin_write do
          users = current_school_context ? enrollable_school_users : LegacyCsgMembership.csg_people(User.all)
          user = users.find(params[:user_id])
          enrollment = nil

          user.with_lock do
            raise ActiveRecord::RecordNotFound if current_school_context && user.archived?

            @cohort.with_lock do
              enrollment = @cohort.enrollments.new(user: user)
              enrollment.assign_cohort_content_defaults! if enrollment.save && !@cohort.alumni?
            end
          end
          [ user, enrollment ]
        end

        if enrollment.persisted?
          invitation = dispatch_invitation(user)
          unless current_school_context || user.invite_pending?
            notification = Notification.create!(
              user: user,
              actor: current_user,
              notifiable: enrollment,
              notification_type: :system,
              title: "You've been added to #{@cohort.name}",
              body: "Open your cohort workspace to see your class, schedule, and messages.",
              path: "/cohorts/#{@cohort.id}"
            )
            NotificationDeliveryService.system_notice(enrollment, [ notification ])
          end
          render json: {
            enrollment: enrollment_json(enrollment, hide_name: name_hidden?(user.id)),
            invitation: invitation && {
              status: invitation.status,
              error: invitation.error
            }
          }.compact, status: :created
        else
          render json: { errors: enrollment.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # Provider dispatch happens after the enrollment transaction commits.
      def bulk
        rows = params[:rows]
        unless rows.is_a?(Array) && rows.size.between?(1, 200)
          return render json: { errors: [ "Provide between 1 and 200 rows" ] }, status: :unprocessable_entity
        end
        dispatch_only = ActiveModel::Type::Boolean.new.cast(params[:dispatch_only])
        inviting = ActiveModel::Type::Boolean.new.cast(params[:send_invite])
        limit = inviting || dispatch_only ? 3 : 25
        return render json: { errors: [ "This mode accepts at most #{limit} rows" ] }, status: :unprocessable_entity if rows.size > limit

        key = "bulk-enrollment-rows:#{current_user.id}:#{Time.current.to_i / 10.minutes.to_i}"
        count = ApiRateLimits::STORE.read(key).to_i
        return render_rate_limit(10.minutes) if count + rows.size > 1000
        ApiRateLimits::STORE.increment(key, rows.size, expires_in: 10.minutes, initial: 0)
        if current_school_context
          results = scoped_bulk_enrollment(rows, dispatch_only: dispatch_only)
          add_school_invitation_results(results) if inviting
          return render json: { results: results }
        end

        users = User.where("LOWER(email) IN (?)", rows.filter_map { |row| row[:email].to_s.strip.downcase if row.is_a?(ActionController::Parameters) }).index_by { |user| user.email.downcase }
        enrollments = @cohort.enrollments.index_by(&:user_id)

        seen = Set.new
        results = rows.map.with_index do |row, index|
          email = row.is_a?(ActionController::Parameters) ? row[:email].to_s.strip.downcase : ""
          result = { row: index + 1, email: email }
          if !email.match?(URI::MailTo::EMAIL_REGEXP)
            result.merge(status: "error", error: "Invalid email")
          elsif !seen.add?(email)
            result.merge(status: "duplicate")
          else
            begin
              attempts = 0
              begin
                created = false
                user = nil
                enrollment = nil
                User.transaction(requires_new: true) do
                  user = users[email]
                  raise ArgumentError, ENROLL_BEFORE_DISPATCH if dispatch_only && !user

                  existing_account = user.present?
                  user ||= User.create!(email: email, clerk_id: "pending_#{SecureRandom.uuid}", role: :student,
                    first_name: row[:first_name].to_s.strip, last_name: row[:last_name].to_s.strip)
                  users[email] = user
                  user.with_lock do
                    if existing_account && !LegacyCsgMembership.csg_people(User.all).exists?(user.id)
                      raise ArgumentError, dispatch_only ? ENROLL_BEFORE_DISPATCH : "Learner not found"
                    end
                    raise ArgumentError, "This email belongs to a staff or archived account" if !user.student? || user.archived?
                    raise ArgumentError, ENROLL_BEFORE_DISPATCH if dispatch_only && !enrollments[user.id]

                    @cohort.with_lock do
                      enrollment = enrollments[user.id]
                      unless enrollment
                        # Under the cohort lock: with_lock reloaded the cohort,
                        # so a "Make a copy for this cohort" that committed
                        # since the request started is seen here, and the
                        # defaults and modules come from its copy.
                        @cohort.initialize_content_defaults!
                        enrollment = @cohort.enrollments.create!(user: user)
                        assign_bulk_content_defaults(enrollment) unless @cohort.alumni?
                        enrollments[user.id] = enrollment
                        created = true
                      end
                    end
                  end
                end
              rescue ActiveRecord::RecordNotUnique
                users[email] = User.where("LOWER(email) = ?", email).first
                enrollments = @cohort.enrollments.index_by(&:user_id)
                attempts += 1
                retry if attempts < 3
                raise
              end
              if enrollment.dropped?
                result.merge(status: "previously_dropped", user_id: user.id, enrollment_id: enrollment.id)
              else
                invitation = dispatch_invitation(user)

                if created && !user.invite_pending?
                  notification = Notification.create!(user: user, actor: current_user, notifiable: enrollment, notification_type: :system,
                    title: "You've been added to #{@cohort.name}",
                    body: "Open your cohort workspace to see your class, schedule, and messages.", path: "/cohorts/#{@cohort.id}")
                  NotificationDeliveryService.system_notice(enrollment, [ notification ])
                end
                result.merge(status: created ? "enrolled" : "already_enrolled", user_id: user.id, enrollment_id: enrollment.id, invitation_status: invitation&.status, error: invitation&.error).compact
              end
            rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, ArgumentError => error
              result.merge(status: "error", error: error.is_a?(ArgumentError) ? error.message : "Could not save this row")
            end
          end
        end
        render json: { results: results }
      rescue ActiveRecord::RecordInvalid => error
        render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
      rescue SchoolDirectory::RoleConflict => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      # PATCH /api/v1/enrollments/:id
      def update
        updated = with_school_admin_write do
          set_enrollment
          @enrollment.user.with_lock do
            @enrollment.with_learning_write_guard(request_started_at: @learning_request_started_at) do
              @enrollment.association(:cohort).reset
              @enrollment.update(enrollment_params)
            end
          end
        end
        if updated
          render json: { enrollment: enrollment_json(@enrollment, hide_name: name_hidden?(@enrollment.user_id)) }
        else
          render json: { errors: @enrollment.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # DELETE /api/v1/enrollments/:id
      def destroy
        destroyed = with_school_admin_write do
          set_enrollment
          @enrollment.destroy
        end
        if destroyed
          head :no_content
        else
          render json: { errors: @enrollment.errors.full_messages }, status: :conflict
        end
      end

      private

      def set_cohort
        @cohort = cohort_scope.find(params[:cohort_id])
      end

      def set_enrollment
        enrollments = current_school_context ? Enrollment.for_school(context: current_school_context) : Enrollment.all
        enrollments = enrollment_scope.where(cohort_id: cohort_scope.select(:id)) if current_school_observer?
        @enrollment = enrollments.find(params[:id])
      end

      def enrollment_params
        params.permit(:status)
      end

      def send_invite?
        ActiveModel::Type::Boolean.new.cast(params[:send_invite])
      end

      def dispatch_invitation(user)
        return unless send_invite?
        return dispatch_school_invitation(user.id) if current_school_context
        return UserInvitationDispatchService::Result.new(status: "not_needed", error: nil) unless user.invite_pending?

        UserInvitationDispatchService.new(user: user, invited_by: current_user).call
      rescue StandardError
        UserInvitationDispatchService::Result.new(status: "failed", error: "Invitation failed. Retry from the cohort roster.")
      end

      def enrollable_school_users(include_archived_pending: false)
        learners = current_school_context.memberships.student.where(state: %w[active pending])
        users = User.not_archived.where(id: learners.select(:user_id))
        return users unless include_archived_pending

        # Dispatch reports failures for archived invitees alongside the other rows.
        users.or(User.where(id: learners.pending.select(:user_id)))
      end

      def dispatch_school_invitation(user_id)
        membership = current_school_context.memberships.student.pending.find_by(user_id: user_id)
        return UserInvitationDispatchService::Result.new(status: "not_needed", error: nil) unless membership

        if SchoolInvitationDispatch.new(membership: membership, invited_by: current_user).call(resend: false, expected_role: "student")
          UserInvitationDispatchService::Result.new(status: "sent", error: nil)
        else
          error = if membership.reload.invitation_suppressed?
            UserInviteEmailService::SUPPRESSED_MESSAGE
          else
            "Invitation failed. Retry from the cohort roster."
          end
          UserInvitationDispatchService::Result.new(status: "failed", error: error)
        end
      end

      def add_school_invitation_results(results)
        results.each do |result|
          next unless %w[enrolled already_enrolled].include?(result[:status])

          invitation = dispatch_school_invitation(result.fetch(:user_id))
          result.merge!({ invitation_status: invitation.status, error: invitation.error }.compact)
        end
      end

      # The whole batch rolls back for invalid identifiers or ineligible rows.
      # Only an email row without a user ID can provision a school membership.
      def scoped_bulk_enrollment(rows, dispatch_only:)
        with_school_admin_write do
          requested = rows.map do |row|
            raise ActiveRecord::RecordNotFound unless row.is_a?(ActionController::Parameters)

            [ row[:email].to_s.strip.downcase, row[:user_id] ]
          end
          emails = requested.map(&:first)
          users = enrollable_school_users(include_archived_pending: dispatch_only)
            .where("LOWER(email) IN (?)", emails).order(:id).lock.index_by { |user| user.email.downcase }
          requested.each do |email, requested_id|
            next if requested_id.nil?

            user = users[email]
            raise ActiveRecord::RecordNotFound unless user && user.id.to_s == requested_id.to_s
          end
          unless dispatch_only
            new_rows = emails.each_with_index.uniq { |email, _| email }.reject { |email, _| users.key?(email) }
            new_rows.sort_by(&:first).each do |email, index|
              users[email] = provision_bulk_learner(email, rows[index])
            end
          end
          targets = emails.map { |email| users.fetch(email) { raise ActiveRecord::RecordNotFound } }

          @cohort.with_lock do
            seen = Set.new
            targets.map.with_index do |user, index|
              result = { row: index + 1, email: emails[index] }
              next result.merge(status: "duplicate") unless seen.add?(user.id)

              enrollment = @cohort.enrollments.find_or_initialize_by(user: user)
              created = enrollment.new_record?
              raise ActiveRecord::RecordNotFound if dispatch_only && created
              require_owned_teaching_record!(enrollment)

              if created
                enrollment.save!
                @cohort.initialize_content_defaults!
                assign_bulk_content_defaults(enrollment) unless @cohort.alumni?
              end
              status = if enrollment.dropped?
                "previously_dropped"
              else
                created ? "enrolled" : "already_enrolled"
              end
              result.merge(status: status, user_id: user.id, enrollment_id: enrollment.id)
            end
          end
        end
      end

      def provision_bulk_learner(email, row)
        raise ActiveRecord::RecordNotFound unless email.match?(URI::MailTo::EMAIL_REGEXP)

        membership = SchoolDirectory.new(current_school_context).invite(email: email, role: "student",
          first_name: row[:first_name].to_s.strip, last_name: row[:last_name].to_s.strip)
        raise ActiveRecord::RecordNotFound unless membership.active? || membership.pending?

        membership.user
      end

      # Call under the cohort lock. Modules are read once per curriculum, from
      # the cohort's current one, never the one it had when the request began.
      def assign_bulk_content_defaults(enrollment)
        @bulk_modules ||= {}
        modules = @bulk_modules[@cohort.curriculum_id] ||= @cohort.teaching_modules(context: current_school_context).to_a
        rows = modules.filter_map do |mod|
          defaults = @cohort.content_defaults[mod.id.to_s]
          next unless defaults && defaults["assigned"]

          { enrollment_id: enrollment.id, module_id: mod.id, unlocked: defaults["unlocked"], unlock_date_override: defaults["unlock_date_override"], availability_changed_at: Time.current, **enrollment.teaching_assignment_keys }
        end
        ModuleAssignment.insert_all(rows) if rows.any?
      end

      # Only an active member of this school is shown by their stored name. A
      # pending, revoked or archived membership (e.g. an account from another
      # school that hasn't accepted) shows the email prefix instead.
      def name_hidden?(user_id)
        current_school_context.present? && !current_school_context.memberships.active.exists?(user_id: user_id)
      end

      def enrollment_json(enrollment, include_progress: false, hide_name: false)
        name = hide_name ? enrollment.user.email.split("@").first : enrollment.user.full_name
        if current_school_observer?
          return {
            id: enrollment.id, cohort_id: enrollment.cohort_id, status: enrollment.status,
            user: { id: enrollment.user_id, full_name: name }
          }
        end

        json = {
          id: enrollment.id,
          user_id: enrollment.user_id,
          cohort_id: enrollment.cohort_id,
          user_name: name,
          user_email: enrollment.user.email,
          status: enrollment.status,
          invited_at: enrollment.invited_at,
          joined_at: enrollment.joined_at,
          enrolled_at: enrollment.enrolled_at,
          completed_at: enrollment.completed_at,
          access_expires_at: enrollment.access_expires_at,
          support_expires_at: enrollment.support_expires_at,
          module_assignments: enrollment.teaching_assignment_scope(ModuleAssignment, context: current_school_context).includes(:curriculum_module).map { |assignment|
            {
              id: assignment.id,
              module_id: assignment.module_id,
              module_name: assignment.curriculum_module.name,
              unlocked: assignment.unlocked,
              unlock_date_override: assignment.unlock_date_override
            }
          }
        }

        if include_progress
          # The learner's own counts (LearnerProgress), as every other surface shows them.
          overall = LearnerProgress.for_all([ enrollment ]).fetch(enrollment.id).overall
          json[:total_blocks] = overall[:total]
          json[:completed_blocks] = overall[:completed]
          json[:progress_percentage] = overall[:percentage]
          json[:completed_lessons] = overall[:completed_lessons]
          json[:total_lessons] = overall[:total_lessons]
        end

        json
      end
    end
  end
end
