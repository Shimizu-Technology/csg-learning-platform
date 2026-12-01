class CohortHomeProjection
  def initialize(cohort:, viewer:, context: nil)
    @cohort = cohort
    @viewer = viewer
    @context = context
  end

  def call
    payload = {
      features: FeatureSwitches.for_client(FeatureSwitches.for(cohort: @cohort)),
      cohort: cohort_summary,
      permissions: permissions,
      upcoming_events: staff? || FeatureSwitches.for(cohort: @cohort)["office_hours"] ? OfficeHourSerializer.upcoming(OfficeHourSerializer.active_for(@cohort), limit: 4) : [],
      recent_announcements: recent_announcements
    }

    if staff?
      payload.merge!(staff_summary)
    else
      payload[:own_progress_percentage] = own_progress_percentage
    end

    payload
  end

  private

  def staff?
    @context ? @context.staff? : @viewer.staff?
  end

  def cohort_summary
    {
      id: @cohort.id,
      name: @cohort.name,
      status: @cohort.effective_status,
      cohort_type: @cohort.cohort_type,
      curriculum_name: CurriculumName.in_cohort(@cohort),
      start_date: @cohort.start_date,
      end_date: @cohort.end_date,
      workspace_id: @cohort.school_workspace(context: @context)&.id
    }
  end

  def permissions
    teacher = @viewer.can_teach_cohort?(@cohort, context: @context)
    {
      can_manage_roster: SchoolContext.role_for(@viewer, context: @context) == "admin",
      can_manage_schedule: teacher,
      can_manage_learning_schedule: SchoolContext.role_for(@viewer, context: @context) == "admin",
      can_grade: teacher,
      can_announce: teacher
    }
  end

  def recent_announcements
    return [] unless staff? || FeatureSwitches.for(cohort: @cohort)["announcements"]

    announcements = if @context
      # Scoped announcements await the ownership schema from slice 6.
      scope = @context.scope(Announcement)
      staff? ? scope : scope.visible_now
    else
      Announcement.visible_for(@viewer)
    end
    announcements.where(audience: :cohort, cohort_id: @cohort.id)
      .ordered.limit(3)
      .map { |announcement|
        {
          id: announcement.id,
          title: announcement.title,
          published_at: announcement.published_at,
          pinned: announcement.pinned
        }
      }
  end

  def staff_summary
    enrollments = @cohort.roster(context: @context).includes(:user, :module_assignments).to_a
    active = enrollments.select(&:active?)
    attention = AttentionProjection.new(enrollment_scope: Enrollment.where(id: enrollments.map(&:id)), context: @context).call
    class_zone = LearningCalendar.time_zone(school_id: @cohort.school_id)
    by_id = enrollments.index_by(&:id)
    students = attention[:enrollments].map do |student|
      zone = SchoolTime.staff_learner_zone(by_id.fetch(student[:enrollment_id]).user, staff: @viewer, school_zone: class_zone)
      zone ? student.merge(time_zone: zone) : student
    end
    active_students = students.select { |row| active.any? { |enrollment| enrollment.id == row[:enrollment_id] } }

    {
      attention: attention.except(:enrollments).merge(
        summary: attention[:summary].merge(
          checked_enrollment_count: active_students.size,
          ungraded_count: active_students.sum { |row| row[:ungraded_count] },
          redo_count: active_students.sum { |row| row[:redo_count] }
        )
      ),
      counts: {
        invited: active.count { |enrollment| enrollment.joined_at.nil? },
        joined: active.count { |enrollment| enrollment.joined_at.present? },
        active_students: active.size,
        ungraded: active_students.sum { |student| student[:ungraded_count] },
        redos: active_students.sum { |student| student[:redo_count] },
        open_help: @cohort.help_requests.active_queue.count,
        # Learners in a running cohort with nothing assigned see an empty course.
        without_modules: @cohort.active? ? active_students.count { |row| row[:total_blocks].zero? } : 0
      },
      students: students
    }
  end

  # The learner's own overall progress, as Learn and Today show it (LearnerProgress).
  def own_progress_percentage
    enrollment = @cohort.enrollments.find_by(user_id: @viewer.id)
    return 0 unless enrollment

    LearnerProgress.for_all([ enrollment ]).fetch(enrollment.id).overall[:percentage]
  end
end
