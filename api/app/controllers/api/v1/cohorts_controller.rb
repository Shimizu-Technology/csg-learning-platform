module Api
  module V1
    class CohortsController < ApplicationController
      include CohortSchoolBoundary
      include DeploymentGithubBoundary
      self.school_access = :required
      rescue_from ActiveRecord::InvalidForeignKey, with: :render_teaching_membership_violation

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_staff_or_observer_read!, only: [ :index, :show ]
      before_action :require_staff!, only: [ :student_view, :github_access, :github_sync_health ]
      before_action :require_admin!, except: [ :index, :accessible, :home, :show, :student_view, :github_access, :github_sync_health ]
      before_action :reject_legacy_settings_write!, only: [ :create, :update ]
      before_action :set_cohort, only: [ :home, :show, :github_access, :github_sync_health, :update, :destroy, :module_access, :announcements, :class_resources, :setup_readiness, :verify_offering_price ]
      before_action :set_cohort_with_lessons, only: [ :student_view ]
      before_action :authorize_staff_cohort!, only: [ :show, :student_view, :github_access, :github_sync_health ]

      # GET /api/v1/cohorts
      def index
        if current_school_observer?
          return render json: { cohorts: current_school_context.cohorts.order(start_date: :desc).map { |cohort| observer_cohort_json(cohort) } }
        end

        cohorts = current_user.accessible_cohorts.includes(
          :cohort_module_schedules,
          :cohort_module_submission_windows,
          { office_hours: :created_by },
          curriculum: [ :modules, { cohort_copy: :cohort } ]
        ).order(start_date: :desc)
        render json: {
          cohorts: cohorts.map { |c|
            base = cohort_json(c)
            base[:modules] = c.teaching_modules(context: current_school_context).order(:position).map { |m| { id: m.id, name: m.name } }
            base
          }
        }
      end

      # The switcher list is available to every signed-in role. It is also the
      # source of truth when a saved cohort selection has become unauthorized.
      def accessible
        cohorts = current_user.accessible_cohorts.includes({ curriculum: { cohort_copy: :cohort } }, :workspace).order(start_date: :desc)
        enrollment_statuses = current_school_role == "student" ? viewer_enrollments.includes(cohort: [ :support_instructor, :workspace, :recordings, :private_meeting_config, { curriculum: :curriculum_resources } ]).where(cohort_id: cohorts.map(&:id)).index_by(&:cohort_id) : {}
        upcoming_meeting_cohort_ids = if current_school_role == "student"
          current_user.student_private_meeting_bookings.confirmed
            .where(cohort_id: cohorts.map(&:id))
            .where("ends_at > ?", Time.current)
            .distinct
            .pluck(:cohort_id)
            .to_set
        else
          Set.new
        end
        blocked_instructors = UserBlock.related_user_ids(current_user.id, enrollment_statuses.values.map { |enrollment| enrollment.cohort.support_instructor_id }.compact)
        render json: { cohorts: cohorts.map { |cohort|
          features = FeatureSwitches.for(cohort: cohort)
          enrollment = enrollment_statuses[cohort.id]
          {
            id: cohort.id,
            name: cohort.name,
            status: cohort.effective_status,
            cohort_type: cohort.cohort_type,
            features: FeatureSwitches.for_client(features),
            curriculum_name: CurriculumName.in_cohort(cohort),
            curriculum_id: cohort.curriculum_id,
            course_delivery: cohort.course_delivery,
            workspace_id: (cohort.school_workspace(context: current_school_context)&.id unless current_school_observer?),
            capabilities: enrollment && EnrollmentCapabilities.for(enrollment, features: features, blocked_support: blocked_instructors.include?(cohort.support_instructor_id), context: current_school_context),
            enrollment_status: enrollment&.status,
            joined_at: enrollment&.joined_at,
            **(enrollment ? {
              private_meetings_enabled: PrivateMeetingScheduler.eligible?(enrollment, features: features),
              **(upcoming_meeting_cohort_ids.include?(cohort.id) ? { has_upcoming_private_meeting: true } : {})
            } : {}),
            **(features["student_experience_v2"] == true && enrollment ? { available_features: StudentFeatureAvailability.for(enrollment) } : {})
          }
        } }
      end

      def home
        unless current_user.can_access_cohort?(@cohort)
          render_forbidden("Cannot access this cohort")
          return
        end

        @cohort.enrollments.find_by(user: current_user)&.mark_joined! if current_school_role == "student" && !maintenance_read_only_request?
        render json: { home: CohortHomeProjection.new(cohort: @cohort, viewer: current_user, context: current_school_context).call }
      end

      # GET /api/v1/cohorts/:id
      def show
        if current_school_observer?
          modules = @cohort.teaching_modules(context: current_school_context).order(:position)
          outline = modules.map do |mod|
            lessons = current_school_context.scope(mod.lessons).where(curriculum_id: @cohort.curriculum_id).order(:position)
            { id: mod.id, name: mod.name, lessons: lessons.select(:id, :title).map { |lesson| { id: lesson.id, title: lesson.title } } }
          end
          return render json: { cohort: observer_cohort_json(@cohort).merge(modules: outline) }
        end

        render json: { cohort: cohort_detail_json }
      end

      # GET /api/v1/cohorts/:id/github_access
      def github_access
        require_deployment_github!
        students = @cohort.roster(context: current_school_context).includes(:user).map(&:user)
        result = GithubOrganizationAccessService.new(
          organization: @cohort.github_organization_name,
          token: ENV["GITHUB_ORGANIZATION_ADMIN_TOKEN"]
        ).status_for(students)
        render json: { organization: @cohort.github_organization_name, checked_at: Time.current.iso8601, statuses: result }
      rescue GithubOrganizationAccessService::Unavailable => e
        Rails.logger.warn("[GithubAccess] cohort_id=#{@cohort.id} unavailable: #{e.message}")
        render json: { error: "GitHub organization status is unavailable" }, status: :bad_gateway
      end

      # GET /api/v1/cohorts/:id/github_sync_health
      def github_sync_health
        require_deployment_github!
        render json: CohortGithubSyncHealth.new(@cohort, context: current_school_context).call
      end

      # GET /api/v1/cohorts/:id/student_view
      def student_view
        render json: {
          student_view: cohort_student_view_json(@cohort)
        }
      end

      def setup_readiness
        candidate = @cohort
        candidate.assign_attributes(authorized_cohort_params)
        candidate.valid?
        available = candidate.checkout_provider_available?(current_school_context)
        review_work_block = %w[project check_card].include?(candidate[:review_offer]) ? candidate.course_review_work_block(context: current_school_context) : nil
        render json: {
          readiness: candidate.setup_readiness(context: current_school_context),
          **(%w[project check_card].include?(candidate[:review_offer]) ? {
            course_review_work_marked: review_work_block.present?,
            course_review_work_block: review_work_block && CourseReviewWorkMark::Conflict.block_payload(review_work_block)
          } : {}),
          school_checkout: {
            enabled: available && CourseCheckout.enabled?,
            stripe_configured: available && ENV["STRIPE_RESTRICTED_KEY"].present?,
            webhook_configured: available && CourseCheckout.webhook_ready?
          },
          errors: candidate.errors.full_messages
        }
      end

      def verify_offering_price
        require_school_provider_binding! unless @cohort.checkout_provider_available?(current_school_context)
        render json: { offering_price_verified: CourseCheckout.verify_offering_price!(@cohort, actor: current_user) }
      rescue CourseCheckout::PriceChanged => error
        render json: { error: error.message }, status: :conflict
      rescue CourseCheckout::SetupFailure => error
        render json: { error: error.message }, status: :unprocessable_entity
      end

      # POST /api/v1/cohorts
      def create
        cohort = cohort_scope.new(authorized_cohort_params.merge(params.permit(:review_response_time, :review_offer)))
        assign_next_step(cohort)
        if ActiveModel::Type::Boolean.new.cast(cohort_params[:public_checkout_enabled]) && !cohort.setup_readiness(context: current_school_context).values.all?
          return render json: { errors: cohort.setup_readiness(context: current_school_context).filter_map { |key, ready| "Needed: #{key.to_s.humanize}" unless ready } }, status: :unprocessable_entity
        end
        saved = with_school_admin_write do
          next false unless cohort.save

          if current_school_context && !AppReviewIsolation.cohort?(cohort)
            Workspace.find_or_create_for_cohort!(cohort, context: current_school_context)
          end
          true
        end
        if saved
          # Every new cohort starts with its curriculum's template files.
          CohortFileImport.seed_new_cohort(cohort, actor: current_user, context: current_school_context)
          render json: { cohort: cohort_json(cohort) }, status: :created
        else
          render json: { errors: cohort.errors.full_messages }, status: :unprocessable_entity
        end
      rescue ArgumentError => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      # PATCH /api/v1/cohorts/:id
      def update
        extra_recipient_ids = []
        attempts = 0
        # The curriculum this request's form was built for. A retry after a
        # missing recipient lock reloads the cohort but keeps this baseline, so
        # a copy that moved it in between still refuses with content_moved.
        baseline_curriculum_id = @cohort.curriculum_id
        begin
          attempts += 1
          with_school_admin_write(legacy_transaction: true) do
            lock_cohort_for_update!(extra_recipient_ids:, baseline_curriculum_id:)
            @cohort.assign_attributes(authorized_cohort_params)
            sales = CourseSales.new(@cohort)
            sales.close_when_no_longer_for_sale!
            if params.key?(:test_student_email) || params.key?(:sales_revision)
              require_school_provider_binding! unless @cohort.checkout_provider_available?(current_school_context)
              sales.assign!(params, students: checkout_students)
            end
            assign_next_step(@cohort)
            @cohort.edited_by = current_user
            # null (or an empty list) turns learner-chosen pace off.
            @cohort.learner_pace_weeks = nil if params.key?(:learner_pace_weeks) && params[:learner_pace_weeks].blank?
            sales.check_stale_close!
            sales_changed = @cohort.will_save_change_to_public_checkout_enabled? || @cohort.will_save_change_to_checkout_test_student_id?
            if sales_changed && @cohort.public_checkout_enabled?
              missing = @cohort.setup_readiness(context: current_school_context).filter_map { |key, ready| "Needed: #{key.to_s.humanize}" unless ready }
              return render json: { errors: missing }, status: :unprocessable_entity if missing.any?

              sales.require_confirmation!(params)
            end
            if @cohort.save
              sales.record!(current_user)
              reconcile_cohort_email_lifecycle!
              render json: { cohort: cohort_detail_json }
            else
              render json: { errors: @cohort.errors.full_messages }, status: :unprocessable_entity
            end
          end
        rescue CohortEmails::ScheduleApprover::MissingRecipientLocks => error
          if attempts < CohortEmails::ScheduleApprover::MAX_LOCK_RETRIES
            extra_recipient_ids |= error.user_ids
            @cohort.reload
            retry
          end

          render json: { error: "Cohort email review changed while updating this cohort. Try again.", code: "draft_changed" }, status: :conflict
        end
      rescue ArgumentError => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      # PATCH /api/v1/cohorts/:id/module_access
      def module_access
        curriculum_module = @cohort.teaching_modules(context: current_school_context).find(module_access_params[:module_id])
        assigned = module_access_params[:assigned]
        lesson_ids = curriculum_module.lessons.map(&:id)
        module_start_date = normalized_module_start_date
        return if performed?
        with_school_admin_write(legacy_transaction: true) do
          # Locks and reloads the cohort, and refuses with content_moved when
          # a cohort copy (CurriculumCopyForCohort) moved it to new module ids
          # while this waited. Determine selection only after taking that
          # lock, so an unlock-only request cannot undo a concurrent removal.
          lock_cohort_for_module_write!(@cohort, curriculum_module)
          enrollments = (current_school_context ? @cohort.roster(context: current_school_context) : @cohort.enrollments).active.order(:id).includes(:module_assignments, :lesson_assignments)
          schedule = @cohort.cohort_module_schedules.find_by(module_id: curriculum_module.id)
          require_owned_teaching_record!(schedule)
          assignments_exist = enrollments.any? do |enrollment|
            enrollment.checked_teaching_assignments(enrollment.module_assignments, context: current_school_context)
              .any? { |assignment| assignment.module_id == curriculum_module.id }
          end
          module_already_assigned = @cohort.content_defaults.dig(curriculum_module.id.to_s, "assigned") || schedule.present? || assignments_exist
          if @cohort.alumni? && assigned == false
            render json: { errors: [ "Alumni cohorts always include every curriculum module" ] }, status: :unprocessable_entity
            return
          end
          if assigned.nil? && !module_already_assigned
            render json: { errors: [ "Module must be assigned before it can be updated" ] }, status: :unprocessable_entity
            return
          end

          defaults = @cohort.content_defaults.deep_dup
          module_defaults = defaults[curriculum_module.id.to_s] ||= { "assigned" => false, "unlocked" => false, "unlock_date_override" => nil }
          module_defaults["assigned"] = assigned.nil? ? module_already_assigned : assigned
          module_defaults["unlocked"] = module_access_params[:unlocked] unless module_access_params[:unlocked].nil?
          # A newly created schedule replaces any migrated default date, even
          # when Add module did not send an explicit date. Individual overrides
          # on existing assignments remain separate.
          module_defaults["unlock_date_override"] = nil if module_start_date || (assigned != false && schedule.nil?)
          @cohort.update!(content_defaults: defaults)

          enrollments.reset.each do |enrollment|
            with_learning_write_guard(enrollment) do
              if assigned == false
                enrollment.teaching_assignment_scope(LessonAssignment, context: current_school_context).where(lesson_id: lesson_ids).destroy_all
                enrollment.teaching_assignment_scope(ModuleAssignment, context: current_school_context).where(module_id: curriculum_module.id).destroy_all
                next
              end

              assignment = enrollment.module_assignments.find_or_initialize_by(module_id: curriculum_module.id)
              require_owned_teaching_record!(assignment)
              if @cohort.alumni?
                assignment.unlocked = true
                assignment.unlock_date_override = nil
              else
                assignment.unlocked = module_access_params[:unlocked] unless module_access_params[:unlocked].nil?
              end
              assignment.save!
            end
          end

          if assigned == false
            @cohort.cohort_module_schedules.where(module_id: curriculum_module.id).destroy_all
          elsif assigned == true || module_already_assigned
            schedule ||= @cohort.cohort_module_schedules.build(module_id: curriculum_module.id)
            schedule.start_date = module_start_date || schedule.start_date ||
              curriculum_module.next_start_date_on_or_after(LearningCalendar.today(school_id: @cohort.school_id))
            schedule.save!
          end

          permitted = module_access_params
          if permitted.key?(:requires_github) || permitted.key?(:repository_name)
            settings = (@cohort.settings || {}).deep_dup
            config = settings["module_github_config"] ||= {}
            mod_config = config[curriculum_module.id.to_s] ||= {}
            mod_config["requires_github"] = ActiveModel::Type::Boolean.new.cast(permitted[:requires_github]) if permitted.key?(:requires_github)
            mod_config["repository_name"] = permitted[:repository_name].to_s.strip if permitted.key?(:repository_name)
            @cohort.update!(settings: settings)
          end
        end

        render json: {
          cohort: cohort_json(load_cohort_for_detail(@cohort.id), include_students: true, include_modules: true)
        }
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: [ e.message ] }, status: :unprocessable_entity
      end

      # PATCH /api/v1/cohorts/:id/announcements
      def announcements
        saved = with_school_admin_write do
          @cohort.with_lock do
            settings = (@cohort.settings || {}).deep_dup
            settings["announcements"] = normalize_announcements(params[:announcements])
            @cohort.update(settings: settings)
          end
        end

        if saved
          render json: {
            cohort: cohort_json(@cohort, include_students: true, include_modules: true)
          }
        else
          render json: { errors: @cohort.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # PATCH /api/v1/cohorts/:id/class_resources
      def class_resources
        saved = with_school_admin_write do
          @cohort.with_lock do
            settings = (@cohort.settings || {}).deep_dup
            settings["class_resources"] = normalize_class_resources(params[:class_resources])
            @cohort.update(settings: settings)
          end
        end

        if saved
          render json: {
            cohort: cohort_json(@cohort, include_students: true, include_modules: true)
          }
        else
          render json: { errors: @cohort.errors.full_messages }, status: :unprocessable_entity
        end
      end

      # DELETE /api/v1/cohorts/:id
      def destroy
        if with_school_admin_write { @cohort.destroy }
          head :no_content
        else
          render json: { errors: @cohort.errors.full_messages }, status: :conflict
        end
      end

      private

      def reconcile_cohort_email_lifecycle!
        return unless current_school_context && CohortEmailAttentionItem.table_exists?

        lifecycle = CohortEmails::CohortLifecycleHandler.new(@cohort, **(@locked_signer_review_recipients || {}))
        if @cohort.saved_change_to_status? && @cohort.archived?
          lifecycle.stop!("cohort_archived")
        elsif @cohort.saved_change_to_course_delivery? && !@cohort.archived?
          lifecycle.review_schedule!
        end
      end

      def staff_cohort_scope
        @staff_cohort_scope ||= StaffCohortScope.new(current_user)
      end

      def authorize_staff_cohort!
        return if can_observe_cohort?(@cohort)
        return if staff_cohort_scope.visible?(@cohort.id)

        render_forbidden("Cannot access this cohort")
      end

      def set_cohort
        @cohort = load_cohort_for_detail(params[:id])
      end

      def load_cohort_for_detail(id)
        cohort_scope.includes(
          :cohort_module_schedules,
          :cohort_module_submission_windows,
          { office_hours: :created_by },
          curriculum: { modules: :lessons }
        ).find(id)
      end

      def set_cohort_with_lessons
        @cohort = cohort_scope.includes(
          :cohort_module_schedules,
          :cohort_module_submission_windows,
          { office_hours: :created_by },
          curriculum: { modules: { lessons: :content_blocks } }
        ).find(params[:id])
      end

      def reject_legacy_settings_write!
        return unless params.key?(:settings)
        settings = params[:settings]
        return if settings.is_a?(ActionController::Parameters) && settings.keys == [ "next_step" ]

        render json: { error: "Raw cohort settings are read-only. Use the recording library or cohort links editor." }, status: :unprocessable_entity
      end

      def assign_next_step(cohort)
        return unless params[:settings]&.key?(:next_step)

        input = params[:settings][:next_step]
        unless input.nil? || input.is_a?(ActionController::Parameters)
          raise ArgumentError, "Next step must be an object"
        end
        next_step = CohortNextStep.normalize(input&.permit(*CohortNextStep::KEYS)&.to_h)
        settings = cohort.settings.to_h.except("next_step")
        settings["next_step"] = next_step if next_step
        cohort.settings = settings
      end

      # Lock order (Curriculum.lock_for_content!, CurriculumCopyForCohort):
      # curricula before the cohort. A save that changes the curriculum, status
      # or checkout makes Cohort#lock_curriculum_for_availability lock the
      # cohort's curricula FOR UPDATE; taking the cohort first would deadlock
      # with "Make a copy for this cohort", which holds the curriculum and waits
      # for the cohort. So those curricula are locked here first, then the
      # cohort FOR NO KEY UPDATE (as the copy does; learner inserts' foreign
      # key checks don't wait for it). A copy that committed after this
      # request loaded the cohort moved it to another curriculum: refuse with
      # content_moved (409) rather than save a form built for the old one.
      def lock_cohort_for_update!(extra_recipient_ids: [], baseline_curriculum_id: @cohort.curriculum_id)
        @locked_signer_review_recipients = nil
        curriculum_ids = []
        if (cohort_params.keys & %w[curriculum_id status public_checkout_enabled course_delivery cohort_type start_date]).any?
          requested = Integer(cohort_params[:curriculum_id].to_s, 10, exception: false)
          curriculum_ids = [ @cohort.curriculum_id, requested ].compact.uniq.sort
          curricula = current_school_context ? current_school_context.scope(Curriculum) : Curriculum.all
          curricula.where(id: curriculum_ids).order(:id).lock.pluck(:id)
        end
        # Archiving stops unsent mail and a course delivery change reviews it:
        # both decide signer-reviewed learners under L4/L5 before the cohort.
        lifecycle_change = cohort_params.key?(:course_delivery) || cohort_params[:status].to_s == "archived"
        if lifecycle_change && current_school_context && CohortEmailRecipientDelivery.table_exists?
          @locked_signer_review_recipients = CohortEmails::CohortLifecycleHandler.lock_signer_review_recipients!(
            school_id: current_school_context.school_id,
            cohort_ids: [ @cohort.id ],
            extra_recipient_ids:
          )
        end
        # Saving a test student takes a key lock on their account. Take it first,
        # in the order a payment confirmation locks the buyer and then the course.
        CourseSales.lock_student!(checkout_students, params[:test_student_email])
        @cohort.lock!("FOR NO KEY UPDATE")
        return if @cohort.curriculum_id == baseline_curriculum_id

        raise Enrollment::StaleLearningWrite.new(Cohort::CONTENT_MOVED_MESSAGE, code: "content_moved")
      end

      def viewer_enrollments
        current_school_context ? current_school_context.enrollments_for(current_user) : current_user.enrollments
      end

      def checkout_students
        return school_users(:student) if current_school_context

        students = LegacyCsgMembership.with_role(User.not_archived, [ :student ])
        return students unless @cohort.school_id

        students.where(id: SchoolMembership.active.student.where(school_id: @cohort.school_id).select(:user_id))
      end

      def authorized_cohort_params
        permitted = cohort_params
        return permitted unless current_school_context

        if permitted[:curriculum_id].present?
          current_school_context.scope(Curriculum).find(permitted[:curriculum_id])
        end
        school_users(:instructor).find(permitted[:support_instructor_id]) if permitted[:support_instructor_id].present?
        permitted
      end

      def cohort_params
        params.permit(:name, :cohort_type, :curriculum_id, :start_date, :end_date,
                       :github_organization_name, :repository_name, :requires_github, :status,
                       :public_outcomes, :public_duration, :public_prerequisites, :public_preview, :public_title, :public_description, :public_image_url, :course_delivery, :public_checkout_enabled, :unlisted, :seat_limit, :stripe_price_id, :support_instructor_id, :public_price_cents,
                       :self_paced_access_months, :self_paced_support_weeks, :purchase_terms_text, :guided_access_ends_on, :guided_support_ends_on,
                       :guided_access_months, :guided_support_weeks, :review_sla_business_days, learner_pace_weeks: [])
      end

      def module_access_params
        params.permit(:module_id, :assigned, :unlocked, :module_start_date, :unlock_date_override, :requires_github, :repository_name)
      end

      def normalized_module_start_date
        raw = if params.key?(:module_start_date)
          params[:module_start_date]
        elsif params.key?(:unlock_date_override)
          params[:unlock_date_override]
        end

        return nil if raw.blank?

        Date.iso8601(raw.to_s)
      rescue ArgumentError
        render json: { errors: [ "Module start date is invalid" ] }, status: :unprocessable_entity
        nil
      end

      def param_to_hash(param)
        if param.is_a?(ActionController::Parameters)
          param.permit(:title, :body, :pinned, :published_at, :url, :date,
                       :description, :category).to_h.symbolize_keys
        elsif param.is_a?(Hash)
          param.symbolize_keys
        end
      end

      def normalize_announcements(raw_announcements)
        Array(raw_announcements).filter_map do |announcement|
          item = param_to_hash(announcement)
          next if item.nil?

          item = item.slice(:title, :body, :pinned, :published_at)
          next if item[:title].blank? && item[:body].blank?

          {
            title: item[:title].to_s.strip,
            body: item[:body].to_s.strip,
            pinned: ActiveModel::Type::Boolean.new.cast(item[:pinned]),
            published_at: item[:published_at].presence || Time.current.iso8601
          }
        end
      end

      def normalize_class_resources(raw_resources)
        Array(raw_resources).filter_map do |resource|
          item = param_to_hash(resource)
          next if item.nil?

          item = item.slice(:title, :url, :category, :description)
          next if item[:title].blank? && item[:url].blank?

          {
            title: item[:title].to_s.strip,
            url: item[:url].to_s.strip,
            category: item[:category].to_s.strip.presence || "general",
            description: item[:description].to_s.strip.presence
          }
        end
      end

      def cohort_student_view_json(cohort)
        today = LearningCalendar.today(school_id: cohort.school_id)
        modules = cohort.teaching_modules(context: current_school_context).sort_by(&:position)
        schedule_index = cohort.teaching_schedules(context: current_school_context).index_by(&:module_id)
        active_enrollments = (current_school_context ? cohort.roster(context: current_school_context) : cohort.enrollments).active.includes(module_assignments: :curriculum_module).to_a
        assignment_index = active_enrollments.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |enrollment, hash|
          enrollment.checked_teaching_assignments(enrollment.module_assignments, context: current_school_context)
            .each { |assignment| hash[assignment.module_id] << assignment }
        end
        github_config = (cohort.settings || {}).dig("module_github_config") || {}
        release_dates = CohortLearningDateLookup.releases_for_cohort(cohort)
        closes = CohortLearningDateLookup.closes_for_cohort(cohort)
        module_data = modules.map do |mod|
          cohort_student_view_module_json(cohort, mod, schedule_index[mod.id], assignment_index[mod.id], github_config[mod.id.to_s] || {}, on: today, release_dates: release_dates, closes: closes)
        end

        visible_lessons = module_data.sum { |mod| mod[:visible_lessons_count] }
        total_lessons = module_data.sum { |mod| mod[:lessons_count] }
        available_modules = module_data.count { |mod| mod[:available] }
        announcements = cohort_student_view_announcements(cohort)
        resources = cohort_student_view_resources(cohort)
        office_hours = OfficeHourSerializer.upcoming(OfficeHourSerializer.active_for(cohort), limit: 3)
        dashboard = cohort_student_dashboard_preview_json(cohort, module_data, announcements, resources, office_hours)

        {
          cohort: {
            id: cohort.id,
            name: cohort.name,
            cohort_type: cohort.cohort_type,
            status: cohort.effective_status,
            start_date: cohort.start_date,
            end_date: cohort.end_date,
            features: FeatureSwitches.for_client(FeatureSwitches.for(cohort: cohort)),
            curriculum_name: CurriculumName.in_cohort(cohort),
            active_count: active_enrollments.size
          },
          read_only: true,
          generated_at: Time.current.iso8601,
          summary: {
            assigned_modules: module_data.count { |mod| mod[:assigned] },
            available_modules: available_modules,
            locked_modules: module_data.count { |mod| mod[:assigned] && !mod[:available] },
            total_lessons: total_lessons,
            visible_lessons: visible_lessons,
            locked_lessons: total_lessons - visible_lessons
          },
          modules: module_data,
          dashboard: dashboard,
          weekly_plan: cohort.alumni? ? cohort_student_library_plan_preview_json(cohort, module_data) : nil,
          announcements: announcements,
          resources: resources,
          office_hours: office_hours,
          recordings: {
            uploaded_count: cohort.recordings.where(source_kind: "uploaded").count,
            hosted_count: cohort.recordings.where.not(source_kind: "uploaded").count,
            legacy_count: unmigrated_legacy_recordings(cohort).size,
            items: cohort_student_view_recordings(cohort)
          }
        }
      end

      def cohort_student_library_plan_preview_json(cohort, module_data)
        {
          enrolled: true,
          mode: "library",
          cohort: { id: cohort.id, name: cohort.name },
          timezone: LearningCalendar.time_zone(school_id: cohort.school_id),
          generated_at: Time.current.iso8601,
          library_summary: {
            module_count: module_data.size,
            lesson_count: module_data.sum { |mod| mod[:lessons_count] },
            recording_count: cohort.teaching_modules(context: current_school_context).sum do |mod|
              cohort.published_teaching_lessons(mod, context: current_school_context).count do |lesson|
                lesson.teaching_content_blocks.any? { |block| block.video? || block.recording? }
              end
            end
          },
          events: [],
          recording_catch_up: []
        }
      end

      def cohort_student_dashboard_preview_json(cohort, module_data, announcements, resources, office_hours)
        dashboard_modules = module_data.select { |mod| mod[:assigned] }.map do |mod|
          total_blocks = mod[:lessons].sum { |lesson| lesson[:completion_blocks_count] }
          {
            id: mod[:id],
            name: mod[:name],
            module_type: mod[:module_type],
            position: mod[:position],
            total_blocks: total_blocks,
            completed_blocks: 0,
            progress_percentage: 0,
            assigned: mod[:assigned],
            unlocked: mod[:available],
            available: mod[:available],
            unlock_date: mod[:module_start_date],
            lessons: mod[:lessons].map { |lesson|
              {
                id: lesson[:id],
                title: lesson[:title],
                lesson_type: lesson[:lesson_type],
                release_day: lesson[:release_day],
                required: lesson[:required],
                available: lesson[:available],
                unlock_date: lesson[:unlock_date],
                total_blocks: lesson[:completion_blocks_count],
                completed_blocks: 0,
                completed: false,
                submission_window: lesson[:submission_window]
              }
            }
          }
        end
        total_blocks = dashboard_modules.sum { |mod| mod[:total_blocks] }
        continue_lesson = dashboard_modules.flat_map { |mod| mod[:lessons] }.find { |lesson| lesson[:available] }

        {
          **(cohort[:review_offer] ? cohort.learner_review : {}),
          enrolled: true,
          user: { id: 0, full_name: "Student Preview", role: "student" },
          cohort: {
            id: cohort.id,
            name: cohort.name,
            start_date: cohort.start_date,
            status: cohort.effective_status,
            announcements: announcements,
            unread_notifications_count: announcements.size
          },
          overall_progress: { completed: 0, total: total_blocks, percentage: 0 },
          modules: dashboard_modules,
          continue_lesson: continue_lesson && { id: continue_lesson[:id], title: continue_lesson[:title] },
          action_items: [],
          resources: resources,
          office_hours: office_hours
        }
      end

      def cohort_student_view_module_json(cohort, mod, schedule, assignments, module_github_config, on:, release_dates:, closes:)
        assigned = cohort.alumni? || schedule.present? || assignments.any?
        start_date = cohort_student_view_module_start_date(cohort, mod, schedule, assignments, assigned)
        lessons = cohort.published_teaching_lessons(mod, context: current_school_context).to_a
        # When the preview falls back to a learner's fixed module start, keep
        # its existing calendar offsets. An authored cohort schedule takes precedence.
        use_published_dates = schedule.present? || assignments.none? { |assignment| assignment.unlock_date_override.present? && assignment.unlock_date_override == start_date }
        requires_github = module_github_config["requires_github"] || false
        lesson_data = lessons.map do |lesson|
          unlock_date = CohortLearningDateLookup.release_date(cohort, lesson, dates: release_dates) if use_published_dates
          unlock_date ||= start_date + mod.calendar_offset_for(lesson.release_day) if start_date
          cohort_student_view_lesson_json(cohort, lesson, unlock_date, assigned, requires_github, on: on, closes: closes)
        end
        preview_start_date = lesson_data.filter_map { |lesson| lesson[:unlock_date] }.min || start_date
        module_available = if lessons.empty?
          assigned && cohort_student_view_module_available?(cohort, assignments, preview_start_date, on: on)
        else
          lesson_data.any? { |lesson| lesson[:available] }
        end

        {
          id: mod.id,
          name: mod.name,
          module_type: mod.module_type,
          position: mod.position,
          assigned: assigned,
          available: module_available,
          module_start_date: preview_start_date,
          repository_name: module_github_config["repository_name"].presence || cohort.repository_name,
          requires_github: requires_github,
          lessons_count: lesson_data.size,
          visible_lessons_count: lesson_data.count { |lesson| lesson[:available] },
          locked_lessons_count: lesson_data.count { |lesson| !lesson[:available] },
          lessons: lesson_data
        }
      end

      def cohort_student_view_module_start_date(cohort, mod, schedule, assignments, assigned)
        return cohort.start_date.to_date if cohort.alumni?
        return schedule.start_date if schedule.present?

        assignment_start_date = assignments.filter_map { |assignment| assignment.effective_start_date(cohort) }.min
        return assignment_start_date if assignment_start_date.present?

        assigned ? mod.legacy_start_date_for(cohort) : nil
      end

      def cohort_student_view_module_available?(cohort, assignments, start_date, on:)
        return true if cohort.alumni?
        return false unless start_date.present?
        return true if assignments.any?(&:unlocked?)

        on >= start_date
      end

      def cohort_student_view_lesson_json(cohort, lesson, unlock_date, assigned, requires_github, on:, closes:)
        available = cohort.alumni? || (assigned && unlock_date.present? && on >= unlock_date)

        {
          id: lesson.id,
          title: lesson.title,
          lesson_type: lesson.lesson_type,
          position: lesson.position,
          release_day: lesson.release_day,
          required: lesson.required,
          unlock_date: unlock_date,
          available: available,
          content_blocks_count: lesson.teaching_content_blocks.size,
          completion_blocks_count: lesson.completion_block_ids.size,
          requires_submission: lesson.effective_requires_submission(requires_github: requires_github, feature_cohort: cohort),
          submission_type: lesson.effective_submission_type(requires_github: requires_github, feature_cohort: cohort),
          submission_window: SubmissionWindowStatus.for_lesson(cohort: cohort, lesson: lesson, closes: closes)
        }
      end

      def cohort_student_view_announcements(cohort)
        announcements = current_school_context ? current_school_context.scope(Announcement) : Announcement.legacy_csg
        announcements.visible_now.includes(:author, :cohort)
                    .where(
                      "audience = :global OR (audience = :cohort AND cohort_id = :cohort_id)",
                      global: Announcement.audiences[:global],
                      cohort: Announcement.audiences[:cohort],
                      cohort_id: cohort.id
                    )
                    .ordered
                    .limit(10)
                    .map do |announcement|
          cohort_student_view_announcement_json(announcement)
        end
      end

      def cohort_student_view_announcement_json(announcement)
          {
            id: announcement.id,
            title: announcement.title,
            body: announcement.body,
            pinned: announcement.pinned,
            audience: announcement.audience,
            status: announcement.status,
            cohort_id: announcement.cohort_id,
            cohort_name: announcement.cohort&.name,
            published_at: announcement.published_at,
            author: announcement.author && {
              id: announcement.author.id,
              full_name: announcement.author.full_name,
              email: announcement.author.email
            }
          }
      end

      def cohort_student_view_resources(cohort)
        Array((cohort.settings || {})["class_resources"]).map.with_index do |resource, index|
          {
            id: index + 1,
            title: resource["title"],
            url: resource["url"],
            category: resource["category"] || "general",
            description: resource["description"]
          }
        end
      end

      def module_submission_windows_json(cohort, mod, module_start_date)
        (1..mod.week_count).map do |week_number|
          SubmissionWindowStatus.for_week(
            cohort: cohort,
            curriculum_module: mod,
            week_number: week_number,
            module_start_date: module_start_date,
            school_context: current_school_context,
            authored: true
          )
        end
      end

      def cohort_student_view_recordings(cohort)
        library = cohort.recordings.student_visible.order(:position, :recorded_date, :created_at).limit(8).map do |recording|
          {
            id: recording.id,
            title: recording.title,
            description: recording.description,
            source: recording.source_kind,
            url: recording.source_url,
            recorded_date: recording.recorded_date,
            duration_display: recording.duration_display
          }
        end
        legacy = unmigrated_legacy_recordings(cohort).first(8).map do |entry|
          recording = entry.fetch(:recording)
          {
            id: "legacy-#{entry.fetch(:index)}",
            title: recording["title"],
            description: recording["description"],
            source: Recording.source_kind_for(recording["url"]),
            url: recording["url"],
            date: recording["date"]
          }
        end

        (library + legacy).first(8)
      end

      def unmigrated_legacy_recordings(cohort)
        migrated_keys = cohort.recordings.where.not(legacy_key: nil).pluck(:legacy_key).to_set
        Array((cohort.settings || {})["recordings"]).map.with_index.filter_map do |recording, index|
          next if migrated_keys.include?("settings-#{index + 1}")

          { recording: recording, index: index }
        end
      end

      def public_cohort_settings(cohort)
        return cohort.settings unless cohort.settings.is_a?(Hash)

        settings = cohort.settings.except(*AttendanceSettings::COHORT_KEYS)
        if settings["features"].is_a?(Hash) && settings["features"].key?("attendance")
          remaining = settings["features"].except("attendance")
          remaining.empty? ? settings.delete("features") : settings["features"] = remaining
        end
        settings
      end

      def observer_cohort_json(cohort)
        roster = cohort.roster(context: current_school_context)
        {
          id: cohort.id, name: cohort.name, status: cohort.effective_status, start_date: cohort.start_date,
          end_date: cohort.end_date, curriculum_name: CurriculumName.in_cohort(cohort),
          enrolled_count: roster.count, active_count: roster.active.count,
          grade_progress_csv_available: observer_grade_csv_enabled?(cohort),
          **(FeatureSwitches.enabled?(:attendance, cohort: cohort, school: scoped_school_features) ? { attendance_available: true } : {})
        }
      end

      def cohort_detail_json
        cohort_json(@cohort, include_students: true, include_modules: true).merge(
          grade_progress_csv_available: current_user.can_teach_cohort?(@cohort) &&
            FeatureSwitches.enabled?(:grade_progress_csv, cohort: @cohort)
        ).tap do |detail|
          if current_school_admin? && @cohort.purchase_terms_required?
            detail[:course_sales] = CourseSales.new(@cohort).details
          end
          if CohortSetupChecklist.available?(@cohort, context: current_school_context, school_features: detail[:features])
            detail[:class_setup_available] = true
          end
          detail[:study_helper_conversations_available] = true if study_helper_conversations_available?(@cohort)
        end
      end

      # The cohort's Hint helper tab: for staff who may read its conversations
      # (ConversationAccess's rule), while the cohort has the helper on or
      # keeps conversations from when it did. The switch itself is server-only.
      def study_helper_conversations_available?(cohort)
        context = current_school_context
        return false unless context && context.staff? && context.for_user?(current_user) && SchoolContext.active_slugs.include?(context.school_slug)
        return false unless current_user.can_teach_cohort?(cohort, context: context)

        FeatureSwitches.enabled?(:ai_study_helper, cohort: cohort) || StudyHelperThread.live.exists?(school_id: context.school_id, cohort_id: cohort.id)
      end

      def school_invite_state(expires_at, delivery_status)
        return "expired" if expires_at && expires_at <= Time.current

        delivery_status
      end

      def cohort_json(cohort, include_students: false, include_modules: false)
        active_office_hours = OfficeHourSerializer.active_for(cohort)
        office_hours_payload = OfficeHourSerializer.collection_json(active_office_hours)
        features = FeatureSwitches.for_client(FeatureSwitches.for(cohort: cohort))
        # Only on the cohort's own page: the list would look it up once per cohort.
        shows_review_work = include_modules && %w[project check_card].include?(cohort[:review_offer])
        review_work_block = shows_review_work ? cohort.course_review_work_block(context: current_school_context) : nil
        json = {
          id: cohort.id,
          features: features,
          name: cohort.name,
          cohort_type: cohort.cohort_type,
          course_delivery: cohort.course_delivery,
          public_checkout_enabled: cohort.public_checkout_enabled?,
          unlisted: cohort.unlisted?,
          **cohort.seat_capacity(include_breakdown: current_school_admin?, context: current_school_context),
          **(cohort[:review_offer] ? cohort.course_review : {}),
          **(shows_review_work ? {
            course_review_work_marked: review_work_block.present?,
            course_review_work_block: review_work_block && CourseReviewWorkMark::Conflict.block_payload(review_work_block)
          } : {}),
          offering_readiness: cohort.offering_readiness(context: current_school_context),
          offering_price_verified: cohort.offering_price_verification,
          instructor_assigned: current_school_context ? cohort.current_instructor_assignments(context: current_school_context).exists? : cohort.instructors.not_archived.exists?,
          public_slug: cohort.public_slug,
          public_outcomes: cohort.public_outcomes,
          public_duration: cohort.public_duration,
          public_prerequisites: cohort.public_prerequisites,
          public_preview: cohort.public_preview,
          public_title: cohort.public_title,
          public_description: cohort.public_description,
          public_image_url: cohort.public_image_url,
          stripe_price_id: cohort.stripe_price_id,
          public_price_cents: cohort.public_price_cents,
          support_instructor_id: current_school_context && !cohort.valid_support_instructor? ? nil : cohort.support_instructor_id,
          self_paced_access_months: cohort.self_paced_access_months,
          self_paced_support_weeks: cohort.self_paced_support_weeks,
          guided_access_ends_on: cohort.guided_access_ends_on,
          guided_support_ends_on: cohort.guided_support_ends_on,
          learner_pace_weeks: cohort.learner_pace_weeks,
          curriculum_id: cohort.curriculum_id,
          curriculum_name: CurriculumName.in_cohort(cohort),
          start_date: cohort.start_date,
          end_date: cohort.end_date,
          github_organization_name: cohort.github_organization_name,
          repository_name: cohort.repository_name,
          requires_github: cohort.requires_github,
          status: cohort.effective_status,
          settings: public_cohort_settings(cohort),
          enrolled_count: cohort.roster(context: current_school_context).count,
          active_count: cohort.roster(context: current_school_context).active.count,
          announcements: Array((cohort.settings || {})["announcements"]),
          recordings: Array((cohort.settings || {})["recordings"]),
          class_resources: Array((cohort.settings || {})["class_resources"]),
          office_hours: office_hours_payload[:office_hours],
          office_hour_occurrences: office_hours_payload[:upcoming]
        }

        %i[guided_access_months guided_support_weeks review_sla_business_days].each do |attribute|
          value = cohort.public_send(attribute)
          json[attribute] = value if value.present?
        end

        if cohort.purchase_terms_required? || cohort.purchase_terms_text.present?
          json[:purchase_terms_text] = cohort.purchase_terms_text
          json[:purchase_terms_version] = cohort.effective_purchase_terms_version
        end

        if include_students
          json[:recording_library_count] = cohort.recordings.count
          json[:uploaded_recordings_count] = cohort.recordings.where(source_kind: "uploaded").count
        end

        if include_students
          enrollments = cohort.roster(context: current_school_context).includes(:user, module_assignments: :curriculum_module).to_a
          # The one "last active" staff see everywhere (LearnerActivity).
          last_active = LearnerActivity.for_all(enrollments)
          learner_memberships = current_school_context&.memberships&.student&.where(user_id: enrollments.map(&:user_id))&.index_by(&:user_id)
          class_zone = LearningCalendar.time_zone(school_id: cohort.school_id)
          attendance = if features["attendance"] && current_user.can_teach_cohort?(cohort)
            AttendanceCounts.new(cohort, school_setting: current_school_setting).for_enrollments(enrollments.map(&:id))
          else
            {}
          end
          # Study helper readiness needs an active school context, like its endpoints.
          readiness = if current_school_context && !current_school_context.observer? && SchoolContext.active_slugs.include?(current_school_context.school_slug)
            StudyHelperReadiness.index_for(school_id: current_school_context.school_id, user_ids: enrollments.map(&:user_id))
          end
          json[:students] = enrollments.map { |e|
            membership = learner_memberships&.[](e.user_id)
            pending = membership&.pending?
            sent_at = pending ? membership.current_invitation_sent_at : membership&.invitation_sent_at
            expires_at = pending && sent_at ? sent_at + User::INVITE_LINK_LIFETIME : nil
            suppressed = !sent_at && membership&.invitation_suppressed?
            # Installed native clients use "accepted" to hide resend for ready accounts.
            delivery_status = if !pending
              "accepted"
            elsif sent_at
              "sent"
            elsif membership.invitation_attempt_unconfirmed?
              "failed"
            else
              "not_sent"
            end
            zone = SchoolTime.staff_learner_zone(e.user, staff: current_user, school_zone: class_zone) if current_school_staff? && !pending
            {
              **(zone ? { time_zone: zone } : {}),
              **(attendance.dig(e.id, :at_or_over_attendance_threshold) ? { attendance: attendance[e.id] } : {}),
              enrollment_id: e.id,
              user_id: e.user.id,
              full_name: pending ? e.user.email.split("@").first : e.user.full_name,
              email: e.user.email,
              github_username: pending ? nil : e.user.github_username,
              status: e.status,
              enrolled_at: e.enrolled_at,
              invited_at: e.invited_at,
              joined_at: e.joined_at,
              last_sign_in_at: current_school_context ? nil : e.user.last_sign_in_at,
              last_seen_at: current_school_context ? nil : e.user.last_seen_at,
              last_active_at: last_active[e.id],
              **(readiness ? { study_helper_readiness: readiness[e.user_id]&.roster_json } : {}),
              invite_pending: current_school_context ? !!pending : e.user.invite_pending?,
              invite_delivery_status: current_school_context ? delivery_status : e.user.invite_delivery_status,
              invite_state: current_school_context ? school_invite_state(expires_at, delivery_status) : e.user.invite_state,
              invite_sent_at: current_school_context ? sent_at : e.user.invite_sent_at,
              invite_expires_at: current_school_context ? expires_at : e.user.invite_expires_at,
              invite_last_error: current_school_context ? (UserInviteEmailService::SUPPRESSED_MESSAGE if suppressed) : e.user.invite_last_error,
              module_assignments: e.checked_teaching_assignments(e.module_assignments, context: current_school_context).map { |assignment|
                {
                  id: assignment.id,
                  module_id: assignment.module_id,
                  module_name: assignment.curriculum_module.name,
                  unlocked: assignment.unlocked,
                  unlock_date_override: assignment.unlock_date_override
                }
              }
            }
          }
        end

        if include_modules
          learning = CohortLearningProjection.new(cohort: cohort, context: current_school_context).call
          active_enrollments = cohort.roster(context: current_school_context).active.includes(module_assignments: :curriculum_module)
          assignment_index = active_enrollments.each_with_object(Hash.new { |h, k| h[k] = [] }) do |enrollment, hash|
            enrollment.checked_teaching_assignments(enrollment.module_assignments, context: current_school_context)
            .each { |assignment| hash[assignment.module_id] << assignment }
          end
          schedule_index = cohort.teaching_schedules(context: current_school_context).index_by(&:module_id)

          github_config = (cohort.settings || {}).dig("module_github_config") || {}

          json[:modules] = cohort.teaching_modules(context: current_school_context).map do |mod|
            assignments = assignment_index[mod.id]
            mod_gh = github_config[mod.id.to_s] || {}
            module_start_date = schedule_index[mod.id]&.start_date || mod.legacy_start_date_for(cohort)
            {
              id: mod.id,
              name: mod.name,
              module_type: mod.module_type,
              position: mod.position,
              lessons_count: cohort.published_teaching_lessons(mod, context: current_school_context).size,
              assigned_count: assignments.size,
              assigned: cohort.alumni? || cohort.content_defaults.dig(mod.id.to_s, "assigned") == true || assignments.size.positive?,
              default_unlocked: cohort.alumni? || cohort.content_defaults.dig(mod.id.to_s, "unlocked") == true,
              unlocked_count: assignments.count(&:unlocked?),
              accessible_count: assignments.count { |assignment| assignment.accessible?(cohort) },
              module_start_date: module_start_date,
              uses_default_start_date: schedule_index[mod.id].nil?,
              requires_github: mod_gh["requires_github"] || false,
              repository_name: mod_gh["repository_name"].presence || cohort.repository_name,
              week_count: mod.week_count,
              submission_windows: module_submission_windows_json(cohort, mod, module_start_date)
            }.merge(learning.fetch(mod.id))
          end
        end

        json
      end
    end
  end
end
