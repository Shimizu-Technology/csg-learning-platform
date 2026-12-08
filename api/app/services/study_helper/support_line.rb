module StudyHelper
  # Which support line the panel shows under a limit or the monthly stop,
  # from the learner's enrollment: support is available (the lesson page's
  # instructor rule names who to ask), support has ended (the date it ended,
  # and no promise of a reply), or help isn't available for another reason
  # (help requests are off, the instructor is blocked, or the course never
  # had instructor support).
  module SupportLine
    AVAILABLE = "available".freeze
    ENDED = "ended".freeze
    UNAVAILABLE = "unavailable".freeze

    Line = Data.define(:mode, :instructor_first_name, :ended_on) do
      def as_json(*) = { mode: mode, instructor_first_name: instructor_first_name, ended_on: ended_on&.iso8601 }
    end

    module_function

    def for(user:, context:, cohort:, now: Time.current)
      enrollment = Enrollment.for_school(context: context).find_by(user_id: user.id, cohort_id: cohort.id)
      return Line.new(mode: UNAVAILABLE, instructor_first_name: nil, ended_on: nil) unless enrollment
      school = School.find(context.school_id)

      # The context's school's switches, never the thread's current school.
      features = FeatureSwitches.for(cohort: cohort, school: FeatureSwitches.for_school_id(context.school_id))
      if EnrollmentCapabilities.for(enrollment, features: features, context: context)[:support_mode] != "none"
        instructor = LessonInstructor.for(cohort, context, learner_user_id: user.id)
        return Line.new(mode: AVAILABLE, instructor_first_name: instructor&.first_name.presence, ended_on: nil)
      end

      ended_at = enrollment.support_expires_at
      if ended_at && ended_at <= now
        return Line.new(mode: ENDED, instructor_first_name: nil, ended_on: ended_at.in_time_zone(school.time_zone).to_date)
      end

      Line.new(mode: UNAVAILABLE, instructor_first_name: nil, ended_on: nil)
    end
  end
end
