module Api
  module V1
    class DashboardController < ApplicationController
      # Today belongs to the selected school: its cohorts, enrollments,
      # announcements and notifications only.
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      # GET /api/v1/dashboard
      def show
        if current_school_observer?
          cohorts = current_school_context.cohorts
          cohorts = cohorts.where(id: cohorts.find(params[:cohort_id]).id) if params[:cohort_id].present?
          enrollments = Enrollment.roster_for_school(context: current_school_context).where(cohort_id: cohorts.select(:id))
          return render json: { cohort_count: cohorts.count, learner_count: enrollments.distinct.count(:user_id) }
        end

        if params[:cohort_id].present?
          @selected_cohort = school_cohorts.find_by(id: params[:cohort_id])
          unless current_user.can_access_cohort?(@selected_cohort)
            render_forbidden("Cannot access this cohort")
            return
          end
        end

        if current_school_staff?
          render_admin_dashboard
        else
          render_student_dashboard
        end
      end

      def dismiss_start_here
        enrollment = learner_enrollments.with_read_access.find_by!(cohort_id: params.require(:cohort_id))
        enrollment.update!(start_here_dismissed_at: enrollment.start_here_dismissed_at || Time.current)
        render json: { dismissed: true }
      end

      private

      def render_student_dashboard
        enrollment_scope = learner_enrollments.includes(
          :module_assignments,
          :lesson_assignments,
          cohort: [
            :cohort_module_schedules,
            :cohort_module_submission_windows,
            :office_hours,
            :private_meeting_config,
            { curriculum: { modules: { lessons: :content_blocks } } }
          ]
        )
        enrollment_scope = if @selected_cohort
          enrollment_scope.with_read_access.where(cohort_id: @selected_cohort.id)
        else
          enrollment_scope.with_read_access.order(:status)
        end
        enrollment = enrollment_scope.first

        unless enrollment
          render json: { dashboard: { enrolled: false, user: user_summary,
            catalog_enabled: SchoolSetting.catalog_mode_for(current_school_context&.school_id) != "hidden" &&
              CourseCheckout.enabled? &&
              school_cohorts.active(school_id: current_school_context&.school_id)
                .where(course_delivery: Cohort::CHECKOUT_DELIVERIES, public_checkout_enabled: true, unlisted: false).where.not(cohort_type: :alumni).exists?,
            pending_purchases: pending_purchases.map { |purchase|
              default_name = purchase.cohort.guided? ? "Small-class course" : "Self-paced course"
              { id: purchase.id, cohort_id: purchase.cohort_id, course_name: purchase.cohort.public_title.presence || default_name }
            } } }
          return
        end
        if enrollment.active? && !maintenance_read_only_request?
          enrollment.mark_joined!
          enrollment.record_first_course_open!
        end

        cohort = enrollment.cohort
        progress = LearnerProgress.new(enrollment)
        content = progress.content
        assignments_by_module_id = content.module_assignments
        overall = progress.overall
        latest_submissions = progress.latest_submissions.values

        modules_data = content.modules.map do |mod|
          assignment = assignments_by_module_id[mod.id]
          module_progress = progress.module_progress(mod)
          available = module_progress.lessons.any?(&:available)

          {
            id: mod.id,
            name: mod.name,
            module_type: mod.module_type,
            position: mod.position,
            total_blocks: module_progress.total_blocks,
            completed_blocks: module_progress.completed_blocks,
            progress_percentage: module_progress.progress_percentage,
            **progress.module_lesson_counts(mod),
            assigned: assignment.present?,
            unlocked: available,
            available: available,
            unlock_date: assignment&.next_unlock_date(cohort, release_dates: progress.release_dates),
            lessons: module_progress.lessons.map { |entry|
              l = entry.lesson
              {
                id: l.id,
                title: l.title,
                lesson_type: l.lesson_type,
                kind: LessonKind.for(l),
                added_at: l.created_at,
                release_day: l.release_day,
                required: entry.required,
                available: entry.available,
                unlock_date: progress.scheduled_on(l),
                total_blocks: entry.total_blocks,
                completed_blocks: entry.completed_blocks,
                completed: entry.completed,
                learner_status: entry.status,
                review_status: entry.review_status,
                submission_window: entry.submission_window
              }
            }
          }
        end

        # Personal milestones and shared requirements share one next step (LearnerProgress).
        personal_plan = LearningPlanProjection.new(enrollment, progress: progress).call if progress.plan
        next_lesson = progress.next_lesson
        continue_lesson = next_lesson && { id: next_lesson.id, title: next_lesson.title }

        # An older redo must disappear once the student has submitted newer work.
        action_items = progress.redo_submissions.first(5).map { |s|
          lesson = s.content_block.lesson
          submission_window = progress.submission_window(lesson)
          {
            type: "redo",
            submission_id: s.id,
            content_block_id: s.content_block_id,
            submission_type: s.content_block.submission_type_for(enrollment),
            cohort_id: cohort.id,
            lesson_id: lesson.id,
            lesson_title: lesson.title,
            content_block_title: s.content_block.display_title(fallback: "Exercise"),
            feedback: s.feedback,
            submission_window: submission_window,
            submissions_closed: submission_window[:submissions_closed]
          }
        }

        # A Redo on work that is not reviewed is past feedback, so it reads here
        # with the other grades rather than as work to redo.
        historical = progress.historical_redo_submissions.to_set
        recently_graded = latest_submissions
          .select { |submission| submission.grade.present? && (submission.grade != "R" || historical.include?(submission)) }
          .sort_by { |submission| submission.graded_at || Time.zone.at(0) }
          .reverse
          .first(5)
          .map do |submission|
            {
              submission_id: submission.id,
              content_block_id: submission.content_block_id,
              cohort_id: cohort.id,
              lesson_id: submission.content_block.lesson.id,
              lesson_title: submission.content_block.lesson.title,
              content_block_title: submission.content_block.display_title(fallback: "Exercise"),
              grade: submission.grade,
              feedback: submission.feedback,
              graded_at: submission.graded_at
            }
          end

        announcement_scope = Announcement.visible_for(current_user)
          .includes(:cohort, :author)
          .where(audience: :cohort, cohort_id: cohort.id)
          .or(Announcement.visible_for(current_user).includes(:cohort, :author).where(audience: :global))
        unread_projection = AnnouncementUnreadProjection.new(current_user, announcement_scope)
        unread_announcement_ids = unread_projection.unread_ids
        visible_announcements = announcement_scope
          .where(pinned: true)
          .or(announcement_scope.where(id: unread_announcement_ids))
          .ordered
          .limit(5)
          .to_a
        announcement_notifications = learner_notifications
          .where(notifiable_type: "Announcement", notifiable_id: visible_announcements.map(&:id))
          .index_by(&:notifiable_id)

        dashboard = {
          enrolled: true,
          start_here: cohort.self_paced? && enrollment.active? && enrollment.start_here_dismissed_at.nil?,
          review_response_time: cohort.effective_review_response_time,
          enrollment_status: enrollment.status,
          support_instructor_id: EnrollmentCapabilities.for(enrollment, context: current_school_context)[:support_instructor_id] || enrollment.cohort.instructors.not_archived.order(:id).first&.id,
          paused_since: enrollment.pause_date,
          capabilities: EnrollmentCapabilities.for(enrollment, context: current_school_context),
          user: user_summary,
          cohort: {
            features: FeatureSwitches.for_client(FeatureSwitches.for(cohort: cohort)),
            id: cohort.id,
            name: cohort.name,
            cohort_type: cohort.cohort_type,
            start_date: cohort.start_date,
            status: cohort.effective_status,
            requires_github: cohort.requires_github && FeatureSwitches.for(cohort: cohort)["github_sync"],
            announcements: (FeatureSwitches.for(cohort: cohort)["announcements"] ? visible_announcements : []).map { |announcement| dashboard_announcement_json(announcement, announcement_notifications[announcement.id]) },
            unread_notifications_count: unread_projection.count
          },
          course_access: {
            course_delivery: cohort.course_delivery,
            access_expires_at: enrollment.access_expires_at,
            support_weeks: enrollment.self_paced_support_weeks || cohort.self_paced_support_weeks,
            support_expires_at: enrollment.support_expires_at
          },
          personal_plan: personal_plan,
          overall_progress: overall,
          modules: modules_data,
          continue_lesson: continue_lesson,
          action_items: action_items,
          recently_graded: recently_graded,
          resources: dashboard_resources_json(cohort, enrollment),
          private_meetings_enabled: PrivateMeetingScheduler.eligible?(enrollment),
          # Sent only when true, so payloads without a booking match earlier releases exactly.
          **(enrollment.private_meeting_bookings.confirmed.where("ends_at > ?", Time.current).exists? ? { has_upcoming_private_meeting: true } : {}),
          office_hours: FeatureSwitches.for(cohort: cohort)["office_hours"] ? OfficeHourSerializer.upcoming(OfficeHourSerializer.active_for(cohort), limit: 3, optional_check_ins: cohort.optional_guided_check_ins?) : []
        }
        # The redesigned Today (W8 PR 8.2) only for a cohort with the new student
        # experience explicitly on; every other cohort's payload is unchanged.
        features = FeatureSwitches.for(cohort: cohort)
        if features["student_experience_v2"] == true
          dashboard[:student_today] = StudentToday.new(enrollment, progress: progress, features: features).call
        else
          dashboard.merge!(CourseCompletion.learner_summary(enrollment, progress: progress, features: features))
        end
        render json: { dashboard: dashboard }
      end

      def dashboard_resources_json(cohort, enrollment)
        cohort.class_resources_for_read(enrollment).map.with_index do |resource, index|
          {
            id: index + 1,
            title: resource["title"],
            url: resource["url"],
            category: resource["category"] || "general",
            description: resource["description"]
          }
        end
      end

      def dashboard_announcement_json(announcement, notification = nil)
        {
          id: announcement.id,
          title: announcement.title,
          body: announcement.body,
          pinned: announcement.pinned,
          published_at: announcement.published_at,
          cohort_id: announcement.cohort_id,
          cohort_name: announcement.cohort&.name,
          read_at: notification&.read_at,
          unread: notification.present? && !notification.read?,
          author: announcement.author && {
            id: announcement.author.id,
            full_name: announcement.author.full_name,
            email: announcement.author.email
          }
        }
      end

      def render_admin_dashboard
        cohorts_scope = current_user.accessible_cohorts.active(school_id: current_school_context&.school_id).includes(:curriculum)
        cohorts_scope = cohorts_scope.where(id: @selected_cohort.id) if @selected_cohort
        cohorts = cohorts_scope.to_a

        attention = AttentionProjection.new(cohort_ids: cohorts.map(&:id), context: current_school_context)
          .call(include_student_pace: params[:include_student_pace] == "true")
        student_paces = attention.delete(:student_paces)
        roster_pace = student_paces ? { student_paces: student_paces } : {}
        today = InstructorToday.new(user: current_user, cohorts: cohorts, attention: attention, scoped: @selected_cohort.present?, admin: current_school_admin?).call
        @school_features = FeatureSwitches.school

        if cohorts.empty?
          render json: { dashboard: { user: user_summary, cohorts: [], today: today, attention: attention.except(:enrollments), **roster_pace } }
          return
        end

        enrolled_counts = Enrollment.joins(:user).merge(User.not_archived).where(cohort_id: cohorts.map(&:id)).group(:cohort_id).count
        cohorts_data = cohorts.map do |cohort|
          build_cohort_dashboard(cohort, attention, enrolled_count: enrolled_counts.fetch(cohort.id, 0))
        end

        # For backward compatibility, also include the first cohort's data
        # at the top level so existing frontend code keeps working
        primary = cohorts_data.first

        render json: {
          dashboard: {
            user: user_summary,
            attention: attention.except(:enrollments),
            today: today,
            cohort: primary[:cohort],
            students: primary[:students],
            ungraded_count: primary[:ungraded_count],
            cohorts: cohorts_data,
            **roster_pace
          }
        }
      end

      def build_cohort_dashboard(cohort, attention, enrolled_count:)
        students = attention[:enrollments].select { |row| row[:cohort_id] == cohort.id }
        ungraded_count = students.sum { |row| row[:ungraded_count] }

        {
          cohort: {
            features: FeatureSwitches.for_client(FeatureSwitches.for(cohort: cohort, school: @school_features)),
            id: cohort.id,
            name: cohort.name,
            start_date: cohort.start_date,
            status: cohort.effective_status,
            enrolled_count: enrolled_count,
            active_count: students.size,
            students_without_modules_count: cohort.active? ? students.count { |row| row[:total_blocks].zero? } : 0
          },
          students: students.sort_by { |s| -s[:progress_percentage] },
          ungraded_count: ungraded_count
        }
      end

      def user_summary
        {
          id: current_user.id,
          full_name: current_user.full_name,
          email: current_user.email,
          role: current_school_role,
          avatar_url: current_user.avatar_url,
          is_admin: current_school_admin?,
          is_staff: current_school_staff?
        }
      end

      # Flag off: the legacy relations, unchanged. Under activation: the
      # selected school's rows only.
      def school_cohorts
        current_school_context ? current_school_context.cohorts : Cohort.all
      end

      def learner_enrollments
        current_school_context ? current_school_context.enrollments_for(current_user) : current_user.enrollments
      end

      def learner_notifications
        current_school_context ? current_school_context.scope(Notification).where(user_id: current_user.id) : current_user.notifications
      end

      # Purchases carry no school yet (Wave 2 slice 9); their cohort does.
      def pending_purchases
        purchases = current_user.course_purchases.where(status: "pending").includes(:cohort)
        current_school_context ? purchases.where(cohort_id: school_cohorts.select(:id)) : purchases
      end
    end
  end
end
