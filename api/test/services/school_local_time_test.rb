require "test_helper"

class SchoolLocalTimeTest < ActiveSupport::TestCase
  setup do
    @active_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize-time-test"
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
    @chicago = School.create!(name: "Actualize Time Test", slug: "actualize-time-test", time_zone: "America/Chicago")
  end

  teardown { ENV["ACTIVE_SCHOOL_SLUGS"] = @active_slugs }

  test "school-local cutoffs and digest release times use the offset of the calendar date" do
    [
      [ Date.new(2027, 3, 14), Time.utc(2027, 3, 15, 4, 59, 59), Time.utc(2027, 3, 14, 12) ],
      [ Date.new(2027, 11, 7), Time.utc(2027, 11, 8, 5, 59, 59), Time.utc(2027, 11, 7, 13) ]
    ].each do |date, chicago_close, chicago_send|
      [
        [ @chicago, chicago_close, chicago_send ],
        [ @csg, Time.utc(date.year, date.month, date.day, 13, 59, 59), Time.utc(date.year, date.month, date.day, 21) - 1.day ]
      ].each do |school, expected_close, expected_send|
        cohort = Cohort.new(school_id: school.id, course_delivery: "guided", learner_pace_weeks: [ 3 ])
        enrollment = Enrollment.new(cohort: cohort)
        enrollment.build_learning_plan(active: true, source: "learner_pace", target_date: date)
        project = Lesson.new(id: 1, lesson_type: :project)
        window = SubmissionWindowContext.new(enrollment, final_lesson: project, school: { "learning_plans" => true })
        assert_equal expected_close, window.close_at(project).change(usec: 0).utc
        assert_equal date, LearningCalendar.today(at: expected_send, school_id: school.id)
        context = SchoolContext.new(user_id: nil, school_id: school.id, school_slug: school.slug, membership_id: nil, state: "active", role: "admin")
        preview = CohortReleaseCommunications.new(cohort: cohort, context: context, now: expected_send - 1.minute)
        assert_equal expected_send, preview.send(:scheduled_time_on, date).utc
      end
    end
  end

  test "weekly live class stays at 4 pm Chicago and shifts a full hour for Guam viewers" do
    zone = Time.find_zone!(LearningCalendar.time_zone(school_id: @chicago.id))
    guam = LearningCalendar.time_zone(school_id: @csg.id)
    [
      [ 3, 7, [ 8, 7 ] ],
      [ 10, 31, [ 7, 8 ] ]
    ].each do |month, day, guam_hours|
      first = zone.local(2027, month, day, 16)
      session = OfficeHour.new(event_kind: :live_class, recurrence: :weekly, timezone: zone.tzinfo.name,
        starts_at: first, ends_at: first + 1.hour, active: true)
      starts = session.upcoming_occurrences(limit: 2, from: first).pluck(:starts_at)

      assert_equal [ 16, 16 ], starts.map { |start| start.in_time_zone(zone).hour }
      assert_equal guam_hours, starts.map { |start| start.in_time_zone(guam).hour }
    end
  end
end
