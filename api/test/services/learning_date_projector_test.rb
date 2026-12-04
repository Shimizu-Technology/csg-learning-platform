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
      school_time_zone: "Australia/Brisbane",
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
      school_time_zone: "Australia/Brisbane",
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
    # Close is Fri Mar 19 17:00 UTC+10 (07:00Z)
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
      school_time_zone: "Australia/Brisbane",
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
      school_time_zone: "Australia/Brisbane",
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
        school_time_zone: "Australia/Brisbane",
        evaluated_at: Time.utc(2027, 3, 1, 0, 0, 0)
      ).call

      assert_not result[:eligible]
      assert_equal expected_reason, result[:ineligible_reason]
      assert_empty result[:adjustments]
    end
  end

  test "unrelated holiday preserves legacy off-pattern release day when no movement occurs" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    mod = build_module(
      id: 10,
      schedule_days: "mwf",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [
        build_lesson(id: 1, release_day: 0), # Mon Mar 15
        build_lesson(id: 2, release_day: 1), # Legacy off-pattern Tue Mar 16
        build_lesson(id: 3, release_day: 2)  # Wed Mar 17
      ]
    )

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ Date.new(2027, 3, 18) ], # Unrelated Thu Mar 18
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call

    slots = result[:modules].sole[:slots]
    assert_equal %w[2027-03-15 2027-03-16 2027-03-17], slots.map { |s| s[:effective_date] }
    assert slots.none? { |s| s[:changed] }
    assert_empty result[:adjustments]
  end

  test "unrelated holiday preserves exact instant of untouched Chicago fall-overlap weekly close" do
    cohort = build_cohort(start_date: Date.new(2027, 11, 1), end_date: Date.new(2027, 12, 1))
    # Sun Nov 7 2027 01:30 CST (second occurrence during America/Chicago fall-back overlap) = 07:30Z
    authored_close = Time.utc(2027, 11, 7, 7, 30, 0)
    mod = build_module(
      id: 10,
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 11, 1),
      lessons: [ build_lesson(id: 1, release_day: 0) ], # Mon Nov 1
      submission_windows: [ build_window(id: 1, week_number: 1, submissions_close_at: authored_close) ]
    )

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ Date.new(2027, 11, 10) ], # Unrelated Wed Nov 10
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 10, 15, 12, 0, 0)
    ).call

    window = result[:modules].sole[:submission_windows].sole
    assert_equal "2027-11-07T07:30:00Z", window[:effective_close_at]
    assert_not window[:changed]
    assert_not window[:shortened]
    assert_empty result[:shortening_warnings]
    assert_empty result[:adjustments]
  end

  test "overlapping movable modules shift to preserve distinct nominal start order" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    mod1 = build_module(
      id: 10, name: "Module 1", position: 0, schedule_days: "mwf",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [
        build_lesson(id: 1, module_id: 10, release_day: 0), # Mon Mar 15
        build_lesson(id: 2, module_id: 10, release_day: 2)  # Wed Mar 17
      ]
    )
    mod2 = build_module(
      id: 20, name: "Module 2", position: 1, schedule_days: "tth",
      nominal_start_date: Date.new(2027, 3, 16),
      lessons: [
        build_lesson(id: 3, module_id: 20, release_day: 1), # Tue Mar 16
        build_lesson(id: 4, module_id: 20, release_day: 3)  # Thu Mar 18
      ]
    )

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod1, mod2 ],
      skip_dates: [ Date.new(2027, 3, 15) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call

    m1, m2 = result[:modules]
    assert_equal "2027-03-17", m1[:effective_first_slot_date]
    assert_equal "2027-03-18", m2[:effective_first_slot_date]
    assert_empty result[:conflicts]
  end

  test "Tuesday module listed before a Monday module shifts in either input order" do
    monday = build_module(id: 10, position: 2, lessons: [ build_lesson(id: 101, release_day: 0) ])
    tuesday = build_module(id: 20, position: 1, schedule_days: "tth", nominal_start_date: Date.new(2027, 3, 16),
      lessons: [ build_lesson(id: 201, module_id: 20, release_day: 1) ])
    first, second = [ [ monday, tuesday ], [ tuesday, monday ] ].map do |modules|
      LearningDateProjector.new(cohort: build_cohort, modules: modules, skip_dates: [ Date.new(2027, 3, 15) ],
        existing_adjustments: {}, school_time_zone: "America/Chicago", evaluated_at: Time.utc(2027, 3, 1, 12)).call
    end

    assert_equal first, second
    assert_empty second[:conflicts]
    assert_equal %w[2027-03-16 2027-03-18], second[:modules].pluck(:effective_first_slot_date)
  end

  test "a Monday weekday holiday stays on the legacy MWF Tuesday slot pushed to Wednesday and its lesson" do
    monday = build_module(lessons: [ build_lesson(id: 101, release_day: 0) ])
    legacy_tuesday = build_module(id: 20, schedule_days: "mwf",
      lessons: [ build_lesson(id: 201, module_id: 20, release_day: 1) ])
    holiday = LearningDateProjector::SkipDateInput.new(id: 33, skip_on: Date.new(2027, 3, 15))

    result = LearningDateProjector.new(cohort: build_cohort, modules: [ monday, legacy_tuesday ], skip_dates: [ holiday ],
      existing_adjustments: {}, school_time_zone: "America/Chicago", evaluated_at: Time.utc(2027, 3, 1, 12)).call

    assert_empty result[:conflicts]
    %w[module:20:slot:1 lesson:201].each do |key|
      adjustment = result[:adjustments].find { |row| row[:schedule_item_key] == key }
      assert_equal %w[2027-03-16 2027-03-17], adjustment.values_at(:nominal_value, :effective_value)
      assert_equal [ { "skip_date_id" => 33, "date" => "2027-03-15", "effect_at" => "2027-03-16T05:00:00Z" } ], adjustment[:causes]
    end
  end

  test "empty module with authored week-one close includes and shifts close landing on skip date" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    # Fri Mar 19 17:00 UTC+10 (07:00Z)
    authored_close = Time.utc(2027, 3, 19, 7, 0, 0)
    mod = build_module(
      id: 10, name: "Orientation",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [],
      submission_windows: [ build_window(id: 1, module_id: 10, week_number: 1, submissions_close_at: authored_close) ]
    )

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ Date.new(2027, 3, 19) ],
      existing_adjustments: {},
      school_time_zone: "Australia/Brisbane",
      evaluated_at: Time.utc(2027, 3, 1, 0, 0, 0)
    ).call

    projected_mod = result[:modules].sole
    assert_equal 1, projected_mod[:submission_windows].size
    window = projected_mod[:submission_windows].sole
    assert_equal "2027-03-20T07:00:00Z", window[:effective_close_at]
    assert window[:changed]
    assert result[:adjustments].any? { |a| a[:schedule_item_key] == "module:10:week:1:close" && a[:effective_value] == "2027-03-20T07:00:00Z" }
  end

  test "CohortLearningDateLookup.effective_module_slot_bounds merges stored adjustments with nominal slots" do
    tuesday_shifted = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "module:10:slot:1",
      nominal_value: "2027-03-16",
      effective_value: "2027-03-17",
      frozen_at: nil
    )

    bounds = CohortLearningDateLookup.effective_module_slot_bounds(
      module_id: 10,
      adjustments: { "module:10:slot:1" => tuesday_shifted },
      nominal_slots: {
        0 => Date.new(2027, 3, 15), # Mon unchanged (not stored)
        1 => Date.new(2027, 3, 16)  # Tue shifted to Wed (stored)
      }
    )

    assert_equal Date.new(2027, 3, 15), bounds[:effective_first_slot_date]
    assert_equal Date.new(2027, 3, 17), bounds[:effective_last_slot_date]
  end

  test "CohortLearningDateLookup.effective_module_slot_bounds raises ArgumentError when nominal_slots and cohort context are omitted" do
    tuesday_shifted = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "module:10:slot:1",
      nominal_value: "2027-03-16",
      effective_value: "2027-03-17",
      frozen_at: nil
    )

    error = assert_raises(ArgumentError) do
      CohortLearningDateLookup.effective_module_slot_bounds(
        module_id: 10,
        adjustments: { "module:10:slot:1" => tuesday_shifted }
      )
    end
    assert_match(/nominal_slots|cohort/, error.message)

    fake_module = Data.define(:id).new(id: 10)
    assert_raises(ArgumentError) do
      CohortLearningDateLookup.effective_module_slot_bounds(
        curriculum_module: fake_module,
        adjustments: { "module:10:slot:1" => tuesday_shifted }
      )
    end

    assert_raises(ArgumentError) do
      CohortLearningDateLookup.effective_module_slot_bounds(
        module_id: 11,
        curriculum_module: fake_module,
        adjustments: {},
        nominal_slots: {}
      )
    end
  end

  test "projector records exact structured causes with skip_date_id and effect_at for slots, cascades, cross-module pushes, weekly closes, and frozen facts" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 8))
    fri_skip = LearningDateProjector::SkipDateInput.new(id: 101, cohort_id: nil, skip_on: Date.new(2027, 3, 12))
    sat_skip = LearningDateProjector::SkipDateInput.new(id: 102, cohort_id: nil, skip_on: Date.new(2027, 3, 13))
    mon_skip = LearningDateProjector::SkipDateInput.new(id: 103, cohort_id: nil, skip_on: Date.new(2027, 3, 8))
    tue_skip = LearningDateProjector::SkipDateInput.new(id: 104, cohort_id: nil, skip_on: Date.new(2027, 3, 9))
    next_tue_skip = LearningDateProjector::SkipDateInput.new(id: 105, cohort_id: nil, skip_on: Date.new(2027, 3, 16))

    # 1. Weekday-only module: Friday Mar 12 + Saturday Mar 13 holidays shift Friday lesson to Monday Mar 15.
    # Saturday is not an eligible teaching day, so only Friday is recorded as a cause.
    weekdays_mod = build_module(
      id: 20, name: "Weekdays",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 8),
      lessons: [ build_lesson(id: 201, module_id: 20, title: "Friday Lab", release_day: 4) ],
      submission_windows: []
    )
    weekdays_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ weekdays_mod ],
      skip_dates: [ fri_skip, sat_skip ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 11, 18, 0, 0)
    ).call
    weekdays_by_key = weekdays_result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [
      { "skip_date_id" => 101, "date" => "2027-03-12", "effect_at" => "2027-03-12T06:00:00Z" }
    ], weekdays_by_key.fetch("module:20:slot:4")[:causes]
    assert_equal [
      { "skip_date_id" => 101, "date" => "2027-03-12", "effect_at" => "2027-03-12T06:00:00Z" }
    ], weekdays_by_key.fetch("lesson:201")[:causes]

    # 2. weekdays_sat module: Saturday IS an eligible teaching day, so both Friday and Saturday are causes,
    # with Friday's effect_at at Fri 00:00 CST and Saturday's effect_at at Sat 00:00 CST.
    sat_mod = build_module(
      id: 21, name: "Weekdays+Sat",
      schedule_days: "weekdays_sat",
      nominal_start_date: Date.new(2027, 3, 8),
      lessons: [ build_lesson(id: 211, module_id: 21, title: "Friday Lab", release_day: 4) ],
      submission_windows: []
    )
    sat_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ sat_mod ],
      skip_dates: [ fri_skip, sat_skip ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 11, 18, 0, 0)
    ).call
    sat_by_key = sat_result[:adjustments].index_by { |a| a[:schedule_item_key] }
    expected_sat_causes = [
      { "skip_date_id" => 101, "date" => "2027-03-12", "effect_at" => "2027-03-12T06:00:00Z" },
      { "skip_date_id" => 102, "date" => "2027-03-13", "effect_at" => "2027-03-13T06:00:00Z" }
    ]
    assert_equal expected_sat_causes, sat_by_key.fetch("module:21:slot:4")[:causes]
    assert_equal expected_sat_causes, sat_by_key.fetch("lesson:211")[:causes]

    # 3. MWF module: Monday Mar 8 + Tuesday Mar 9 holidays shift Monday lesson to Wednesday Mar 10.
    # Tuesday is not an eligible MWF teaching day, so only Monday is recorded.
    mwf_mod = build_module(
      id: 22, name: "MWF",
      schedule_days: "mwf",
      nominal_start_date: Date.new(2027, 3, 8),
      lessons: [ build_lesson(id: 221, module_id: 22, title: "Monday Lecture", release_day: 0) ],
      submission_windows: []
    )
    mwf_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mwf_mod ],
      skip_dates: [ mon_skip, tue_skip ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 18, 0, 0)
    ).call
    mwf_by_key = mwf_result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [
      { "skip_date_id" => 103, "date" => "2027-03-08", "effect_at" => "2027-03-08T06:00:00Z" }
    ], mwf_by_key.fetch("module:22:slot:0")[:causes]

    # 4. Cascading slot + delayed weekly close pushed again by a later holiday + cross-module push.
    mod_a = build_module(
      id: 23, name: "Module A",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 8),
      lessons: [ build_lesson(id: 231, module_id: 23, title: "Friday Lab", release_day: 4) ],
      submission_windows: [ build_window(id: 232, module_id: 23, week_number: 1, submissions_close_at: Time.utc(2027, 3, 13, 23, 0, 0)) ]
    )
    mod_b = build_module(
      id: 24, name: "Module B",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 241, module_id: 24, title: "Next Mon", release_day: 0) ],
      submission_windows: []
    )
    cascade_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod_a, mod_b ],
      skip_dates: [ fri_skip, next_tue_skip ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 11, 18, 0, 0)
    ).call
    cascade_by_key = cascade_result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [
      { "skip_date_id" => 101, "date" => "2027-03-12", "effect_at" => "2027-03-12T06:00:00Z" }
    ], cascade_by_key.fetch("module:23:slot:4")[:causes]
    # Friday's skip displaced Sat 17:00 CST (23:00Z); Tuesday's skip displaced Tue 17:00 CDT (22:00Z).
    assert_equal [
      { "skip_date_id" => 101, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" },
      { "skip_date_id" => 105, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
    ], cascade_by_key.fetch("module:23:week:1:close")[:causes]
    # Module B's Monday Mar 15 slot is pushed by Module A's Friday shift (Mar 12) onto Tuesday Mar 16, which is also skipped -> Wed Mar 17.
    assert_equal "2027-03-17", cascade_by_key.fetch("module:24:slot:0")[:effective_value]
    assert_equal [
      { "skip_date_id" => 101, "date" => "2027-03-12", "effect_at" => "2027-03-15T05:00:00Z" },
      { "skip_date_id" => 105, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" }
    ], cascade_by_key.fetch("module:24:slot:0")[:causes]

    # 5. Re-publishing after freeze preserves stored causes; reverting a future shift clears causes.
    frozen_fact = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "module:21:slot:4",
      nominal_value: "2027-03-12",
      effective_value: "2027-03-15",
      frozen_at: nil,
      causes: expected_sat_causes
    )
    # After Mar 15, even if module pattern is edited to weekdays, frozen fact keeps its stored causes.
    edited_weekdays_mod = build_module(
      id: 21, name: "Edited to Weekdays",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 8),
      lessons: [ build_lesson(id: 211, module_id: 21, title: "Friday Lab", release_day: 4) ],
      submission_windows: []
    )
    frozen_republish = LearningDateProjector.new(
      cohort: cohort,
      modules: [ edited_weekdays_mod ],
      skip_dates: [ fri_skip, sat_skip ],
      existing_adjustments: { "module:21:slot:4" => frozen_fact },
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 16, 18, 0, 0)
    ).call
    frozen_by_key = frozen_republish[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal expected_sat_causes, frozen_by_key.fetch("module:21:slot:4")[:causes]

    # Removing future holidays before Mar 12 reverts slot to nominal and clears causes.
    reverted = LearningDateProjector.new(
      cohort: cohort,
      modules: [ sat_mod ],
      skip_dates: [],
      existing_adjustments: { "module:21:slot:4" => frozen_fact },
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 11, 18, 0, 0)
    ).call
    reverted_by_key = reverted[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal "2027-03-12", reverted_by_key.fetch("module:21:slot:4")[:effective_value]
    assert_equal [], reverted_by_key.fetch("module:21:slot:4")[:causes]
  end

  test "overlapping school and cohort skip rows on the same date both record in causes while shifting once" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15))
    mod = build_module(
      id: 25, name: "Overlap Mod",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 251, module_id: 25, title: "Tuesday Lab", release_day: 1) ],
      submission_windows: [ build_window(id: 252, module_id: 25, week_number: 1, submissions_close_at: Time.utc(2027, 3, 16, 22, 0, 0)) ]
    )
    school_tue = LearningDateProjector::SkipDateInput.new(id: 201, cohort_id: nil, skip_on: Date.new(2027, 3, 16))
    cohort_tue = LearningDateProjector::SkipDateInput.new(id: 202, cohort_id: cohort.id, skip_on: Date.new(2027, 3, 16))

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [ school_tue, cohort_tue ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 11, 18, 0, 0)
    ).call

    by_key = result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal "2027-03-17", by_key.fetch("module:25:slot:1")[:effective_value]
    assert_equal [
      { "skip_date_id" => 201, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" },
      { "skip_date_id" => 202, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" }
    ], by_key.fetch("module:25:slot:1")[:causes]
    assert_equal "2027-03-17T22:00:00Z", by_key.fetch("module:25:week:1:close")[:effective_value]
    assert_equal [
      { "skip_date_id" => 201, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" },
      { "skip_date_id" => 202, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
    ], by_key.fetch("module:25:week:1:close")[:causes]
  end

  test "past causes are append-only at effect_at while future causes clear or replace on re-projection" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 8))
    nominal_close = Time.utc(2027, 3, 13, 23, 0, 0)
    existing_close = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "module:30:week:1:close",
      nominal_value: nominal_close.iso8601,
      effective_value: "2027-03-18T22:00:00Z",
      frozen_at: nil,
      causes: [
        { "skip_date_id" => 301, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" },
        { "skip_date_id" => 302, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" },
        { "skip_date_id" => 303, "date" => "2027-03-17", "effect_at" => "2027-03-17T22:00:00Z" }
      ]
    )
    existing_slot = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "module:30:slot:4",
      nominal_value: "2027-03-19",
      effective_value: "2027-03-22",
      frozen_at: nil,
      causes: [
        { "skip_date_id" => 302, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" },
        { "skip_date_id" => 304, "date" => "2027-03-19", "effect_at" => "2027-03-19T05:00:00Z" }
      ]
    )
    existing_lesson = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "lesson:301",
      nominal_value: "2027-03-19",
      effective_value: "2027-03-22",
      frozen_at: nil,
      causes: [
        { "skip_date_id" => 302, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" },
        { "skip_date_id" => 304, "date" => "2027-03-19", "effect_at" => "2027-03-19T05:00:00Z" }
      ]
    )
    mod = build_module(
      id: 30, name: "Mixed Past/Future",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 301, module_id: 30, title: "Next Fri", release_day: 4) ],
      submission_windows: [ build_window(id: 302, module_id: 30, week_number: 1, submissions_close_at: nominal_close) ]
    )

    # At Tue 16:59:59 CDT (21:59:59Z), Mar 16 close cause (effect_at 22:00:00Z) is STILL in the future and clears,
    # while Mar 12 close cause (effect_at Sat 23:00Z) and Mar 16 slot cause (effect_at Tue 05:00Z) stay preserved.
    before_tue_close = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [],
      existing_adjustments: {
        "module:30:week:1:close" => existing_close,
        "module:30:slot:4" => existing_slot,
        "lesson:301" => existing_lesson
      },
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 16, 21, 59, 59)
    ).call
    before_by_key = before_tue_close[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [
      { "skip_date_id" => 301, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" }
    ], before_by_key.fetch("module:30:week:1:close")[:causes]
    assert_equal [
      { "skip_date_id" => 302, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" }
    ], before_by_key.fetch("module:30:slot:4")[:causes]

    # At Tue 17:00:00 CDT (22:00:00Z), Mar 16 close cause is now in effect (preserved), while Wed Mar 17 close cause clears.
    at_tue_close = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod ],
      skip_dates: [],
      existing_adjustments: {
        "module:30:week:1:close" => existing_close,
        "module:30:slot:4" => existing_slot,
        "lesson:301" => existing_lesson
      },
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 16, 22, 0, 0)
    ).call
    at_by_key = at_tue_close[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal nominal_close.iso8601, at_by_key.fetch("module:30:week:1:close")[:effective_value]
    assert_equal [
      { "skip_date_id" => 301, "date" => "2027-03-12", "effect_at" => "2027-03-13T23:00:00Z" },
      { "skip_date_id" => 302, "date" => "2027-03-16", "effect_at" => "2027-03-16T22:00:00Z" }
    ], at_by_key.fetch("module:30:week:1:close")[:causes]
    assert_equal "2027-03-19", at_by_key.fetch("module:30:slot:4")[:effective_value]
    assert_equal [
      { "skip_date_id" => 302, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" }
    ], at_by_key.fetch("module:30:slot:4")[:causes]
    assert_equal "2027-03-19", at_by_key.fetch("lesson:301")[:effective_value]
    assert_equal [
      { "skip_date_id" => 302, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" }
    ], at_by_key.fetch("lesson:301")[:causes]
  end

  test "cross-module inheritance does not over-attribute holidays that did not change the downstream date" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30))

    # Module 1 (weekdays): Tuesday Mar 16 slot moves to Thursday Mar 18 because of Tue Mar 16 + Wed Mar 17 holidays.
    # Module 2 (mwf): nominal Wednesday Mar 17 slot moves to Friday Mar 19, and Fri Mar 19 cascades to Mon Mar 22.
    # With only Wednesday Mar 17 blocked, Module 2's Wednesday slot still moves to Friday Mar 19 (and Fri -> Mon Mar 22),
    # so Tuesday Mar 16 must not be recorded on Module 2.
    mod1 = build_module(
      id: 40, name: "Daily Foundations", position: 0,
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 401, module_id: 40, title: "Tuesday Daily", release_day: 1) ]
    )
    mod2 = build_module(
      id: 41, name: "MWF Followup", position: 1,
      schedule_days: "mwf",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [
        build_lesson(id: 411, module_id: 41, title: "Wednesday MWF", release_day: 2),
        build_lesson(id: 412, module_id: 41, title: "Friday MWF", release_day: 4)
      ],
      submission_windows: [ build_window(id: 413, module_id: 41, week_number: 1, submissions_close_at: Time.utc(2027, 3, 20, 22, 0, 0)) ]
    )

    result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod1, mod2 ],
      skip_dates: [
        LearningDateProjector::SkipDateInput.new(id: 401, cohort_id: nil, skip_on: Date.new(2027, 3, 16)),
        LearningDateProjector::SkipDateInput.new(id: 402, cohort_id: nil, skip_on: Date.new(2027, 3, 17))
      ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call

    by_key = result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal "2027-03-18", by_key.fetch("module:40:slot:1")[:effective_value]
    assert_equal [
      { "skip_date_id" => 401, "date" => "2027-03-16", "effect_at" => "2027-03-16T05:00:00Z" },
      { "skip_date_id" => 402, "date" => "2027-03-17", "effect_at" => "2027-03-17T05:00:00Z" }
    ], by_key.fetch("module:40:slot:1")[:causes]

    assert_equal "2027-03-19", by_key.fetch("module:41:slot:2")[:effective_value]
    assert_equal [
      { "skip_date_id" => 402, "date" => "2027-03-17", "effect_at" => "2027-03-17T05:00:00Z" }
    ], by_key.fetch("module:41:slot:2")[:causes]
    assert_equal [
      { "skip_date_id" => 402, "date" => "2027-03-17", "effect_at" => "2027-03-17T05:00:00Z" }
    ], by_key.fetch("lesson:411")[:causes]

    assert_equal "2027-03-22", by_key.fetch("module:41:slot:4")[:effective_value]
    assert_equal [
      { "skip_date_id" => 402, "date" => "2027-03-17", "effect_at" => "2027-03-19T05:00:00Z" }
    ], by_key.fetch("module:41:slot:4")[:causes]
    assert_equal [
      { "skip_date_id" => 402, "date" => "2027-03-17", "effect_at" => "2027-03-20T22:00:00Z" }
    ], by_key.fetch("module:41:week:1:close")[:causes]
  end

  test "cross-module attribution drops redundant upstream tie-causes while preserving overdetermined causes" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 15), end_date: Date.new(2027, 4, 30))

    # Case A: Asymmetric redundant causes across two tied parallel prior modules.
    mod_a = build_module(
      id: 50, name: "Mod A", position: 0, schedule_days: "mwf",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 501, module_id: 50, release_day: 0) ]
    )
    mod_b = build_module(
      id: 51, name: "Mod B", position: 1, schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 511, module_id: 51, release_day: 0) ]
    )
    mod_c = build_module(
      id: 52, name: "Mod C", position: 2, schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 521, module_id: 52, release_day: 1) ]
    )
    asym = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod_a, mod_b, mod_c ],
      skip_dates: [
        LearningDateProjector::SkipDateInput.new(id: 501, cohort_id: nil, skip_on: Date.new(2027, 3, 15)),
        LearningDateProjector::SkipDateInput.new(id: 502, cohort_id: nil, skip_on: Date.new(2027, 3, 16)),
        LearningDateProjector::SkipDateInput.new(id: 503, cohort_id: nil, skip_on: Date.new(2027, 3, 17)),
        LearningDateProjector::SkipDateInput.new(id: 504, cohort_id: nil, skip_on: Date.new(2027, 3, 18))
      ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call
    assert_empty asym[:conflicts]
    asym_by_key = asym[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal "2027-03-22", asym_by_key.fetch("module:52:slot:1")[:effective_value]
    assert_equal [
      { "skip_date_id" => 501, "date" => "2027-03-15", "effect_at" => "2027-03-19T05:00:00Z" },
      { "skip_date_id" => 503, "date" => "2027-03-17", "effect_at" => "2027-03-19T05:00:00Z" }
    ], asym_by_key.fetch("module:52:slot:1")[:causes]

    # Case B: Symmetric overdetermination (neither Mon 15 nor Tue 16 is a direct skip of MWF Mod 2,
    # and either alone moves Mod 2 Wed 17 -> Fri 19). Both causes stay recorded with displaced Wed 17 midnight.
    mod_d = build_module(
      id: 53, name: "Mod D", position: 0, schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [
        build_lesson(id: 531, module_id: 53, release_day: 0),
        build_lesson(id: 532, module_id: 53, release_day: 1)
      ]
    )
    mod_e = build_module(
      id: 54, name: "Mod E", position: 1, schedule_days: "mwf",
      nominal_start_date: Date.new(2027, 3, 15),
      lessons: [ build_lesson(id: 541, module_id: 54, release_day: 2) ]
    )
    overdet = LearningDateProjector.new(
      cohort: cohort,
      modules: [ mod_d, mod_e ],
      skip_dates: [
        LearningDateProjector::SkipDateInput.new(id: 501, cohort_id: nil, skip_on: Date.new(2027, 3, 15)),
        LearningDateProjector::SkipDateInput.new(id: 502, cohort_id: nil, skip_on: Date.new(2027, 3, 16))
      ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call
    overdet_by_key = overdet[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal "2027-03-19", overdet_by_key.fetch("module:54:slot:2")[:effective_value]
    assert_equal [
      { "skip_date_id" => 501, "date" => "2027-03-15", "effect_at" => "2027-03-17T05:00:00Z" },
      { "skip_date_id" => 502, "date" => "2027-03-16", "effect_at" => "2027-03-17T05:00:00Z" }
    ], overdet_by_key.fetch("module:54:slot:2")[:causes]
  end

  test "shifted Chicago weekly closes landing in DST spring-forward gap resolve to first valid instant with dst_gap warning and exact causes" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 8), end_date: Date.new(2027, 4, 30))
    # Nominal close: Sat 2027-03-13 02:30:00 CST (UTC-6) = 2027-03-13T08:30:00Z.
    # America/Chicago springs forward on Sun 2027-03-14 from 02:00 CST to 03:00 CDT (08:00:00Z).
    nominal_close = Time.utc(2027, 3, 13, 8, 30, 0)

    # 1. Direct holiday on Saturday Mar 13 shifts the close +1 day into Sunday's 02:00-03:00 gap.
    direct_mod = build_module(
      id: 60, name: "Spring Gap Direct",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 8),
      lessons: [ build_lesson(id: 601, module_id: 60, release_day: 0) ],
      submission_windows: [ build_window(id: 602, module_id: 60, week_number: 1, submissions_close_at: nominal_close) ]
    )
    direct_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ direct_mod ],
      skip_dates: [ LearningDateProjector::SkipDateInput.new(id: 601, cohort_id: nil, skip_on: Date.new(2027, 3, 13)) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call

    direct_window = direct_result[:modules].sole[:submission_windows].sole
    assert_equal "2027-03-14T08:00:00Z", direct_window[:effective_close_at]
    assert direct_window[:changed]
    assert_not direct_window[:shortened]
    direct_adj = direct_result[:adjustments].find { |a| a[:schedule_item_key] == "module:60:week:1:close" }
    assert_equal "2027-03-14T08:00:00Z", direct_adj[:effective_value]
    assert_equal [
      { "skip_date_id" => 601, "date" => "2027-03-13", "effect_at" => "2027-03-13T08:30:00Z" }
    ], direct_adj[:causes]
    gap_conflict = direct_result[:conflicts].find { |c| c[:code] == "dst_gap" }
    assert gap_conflict
    assert_equal "warning", gap_conflict[:severity]
    assert_equal "2027-03-14", gap_conflict[:date]
    assert_equal "2027-03-14T08:00:00Z", gap_conflict[:conflicting_date]

    # 1b. Consecutive Sat Mar 13 + Sun Mar 14 holidays push close to Mon Mar 15 02:30 CDT (07:30Z);
    # Sun Mar 14's effect_at uses the same DST spring-forward gap resolution (Sun 03:00 CDT = 08:00:00Z).
    chain_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ direct_mod ],
      skip_dates: [
        LearningDateProjector::SkipDateInput.new(id: 601, cohort_id: nil, skip_on: Date.new(2027, 3, 13)),
        LearningDateProjector::SkipDateInput.new(id: 602, cohort_id: nil, skip_on: Date.new(2027, 3, 14))
      ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call
    chain_adj = chain_result[:adjustments].find { |a| a[:schedule_item_key] == "module:60:week:1:close" }
    assert_equal "2027-03-15T07:30:00Z", chain_adj[:effective_value]
    assert_equal [
      { "skip_date_id" => 601, "date" => "2027-03-13", "effect_at" => "2027-03-13T08:30:00Z" },
      { "skip_date_id" => 602, "date" => "2027-03-14", "effect_at" => "2027-03-14T08:00:00Z" }
    ], chain_adj[:causes]

    # 2. Lesson shift delay (+1 day from Thu Mar 11 -> Fri Mar 12) pushes Sat 02:30 CST close into the same Sun gap.
    delayed_mod = build_module(
      id: 61, name: "Spring Gap Delayed",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 3, 8),
      lessons: [ build_lesson(id: 611, module_id: 61, release_day: 3) ], # Thu Mar 11
      submission_windows: [ build_window(id: 612, module_id: 61, week_number: 1, submissions_close_at: nominal_close) ]
    )
    delayed_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ delayed_mod ],
      skip_dates: [ LearningDateProjector::SkipDateInput.new(id: 603, cohort_id: nil, skip_on: Date.new(2027, 3, 11)) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call

    delayed_adj = delayed_result[:adjustments].find { |a| a[:schedule_item_key] == "module:61:week:1:close" }
    assert_equal "2027-03-14T08:00:00Z", delayed_adj[:effective_value]
    assert_equal [
      { "skip_date_id" => 603, "date" => "2027-03-11", "effect_at" => "2027-03-13T08:30:00Z" }
    ], delayed_adj[:causes]
    assert_equal 1, delayed_result[:conflicts].count { |c| c[:code] == "dst_gap" }
  end

  test "shifted Chicago weekly closes landing in DST fall-back overlap resolve to earlier instant with exact causes" do
    cohort = build_cohort(start_date: Date.new(2027, 11, 1), end_date: Date.new(2027, 12, 15))
    # America/Chicago falls back on Sun 2027-11-07 (01:00-02:00 occurs twice: CDT UTC-5 then CST UTC-6).
    # Earlier instant for 01:30 on 2027-11-07 is 01:30 CDT = 2027-11-07T06:30:00Z.

    # 1. Direct holiday on Saturday Nov 6 shifts Sat 2027-11-06 01:30 CDT (06:30Z) onto Sun Nov 7 01:30 overlap.
    sat_close = Time.utc(2027, 11, 6, 6, 30, 0)
    direct_mod = build_module(
      id: 70, name: "Fall Overlap Direct",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 11, 1),
      lessons: [ build_lesson(id: 701, module_id: 70, release_day: 0) ],
      submission_windows: [ build_window(id: 702, module_id: 70, week_number: 1, submissions_close_at: sat_close) ]
    )
    direct_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ direct_mod ],
      skip_dates: [ LearningDateProjector::SkipDateInput.new(id: 701, cohort_id: nil, skip_on: Date.new(2027, 11, 6)) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 10, 15, 12, 0, 0)
    ).call

    direct_window = direct_result[:modules].sole[:submission_windows].sole
    assert_equal "2027-11-07T06:30:00Z", direct_window[:effective_close_at]
    assert direct_window[:changed]
    assert_not direct_window[:shortened]
    assert_empty direct_result[:conflicts]
    direct_adj = direct_result[:adjustments].find { |a| a[:schedule_item_key] == "module:70:week:1:close" }
    assert_equal "2027-11-07T06:30:00Z", direct_adj[:effective_value]
    assert_equal [
      { "skip_date_id" => 701, "date" => "2027-11-06", "effect_at" => "2027-11-06T06:30:00Z" }
    ], direct_adj[:causes]

    # 1b. Consecutive Sat Nov 6 + Sun Nov 7 holidays push close to Mon Nov 8 01:30 CST (07:30Z);
    # Sun Nov 7's effect_at resolves deterministically to the earlier overlap instant (06:30:00Z).
    chain_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ direct_mod ],
      skip_dates: [
        LearningDateProjector::SkipDateInput.new(id: 701, cohort_id: nil, skip_on: Date.new(2027, 11, 6)),
        LearningDateProjector::SkipDateInput.new(id: 702, cohort_id: nil, skip_on: Date.new(2027, 11, 7))
      ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 10, 15, 12, 0, 0)
    ).call
    chain_adj = chain_result[:adjustments].find { |a| a[:schedule_item_key] == "module:70:week:1:close" }
    assert_equal "2027-11-08T07:30:00Z", chain_adj[:effective_value]
    assert_equal [
      { "skip_date_id" => 701, "date" => "2027-11-06", "effect_at" => "2027-11-06T06:30:00Z" },
      { "skip_date_id" => 702, "date" => "2027-11-07", "effect_at" => "2027-11-07T06:30:00Z" }
    ], chain_adj[:causes]

    # 2. Lesson shift delay (+3 days from Fri Nov 5 -> Mon Nov 8) pushes Thu Nov 4 01:30 CDT (06:30Z) close onto Sun Nov 7 overlap.
    thu_close = Time.utc(2027, 11, 4, 6, 30, 0)
    delayed_mod = build_module(
      id: 71, name: "Fall Overlap Delayed",
      schedule_days: "weekdays",
      nominal_start_date: Date.new(2027, 11, 1),
      lessons: [ build_lesson(id: 711, module_id: 71, release_day: 4) ], # Fri Nov 5
      submission_windows: [ build_window(id: 712, module_id: 71, week_number: 1, submissions_close_at: thu_close) ]
    )
    delayed_result = LearningDateProjector.new(
      cohort: cohort,
      modules: [ delayed_mod ],
      skip_dates: [ LearningDateProjector::SkipDateInput.new(id: 703, cohort_id: nil, skip_on: Date.new(2027, 11, 5)) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 10, 15, 12, 0, 0)
    ).call

    assert_empty delayed_result[:conflicts]
    delayed_adj = delayed_result[:adjustments].find { |a| a[:schedule_item_key] == "module:71:week:1:close" }
    assert_equal "2027-11-07T06:30:00Z", delayed_adj[:effective_value]
    assert_equal [
      { "skip_date_id" => 703, "date" => "2027-11-05", "effect_at" => "2027-11-04T06:30:00Z" }
    ], delayed_adj[:causes]
  end
end
