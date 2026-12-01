module Api
  module V1
    # GET /api/v1/team_members/:id: one staff person's record page (L-3.6), for admins.
    # Students are not team members, so their ids answer 404, the same as a missing id.
    class TeamMembersController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      def show
        context = current_school_context
        if context
          member = SchoolDirectory.new(context).people(roles: %w[instructor admin], states: [ "active" ]).find(params[:id])
          assignment_scope = context.assignments_for(member)
        else
          people = LegacyCsgMembership.csg_people(User.all)
          member = LegacyCsgMembership.with_role(people, %i[instructor admin]).includes(:csg_membership).find(params[:id])
          assignment_scope = member.cohort_instructor_assignments.where(cohort_id: Cohort.legacy_csg.select(:id))
        end
        assignments = assignment_scope.includes(:cohort, :edit_granted_by)
          .sort_by { |assignment| [ cohort_rank(assignment.cohort), -assignment.cohort.start_date.jd, assignment.cohort_id ] }

        cohort_ids = assignments.map(&:cohort_id)
        @waiting = cohort_ids.empty? ? {} : Submission.joins(:enrollment).where(enrollments: { cohort_id: cohort_ids })
          .latest_attempts.where(grade: nil).group("enrollments.cohort_id").count
        @open_help = cohort_ids.empty? ? {} : HelpRequest.active_queue.where(cohort_id: cohort_ids).group(:cohort_id).count

        render json: {
          team_member: {
            id: member.id,
            email: member.email,
            first_name: member.first_name,
            last_name: member.last_name,
            full_name: member.full_name,
            role: context ? member.school_role : LegacyCsgMembership.role_for(member),
            avatar_url: member.avatar_url,
            github_username: member.github_username,
            last_sign_in_at: context ? nil : member.last_sign_in_at,
            archived_at: member.archived_at,
            invite_pending: context ? false : member.invite_pending?,
            created_at: member.created_at,
            is_self: member.id == current_user.id,
            # Read-only here; editing access is changed on the cohort's Teaching team tab.
            teaching: assignments.map { |assignment| teaching_json(assignment) },
            message_cohort_id: message_cohort_id(member, assignments),
            workload: workload_json(member),
            # Reports by and about them and blocks they made or received (L-3.2), as counts; Safety lists them.
            safety: context ? nil : PersonSafety.for(viewer: current_user, user_id: member.id)
          }.merge(context ? { sign_in_visible: false } : {})
        }
      end

      private

      # Running cohorts first, then upcoming, then finished.
      def cohort_rank(cohort)
        { "active" => 0, "upcoming" => 1, "completed" => 2, "archived" => 3 }.fetch(cohort.status, 4)
      end

      def teaching_json(assignment)
        cohort = assignment.cohort
        grantor = assignment.edit_granted_by
        grantor = nil if grantor && current_school_context && !current_school_context.memberships.active.exists?(user_id: grantor.id)
        {
          cohort: { id: cohort.id, name: cohort.name, status: cohort.status, course_delivery: cohort.course_delivery, start_date: cohort.start_date },
          assigned_at: assignment.created_at,
          can_edit_lessons: assignment.can_edit_lessons,
          # Grading load (latest attempts without a grade, as Grading counts them) and open help.
          waiting_review: @waiting.fetch(cohort.id, 0),
          open_help: @open_help.fetch(cohort.id, 0),
          edit_granted_at: assignment.edit_granted_at,
          edit_granted_by: grantor && { id: grantor.id, full_name: grantor.full_name }
        }
      end

      FOLLOW_UP_LIMIT = 10

      # What this person owns (L-3.2): active follow-up plans, soonest
      # follow-up first, and help requests they have picked up and not closed.
      def workload_json(member)
        plans = Intervention.active.where(owner_id: member.id)
        help = HelpRequest.active_queue.where(owner_id: member.id)
        if (context = current_school_context)
          cohort_ids = context.cohorts.select(:id)
          student_ids = context.memberships.active.select(:user_id)
          plans = plans.where(enrollment_id: Enrollment.where(cohort_id: cohort_ids, user_id: student_ids).select(:id))
          help = help.where(cohort_id: cohort_ids)
        end
        {
          follow_ups_count: plans.count,
          follow_ups: plans.includes(enrollment: [ :user, :cohort ])
            .order(Arel.sql("interventions.next_follow_up_at ASC NULLS LAST"), :id).limit(FOLLOW_UP_LIMIT).map do |plan|
              enrollment = plan.enrollment
              { id: plan.id, status: plan.status, severity: plan.severity, next_follow_up_at: plan.next_follow_up_at&.iso8601,
                student: { id: enrollment.user.id, name: enrollment.user.full_name },
                cohort: { id: enrollment.cohort.id, name: enrollment.cohort.name } }
            end,
          owned_help_count: help.count
        }
      end

      # A cohort whose class workspace lets the viewer message this person, by
      # the messaging rules in Workspace#available_users_scope: an instructor is
      # reachable in the live cohorts they teach, an admin in any live cohort.
      # Self-paced cohorts only reach their support instructor, so they are
      # skipped. Nil when there is none (or it's the viewer's own page); the
      # page then explains why there is no Message button.
      def message_cohort_id(member, assignments)
        return nil if member.id == current_user.id || member.archived?

        context = current_school_context
        return nil if context && !Workspace.column_names.include?("school_id")

        if (context ? member.school_role : LegacyCsgMembership.role_for(member)) == "admin"
          live_cohorts(context ? context.cohorts : Cohort.legacy_csg).order(start_date: :desc, id: :desc).pick(:id)
        else
          live = assignments.map(&:cohort).select { |cohort| %w[active upcoming].include?(cohort.status) && !cohort.self_paced? }
          live_cohorts(Cohort.where(id: live.map(&:id))).order(start_date: :desc, id: :desc).pick(:id)
        end
      end

      def live_cohorts(scope)
        workspaces = current_school_context ? current_school_context.scope(Workspace) : Workspace.legacy_csg
        scope.where(status: %i[active upcoming]).where.not(course_delivery: "self_paced")
          .where.not(id: workspaces.archived.where.not(cohort_id: nil).select(:cohort_id))
      end
    end
  end
end
