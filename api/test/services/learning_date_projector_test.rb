require "test_helper"

class LearningDateProjectorTest < ActiveSupport::TestCase
  CohortStub = Data.define(:id, :name, :start_date, :end_date, :course_delivery, :learner_pace_weeks, :cohort_type) do
    def self_paced? = course_delivery == "self_paced"
    def guided? = course_delivery == "guided"
    def personal_pace? = learner_pace_weeks.present? && (guided? || self_paced?) && !alumni?
    def personal_release? = personal_pace? && guided?
    def alumni? = cohort_type == "alumni"
  end

  def build_cohort(id: 1, name: "Spring Cohort", start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30), course_delivery: "program", learner_pace_weeks: nil, cohort_type: "bootcamp")
    CohortStub.new(
      id: id,
      name: name,
      start_date: start_date,
      end_date: end_date,
      course_delivery: course_delivery,
      learner_pace_weeks: learner_pace_weeks,
      cohort_type: cohort_type
    )
  end

  def build_module(id: 10, name: "Week 1", position: 0, schedule_days: "weekdays", day_offset: 0, nominal_start_date: Date.new(2027, 3, 15), lessons: [], submission_windows: [])
    LearningDateProjector::ModuleInput.new(
      id: id,
      name: name,
      position: position,
      schedule_days: schedule_days,
      day_offset: day_offset,
      nominal_start_date: nominal_start_date,
      lessons: lessons,
      submission_windows: submission_windows
    )
  end

  def build_lesson(id:, module_id: 10, title: "Lesson #{id}", release_day:, position: 0)
    LearningDateProjector::LessonInput.new(
      id: id,
      module_id: module_id,
      title: title,
      release_day: release_day,
      position: position
    )
  end

  def build_window(id: 1, module_id: 10, week_number: 1, submissions_close_at:)
    LearningDateProjector::WindowInput.new(
      id: id,
      module_id: module_id,
      week_number: week_number,
      submissions_close_at: submissions_close_at
    )
  end

  test "duplicate skip dates count once and first-day closure shifts slots while preserving nominal anchor" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    lessons = [
      build_lesson(id: 101, title: "Day 1A", release_day: 0, position: 0),
      build_lesson(id: 102, title: "Day 1B", release_day: 0, position: 1),
      build_lesson(id: 103, title: "Day 2", release_day: 1, position: 0),
      build_lesson(id: 104, title: "Day 3", release_day: 2, position: 0)
    ]
    # Tuesday 2027-03-16 17:00 America/Chicago (CDT = UTC-5) -> 22:00Z
    close_at = Time.utc(2027, 3, 16, 22, 0, 0)
    mod = build_module(
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: lessons,
      submission_windows: [ build_window(week_number: 1, submissions_close_at: close_at) ]
    )

    # Duplicate 2027-03-15 passed twice (school + cohort)
    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ Date.new(2027, 3, 15), Date.new(2027, 3, 15) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call

    assert result[:eligible]
    projected_mod = result[:modules].sole
    assert_equal "2027-03-15", projected_mod[:nominal_start_date], "nominal anchor stays Monday"
    assert_equal "2027-03-16", projected_mod[:effective_first_slot_date], "first slot shifts once to Tuesday"
    assert_equal "2027-03-18", projected_mod[:effective_last_slot_date]
    assert_equal %w[2027-03-16 2027-03-17 2027-03-18], projected_mod[:slots].map { |s| s[:effective_date] }
    # Lessons sharing slot 0 share the exact same shifted date
    assert_equal %w[2027-03-16 2027-03-16 2027-03-17 2027-03-18], projected_mod[:lessons].map { |l| l[:effective_date] }
    # Weekly close shifts +1 calendar day keeping 17:00 CDT (22:00Z)
    window = projected_mod[:submission_windows].sole
    assert_equal "2027-03-17T22:00:00Z", window[:effective_close_at]
    assert_empty result[:conflicts]
  end

  test "steps over weekends, consecutive skip dates, and preserves cross-module order" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    mod1 = build_module(
      id: 10, name: "Module 1", position: 0, schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [
        build_lesson(id: 1, module_id: 10, release_day: 3), # Thu Mar 18
        build_lesson(id: 2, module_id: 10, release_day: 4)  # Fri Mar 19
      ]
    )
    mod2 = build_module(
      id: 20, name: "Module 2", position: 1, schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 22),
      lessons: [
        build_lesson(id: 3, module_id: 20, release_day: 0)  # Mon Mar 22
      ]
    )

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod1, mod2 ],
      skip_dates: [ Date.new(2027, 3, 19), Date.new(2027, 3, 22) ], # Fri + Mon consecutive teaching days
      existing_adjustments: {},
      school_time_zone: "Pacific/Guam",
      evaluated_at: Time.utc(2027, 3, 1, 0, 0, 0)
    ).call

    m1, m2 = result[:modules]
    assert_equal %w[2027-03-18 2027-03-23], m1[:slots].map { |s| s[:effective_date] }
    assert_equal %w[2027-03-24], m2[:slots].map { |s| s[:effective_date] }
  end

  test "preserves already-open lessons, submitted lessons, and already-closed windows as frozen" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    lessons = [
      build_lesson(id: 101, release_day: 0), # Mon Mar 15 (already open)
      build_lesson(id: 102, release_day: 1), # Tue Mar 16 (movable)
      build_lesson(id: 103, release_day: 2)  # Wed Mar 17 (has submission)
    ]
    closed_window = build_window(id: 1, week_number: 1, submissions_close_at: Time.utc(2027, 3, 15, 22, 0, 0))
    mod = build_module(nominal_start_date: Date.new(2027, 3, 15), lessons: lessons, submission_windows: [ closed_window ])

    # Evaluated on Tue Mar 16 01:00 UTC -> Mon Mar 15 20:00 CDT in Chicago
    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ Date.new(2027, 3, 15), Date.new(2027, 3, 16) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 16, 1, 0, 0),
      submitted_lesson_ids: [ 103 ]
    ).call

    projected_mod = result[:modules].sole
    slot0, slot1, slot2 = projected_mod[:slots]
    assert slot0[:frozen]
    assert_equal "2027-03-15", slot0[:effective_date]
    assert_not slot1[:frozen]
    assert_equal "2027-03-17", slot1[:effective_date]
    assert_equal "2027-03-18", slot2[:effective_date]

    lesson103 = projected_mod[:lessons].find { |l| l[:lesson_id] == 103 }
    assert lesson103[:frozen], "submitted lesson stays frozen"
    assert_equal "2027-03-17", lesson103[:effective_date]

    window = projected_mod[:submission_windows].sole
    assert window[:frozen]
    assert_equal "2027-03-15T22:00:00Z", window[:effective_close_at]
  end

  test "flags impossible_order when shifted earlier slot collides with a later frozen slot" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    mod = build_module(
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [
        build_lesson(id: 1, release_day: 0),
        build_lesson(id: 2, release_day: 1)
      ]
    )
    frozen_later = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "module:10:slot:1",
      nominal_value: "2027-03-16",
      effective_value: "2027-03-16",
      frozen_at: Time.utc(2027, 3, 16, 5, 0, 0)
    )

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ Date.new(2027, 3, 15) ],
      existing_adjustments: { "module:10:slot:1" => frozen_later },
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 10, 12, 0, 0)
    ).call

    conflict = result[:conflicts].find { |c| c[:code] == "impossible_order" }
    assert conflict
    assert_equal "blocking", conflict[:severity]
  end

  test "flags fixed_override_conflict and beyond_cohort_end warnings" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 3, 16))
    mod = build_module(
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [
        build_lesson(id: 1, release_day: 0),
        build_lesson(id: 2, release_day: 1)
      ]
    )
    override = LearningDateProjector::OverrideInput.new(
      kind: :lesson, enrollment_id: 5, target_id: 9,
      module_id: 10, lesson_id: 1, unlocked: false, unlock_date_override: Date.new(2027, 3, 15)
    )

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ Date.new(2027, 3, 15) ],
      existing_adjustments: {},
      school_time_zone: "Pacific/Guam",
      evaluated_at: Time.utc(2027, 3, 1, 0, 0, 0),
      fixed_overrides: [ override ]
    ).call

    codes = result[:conflicts].map { |c| c[:code] }
    assert_includes codes, "fixed_override_conflict"
    assert_includes codes, "beyond_cohort_end"
    assert result[:conflicts].all? { |c| c[:severity] == "warning" }
  end

  test "weekly close on a skip date shifts even when no lesson moved and shortening warns respecting extensions" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    # Close is Fri Mar 19 17:00 Pacific/Guam (UTC+10 -> 07:00Z)
    nominal_close = Time.utc(2027, 3, 19, 7, 0, 0)
    mod = build_module(
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 1, release_day: 0) ], # Mon Mar 15 (not skipped)
      submission_windows: [ build_window(week_number: 1, submissions_close_at: nominal_close) ]
    )

    shifted = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ Date.new(2027, 3, 19) ],
      existing_adjustments: {},
      school_time_zone: "Pacific/Guam",
      evaluated_at: Time.utc(2027, 3, 1, 0, 0, 0)
    ).call

    # Close moved from Fri Mar 19 to Sat Mar 20 at 17:00 ChST (07:00Z)
    assert_equal "2027-03-20T07:00:00Z", shifted[:modules].sole[:submission_windows].sole[:effective_close_at]

    # Now remove skip date -> shortens from Sat Mar 20 back to Fri Mar 19
    prior_fact = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "module:10:week:1:close",
      nominal_value: nominal_close.iso8601,
      effective_value: "2027-03-20T07:00:00Z",
      frozen_at: nil
    )
    # Learner 1 has no extension (shortens); learner 2 has extension to Mar 22 (does not shorten)
    ext = LearningDateProjector::ExtensionInput.new(
      enrollment_id: 2, scope: "module", module_id: 10, lesson_id: nil,
      week_number: 1, submissions_close_at: Time.utc(2027, 3, 22, 7, 0, 0)
    )
    reverted = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [],
      existing_adjustments: { "module:10:week:1:close" => prior_fact },
      school_time_zone: "Pacific/Guam",
      evaluated_at: Time.utc(2027, 3, 1, 0, 0, 0),
      learner_extensions: [ ext ],
      active_enrollment_ids: [ 1, 2 ]
    ).call

    warning = reverted[:shortening_warnings].sole
    assert_equal 1, warning[:affected_learners_count]
    assert_equal "2027-03-20T07:00:00Z", warning[:previous_close_at]
    assert_equal "2027-03-19T07:00:00Z", warning[:proposed_close_at]
    # Reversal publishes nominal value as effective_value rather than deleting the row
    adj = reverted[:adjustments].find { |a| a[:schedule_item_key] == "module:10:week:1:close" }
    assert_equal nominal_close.iso8601, adj[:effective_value]
  end

  test "self-paced and personal-release cohorts are preserved untouched" do
    [
      [ build_cohort(course_delivery: "self_paced"), "self_paced" ],
      [ build_cohort(course_delivery: "guided", learner_pace_weeks: [ 4, 6 ]), "personal_release" ],
      [ build_cohort(cohort_type: "alumni"), "alumni" ]
    ].each do |cohort, expected_reason|
      result = LearningDateProjector.new(
        cohort: cohort,
        modules: [ build_module(lessons: [ build_lesson(id: 1, release_day: 0) ]) ],
        skip_dates: [ Date.new(2027, 3, 15) ],
        existing_adjustments: {},
        school_time_zone: "Pacific/Guam",
        evaluated_at: Time.utc(2027, 3, 1, 0, 0, 0)
      ).call

      assert_not result[:eligible]
      assert_equal expected_reason, result[:ineligible_reason]
      assert_empty result[:adjustments]
    end
  end
end
