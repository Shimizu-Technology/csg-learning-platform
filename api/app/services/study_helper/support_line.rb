module StudyHelper
  # Which support line the panel shows under a limit or the monthly stop,
  # from the learner's enrollment: support is available (the lesson page's
  # instructor rule names who to ask), support has ended (the date it ended,
  # and no promise of a reply), or help isn't available for another reason
  # (help requests are off, the instructor is blocked, or the course never
  # had instructor support). An available line also says where Ask Leon goes:
  # a help request in the Support queue (guided help) or a course question to
  # the support instructor (self-paced).
  module SupportLine
    AVAILABLE = "available".freeze
    ENDED = "ended".freeze
    UNAVAILABLE = "unavailable".freeze

    HELP_REQUEST = "help_request".freeze
    COURSE_QUESTION = "course_question".freeze
    ROUTES = { "guided_help" => HELP_REQUEST, "course_question" => COURSE_QUESTION }.freeze

    Line = Data.define(:mode, :instructor_first_name, :ended_on, :access_ends_on, :route) do
      def as_json(*)
        {
          mode: mode,
          instructor_first_name: instructor_first_name,
          ended_on: ended_on&.iso8601,
          access_ends_on: access_ends_on&.iso8601,
          route: route
        }
      end
    end

    module_function

    def for(user:, context:, cohort:, now: Time.current)
      enrollment = Enrollment.for_school(context: context).find_by(user_id: user.id, cohort_id: cohort.id)
      return Line.new(mode: UNAVAILABLE, instructor_first_name: nil, ended_on: nil, access_ends_on: nil, route: nil) unless enrollment
      school = School.find(context.school_id)

      # The context's school's switches, never the thread's current school.
      features = FeatureSwitches.for(cohort: cohort, school: FeatureSwitches.for_school_id(context.school_id))
      support_mode = EnrollmentCapabilities.for(enrollment, features: features, context: context)[:support_mode]
      if support_mode != "none"
        instructor = LessonInstructor.for(cohort, context, learner_user_id: user.id)
        return Line.new(mode: AVAILABLE, instructor_first_name: instructor&.first_name.presence, ended_on: nil, access_ends_on: nil, route: ROUTES[support_mode])
      end

      ended_at = enrollment.support_expires_at
      if ended_at && ended_at <= now
        return Line.new(
          mode: ENDED,
          instructor_first_name: nil,
          ended_on: ended_at.in_time_zone(school.time_zone).to_date,
          access_ends_on: enrollment.access_expires_at&.in_time_zone(school.time_zone)&.to_date,
          route: nil
        )
      end

      Line.new(mode: UNAVAILABLE, instructor_first_name: nil, ended_on: nil, access_ends_on: nil, route: nil)
    end
  end
end
