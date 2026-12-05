require "test_helper"
require_relative "../support/query_counter"

class LearnerCalendarFeedTest < ActiveSupport::TestCase
  include QueryCounter

  setup do
    @active_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @now = Time.utc(2027, 3, 1, 12)
    @school = School.create!(slug: "feed-projection-school", name: "Projection School", time_zone: "Etc/UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @learner = User.create!(clerk_id: "feed-projection-student", email: "projection-student@example.test")
    @host = User.create!(clerk_id: "feed-projection-host", email: "projection-host@example.test", role: :instructor)
    @access = CalendarSubscriptionAccess.new(@school.school_memberships.create!(user: @learner, role: :student, state: :active))
    @school.school_memberships.create!(user: @host, role: :instructor, state: :active)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @active_slugs
  end

  test "projects an effective deadline and scoped meetings and classes as typed calendar events" do
    travel_to(@now) do
      enrollment = enrolled_cohort
      cohort = enrollment.cohort
      live = session(cohort, "Live", at: @now + 2.hours, event_kind: :live_class)
      office = session(cohort, "Office hours", at: @now - 30.minutes)
      booking = confirmed_booking(enrollment)
      session(cohort, "Too old", at: @now - 30.days - 2.hours)
      session(cohort, "Too far", at: @now + 366.days + 1.second)
      session(cohort, "Edge", at: @now - 30.days - 1.hour)

      events = project
      assert_equal [ "Office hours", "1:1 Meeting", "Live", "Core · Week 1 submissions due", "Edge" ], events.map(&:title)
      assert_equal [ office.starts_at, booking.starts_at, live.starts_at, @now + 1.day, @now - 30.days - 1.hour ], events.map(&:starts_at)
      assert_equal [ office.ends_at, booking.ends_at, live.ends_at, nil, @now - 30.days ], events.map(&:ends_at)
      assert_equal [ office.updated_at, booking.updated_at, live.updated_at ], events.first(3).map(&:changed_at)
      assert_equal events.size, events.map(&:uid).uniq.size

      # The same holder, types and relative ordering with many cohorts should
      # still use one set of batched reads for each source and its policy inputs.
      baseline = capture_queries { project }
      3.times do |index|
        extra = enrolled_cohort(name: "Course #{index}")
        confirmed_booking(extra, starts_at: @now + (3 + index * 2).hours)
        session(extra.cohort, "Weekly class", at: @now + 1.day, recurrence: :weekly)
      end
      scaled = capture_queries { project }
      assert_equal baseline.size, scaled.size
    end
  end

  test "a published weekly close preserves the calendar event identity and advances its revision" do
    travel_to @now
    enrollment = enrolled_cohort
    cohort = enrollment.cohort
    window = cohort.cohort_module_submission_windows.sole
    original = project.sole

    travel_to(@now + 1.hour) do
      adjustment = cohort.cohort_learning_date_adjustments.create!(school: @school,
        schedule_item_key: CohortLearningDateAdjustment.week_close_key(window.module_id, window.week_number),
        nominal_value: window.submissions_close_at.iso8601,
        effective_value: (window.submissions_close_at + 1.day).iso8601)

      adjusted = project.sole
      assert_equal original.uid, adjusted.uid
      assert_equal original.title, adjusted.title
      assert_equal original.starts_at + 1.day, adjusted.starts_at
      assert_equal adjustment.updated_at, adjusted.changed_at
    end
  end

  test "applies one cap to all event sources and prioritizes ongoing then nearest upcoming" do
    travel_to(@now) do
      enrollment = enrolled_cohort
      cohort = enrollment.cohort
      confirmed_booking(enrollment, starts_at: @now + 15.minutes)
      session(cohort, "Ongoing", at: @now - 10.minutes)
      session(cohort, "Most recent past", at: @now - 1.hour - 1.second)
      19.times do |index|
        session(cohort, "Weekly #{index}", at: @now + 1.hour, recurrence: :weekly, event_kind: :live_class)
      end

      events = project
      assert_equal 1_000, events.size
      assert_equal [ "Ongoing", "1:1 Meeting" ], events.first(2).map(&:title)
      assert_equal 1, events.count { |event| event.title == "Core · Week 1 submissions due" }
      refute_includes events.map(&:title), "Most recent past"
      upcoming = events.drop(2)
      assert_equal upcoming.sort_by { |event| [ event.starts_at, event.uid ] }, upcoming
      assert_equal @now + 52.weeks + 1.hour, upcoming.last.starts_at
      assert_equal events.map(&:uid), project.map(&:uid)
    end
  end

  test "keeps occurrence identities as the window advances past an old series anchor" do
    travel_to(@now) do
      cohort = enrolled_cohort.cohort
      session(cohort, "Weekly class", at: @now - 6.years, recurrence: :weekly)

      first = project.select { |event| event.title == "Weekly class" }.index_by(&:starts_at)
      next_week = project(at: @now + 1.week).select { |event| event.title == "Weekly class" }.index_by(&:starts_at)
      assert_operator first.size, :>, 50
      assert_equal 1, (first.keys - next_week.keys).size
      assert_equal 1, (next_week.keys - first.keys).size
      (first.keys & next_week.keys).each { |start| assert_equal first.fetch(start).uid, next_week.fetch(start).uid }
    end
  end

  private

  def project(at: @now)
    LearnerCalendarFeed.new(@access, @access.enrollments.order(:id).to_a, at: at).events
  end

  def enrolled_cohort(name: "Core")
    curriculum = Curriculum.create!(name: name, school_id: @school.id)
    mod = curriculum.modules.create!(name: name, school_id: @school.id, total_days: 7)
    lesson = mod.lessons.create!(title: "Exercise", release_day: 0, published: true)
    lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)
    cohort = Cohort.create!(name: name, curriculum: curriculum, school_id: @school.id, status: :active, start_date: @now.to_date)
    cohort.cohort_instructor_assignments.create!(user: @host)
    cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1, submissions_close_at: @now + 1.day)
    cohort.enrollments.create!(user: @learner, curriculum_id: curriculum.id).tap do |enrollment|
      ModuleAssignment.find_or_create_by!(enrollment: enrollment, curriculum_module: mod)
    end
  end

  def session(cohort, title, at:, **options)
    cohort.office_hours.create!(title: title, starts_at: at, ends_at: at + 1.hour,
      meeting_url: "https://join.example.test/class", **options)
  end

  def confirmed_booking(enrollment, starts_at: @now + 1.hour)
    cohort = enrollment.cohort
    config = cohort.create_private_meeting_config!(instructor: @host)
    slot = config.private_meeting_slots.create!(instructor: @host, starts_at: starts_at, ends_at: starts_at + 1.hour)
    PrivateMeetingBooking.create!(cohort: cohort, enrollment: enrollment, private_meeting_slot: slot, student: @learner,
      instructor: @host, starts_at: slot.starts_at, ends_at: slot.ends_at, week_number: 1)
  end
end
