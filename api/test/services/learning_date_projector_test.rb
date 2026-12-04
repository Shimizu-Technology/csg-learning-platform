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

  test "overlapping modules report blocking impossible_order conflict when a holiday inverts their start order" do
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
      skip_dates: [ Date.new(2027, 3, 15) ], # Mon Mar 15 -> Module 1 starts Wed Mar 17 while Module 2 starts Tue Mar 16
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 12, 0, 0)
    ).call

    m1, m2 = result[:modules]
    assert_equal "2027-03-17", m1[:effective_first_slot_date]
    assert_equal "2027-03-16", m2[:effective_first_slot_date]
    conflict = result[:conflicts].find { |c| c[:code] == "impossible_order" }
    assert conflict, "expected impossible_order conflict when overlapping modules start out of order"
    assert_equal "blocking", conflict[:severity]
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

  test "projector records exact caused_by_skip_dates for slots, cascades, cross-module pushes, weekly closes, and frozen facts" do
    cohort = build_cohort(start_date: Date.new(2027, 3, 8))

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
      skip_dates: [ Date.new(2027, 3, 12), Date.new(2027, 3, 13) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 11, 18, 0, 0)
    ).call
    weekdays_by_key = weekdays_result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [ Date.new(2027, 3, 12) ], weekdays_by_key.fetch("module:20:slot:4")[:caused_by_skip_dates]
    assert_equal [ Date.new(2027, 3, 12) ], weekdays_by_key.fetch("lesson:201")[:caused_by_skip_dates]

    # 2. weekdays_sat module: Saturday IS an eligible teaching day, so both Friday and Saturday are causes.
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
      skip_dates: [ Date.new(2027, 3, 12), Date.new(2027, 3, 13) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 11, 18, 0, 0)
    ).call
    sat_by_key = sat_result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [ Date.new(2027, 3, 12), Date.new(2027, 3, 13) ], sat_by_key.fetch("module:21:slot:4")[:caused_by_skip_dates]
    assert_equal [ Date.new(2027, 3, 12), Date.new(2027, 3, 13) ], sat_by_key.fetch("lesson:211")[:caused_by_skip_dates]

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
      skip_dates: [ Date.new(2027, 3, 8), Date.new(2027, 3, 9) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 1, 18, 0, 0)
    ).call
    mwf_by_key = mwf_result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [ Date.new(2027, 3, 8) ], mwf_by_key.fetch("module:22:slot:0")[:caused_by_skip_dates]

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
      skip_dates: [ Date.new(2027, 3, 12), Date.new(2027, 3, 16) ],
      existing_adjustments: {},
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 11, 18, 0, 0)
    ).call
    cascade_by_key = cascade_result[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [ Date.new(2027, 3, 12) ], cascade_by_key.fetch("module:23:slot:4")[:caused_by_skip_dates]
    assert_equal [ Date.new(2027, 3, 12), Date.new(2027, 3, 16) ], cascade_by_key.fetch("module:23:week:1:close")[:caused_by_skip_dates]
    # Module B's Monday Mar 15 slot is pushed by Module A's Friday shift (Mar 12) onto Tuesday Mar 16, which is also skipped -> Wed Mar 17.
    assert_equal "2027-03-17", cascade_by_key.fetch("module:24:slot:0")[:effective_value]
    assert_equal [ Date.new(2027, 3, 12), Date.new(2027, 3, 16) ], cascade_by_key.fetch("module:24:slot:0")[:caused_by_skip_dates]

    # 5. Re-publishing after freeze preserves stored causes; reverting a future shift clears causes.
    frozen_fact = CohortLearningDateLookup::Fact.new(
      schedule_item_key: "module:21:slot:4",
      nominal_value: "2027-03-12",
      effective_value: "2027-03-15",
      frozen_at: nil,
      caused_by_skip_dates: [ Date.new(2027, 3, 12), Date.new(2027, 3, 13) ]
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
      skip_dates: [ Date.new(2027, 3, 12), Date.new(2027, 3, 13) ],
      existing_adjustments: { "module:21:slot:4" => frozen_fact },
      school_time_zone: "America/Chicago",
      evaluated_at: Time.utc(2027, 3, 16, 18, 0, 0)
    ).call
    frozen_by_key = frozen_republish[:adjustments].index_by { |a| a[:schedule_item_key] }
    assert_equal [ Date.new(2027, 3, 12), Date.new(2027, 3, 13) ], frozen_by_key.fetch("module:21:slot:4")[:caused_by_skip_dates]

    # Removing future holidays before Mar 12 reverts slot to nominal and clears caused_by_skip_dates.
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
    assert_equal [], reverted_by_key.fetch("module:21:slot:4")[:caused_by_skip_dates]
  end
end
