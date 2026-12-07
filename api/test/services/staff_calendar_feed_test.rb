require "test_helper"
require_relative "../support/query_counter"

class StaffCalendarFeedTest < ActiveSupport::TestCase
  include QueryCounter

  setup do
    @active_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @now = Time.utc(2027, 3, 1, 12)
    @school = School.create!(slug: "staff-feed-school", name: "Staff Feed School", time_zone: "Etc/UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @instructor = User.create!(clerk_id: "staff-feed-instructor", email: "staff-feed-instructor@example.test", role: :instructor)
    @learner = User.create!(clerk_id: "staff-feed-learner", email: "staff-feed-learner@example.test", role: :student)
    @school.school_memberships.create!(user: @learner, role: :student, state: :active)
    @access = CalendarSubscriptionAccess.new(@school.school_memberships.create!(user: @instructor, role: :instructor, state: :active))
    @settings = SchoolSetting.create!(school_id: @school.id, features: { "calendar_subscriptions" => true })
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @active_slugs
  end

  test "projects published weekly close adjustments with stable UID, updated revision, and switch-off persistence" do
    cohort = mod = window = original = nil

    travel_to(@now) do
      cohort, mod, window, lesson, enrollment = build_cohort_with_window(close_at: @now + 2.days)
      enrollment.learner_extensions.create!(scope: "module", curriculum_module: mod, week_number: 1,
        granted_by: @instructor, granted_at: @now, reason: "Private week extension", submissions_close_at: @now + 5.days)
      enrollment.learner_extensions.create!(scope: "lesson", lesson: lesson, granted_by: @instructor,
        granted_at: @now, reason: "Private extension", submissions_close_at: @now + 6.days)

      original = project(cohort).sole
      assert_equal @now + 2.days, original.starts_at
      assert_nil original.ends_at
      assert_equal "Core · Week 1 submissions due", original.title
    end

    travel_to(@now + 1.hour) do
      adjustment = cohort.cohort_learning_date_adjustments.create!(
        school: @school,
        schedule_item_key: CohortLearningDateAdjustment.week_close_key(mod.id, window.week_number),
        nominal_value: window.submissions_close_at.iso8601,
        effective_value: (window.submissions_close_at + 1.day).iso8601
      )

      # learning_skip_dates is off by default; committed adjustments still apply.
      assert_equal false, FeatureSwitches.for_school_id(@school.id).fetch("learning_skip_dates")

      adjusted = project(cohort).sole
      assert_equal original.uid, adjusted.uid
      assert_equal original.title, adjusted.title
      assert_equal @now + 3.days, adjusted.starts_at
      assert_equal adjustment.updated_at, adjusted.changed_at
    end
  end

  test "filters the feed window after resolving effective weekly closes" do
    travel_to(@now) do
      cohort, mod, entering_window = build_cohort_with_window(name: "Entering", close_at: @now - 30.days - 12.hours)
      leaving_mod = cohort.curriculum.modules.create!(name: "Leaving", school_id: @school.id, total_days: 7)
      leaving_window = cohort.cohort_module_submission_windows.create!(curriculum_module: leaving_mod, week_number: 1,
        submissions_close_at: @now + 366.days - 12.hours)
      open_mod = cohort.curriculum.modules.create!(name: "Open", school_id: @school.id, total_days: 7)
      cohort.cohort_module_submission_windows.create!(curriculum_module: open_mod, week_number: 1, submissions_close_at: nil)

      assert_equal [ "Leaving · Week 1 submissions due" ], project(cohort).map(&:title)

      cohort.cohort_learning_date_adjustments.create!(
        school: @school,
        schedule_item_key: CohortLearningDateAdjustment.week_close_key(mod.id, entering_window.week_number),
        nominal_value: entering_window.submissions_close_at.iso8601,
        effective_value: (@now - 29.days).iso8601
      )
      cohort.cohort_learning_date_adjustments.create!(
        school: @school,
        schedule_item_key: CohortLearningDateAdjustment.week_close_key(leaving_mod.id, leaving_window.week_number),
        nominal_value: leaving_window.submissions_close_at.iso8601,
        effective_value: (@now + 367.days).iso8601
      )

      events = project(cohort)
      assert_equal [ "Entering · Week 1 submissions due" ], events.map(&:title)
      assert_equal @now - 29.days, events.sole.starts_at
    end
  end

  test "ignores retained adjustments on ineligible delivery modes and keeps queries flat" do
    travel_to(@now) do
      cohort, mod, window = build_cohort_with_window(close_at: @now + 2.days)
      cohort.cohort_learning_date_adjustments.create!(
        school: @school,
        schedule_item_key: CohortLearningDateAdjustment.week_close_key(mod.id, window.week_number),
        nominal_value: window.submissions_close_at.iso8601,
        effective_value: (window.submissions_close_at + 1.day).iso8601
      )

      baseline = capture_queries { project(cohort) }
      3.times do |index|
        extra_mod = cohort.curriculum.modules.create!(name: "Module #{index}", school_id: @school.id, total_days: 7)
        extra_window = cohort.cohort_module_submission_windows.create!(curriculum_module: extra_mod, week_number: 1,
          submissions_close_at: @now + (index + 3).days)
        cohort.cohort_learning_date_adjustments.create!(
          school: @school,
          schedule_item_key: CohortLearningDateAdjustment.week_close_key(extra_mod.id, extra_window.week_number),
          nominal_value: extra_window.submissions_close_at.iso8601,
          effective_value: (extra_window.submissions_close_at + 1.day).iso8601
        )
      end
      scaled = capture_queries { project(cohort) }
      assert_equal baseline.size, scaled.size

      cohort.update!(course_delivery: "self_paced")
      events = project(cohort).index_by(&:title)
      assert_equal window.submissions_close_at, events.fetch("Core · Week 1 submissions due").starts_at
    end
  end

  private

  def project(cohort, at: @now)
    StaffCalendarFeed.new(@access, cohort, at: at).events
  end

  def build_cohort_with_window(name: "Core", close_at:)
    curriculum = Curriculum.create!(name: name, school_id: @school.id)
    mod = curriculum.modules.create!(name: name, school_id: @school.id, total_days: 7)
    lesson = mod.lessons.create!(title: "Exercise", release_day: 0, published: true)
    lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Work", submission_type: :text_submission)
    cohort = Cohort.create!(name: name, curriculum: curriculum, school_id: @school.id, status: :active, start_date: @now.to_date)
    cohort.cohort_instructor_assignments.create!(user: @instructor)
    window = cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1, submissions_close_at: close_at)
    enrollment = cohort.enrollments.create!(user: @learner, curriculum_id: curriculum.id)
    ModuleAssignment.find_or_create_by!(enrollment: enrollment, curriculum_module: mod)
    [ cohort, mod, window, lesson, enrollment ]
  end
end
