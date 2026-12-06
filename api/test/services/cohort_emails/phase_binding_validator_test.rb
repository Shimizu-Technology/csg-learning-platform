require "test_helper"
require_relative "../../support/query_counter"

class CohortEmails::PhaseBindingValidatorTest < ActiveSupport::TestCase
  include QueryCounter

  setup do
    @school = School.create!(name: "Calendar School", slug: "calendar-school", time_zone: "America/Chicago")
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Calendar curriculum")
    @mod = @curriculum.modules.create!(name: "Tuesday and Thursday", position: 0, day_offset: 0, schedule_days: "tth")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Calendar cohort", start_date: Date.new(2026, 12, 7))
    @context = SchoolContext.new(user_id: nil, school_id: @school.id, school_slug: @school.slug, membership_id: nil, state: "active", role: "admin")
    @bindings = { "live" => { "label" => "Live", "start_anchor" => { "kind" => "module_start", "module_id" => @mod.id },
      "end_anchor" => { "kind" => "module_end", "module_id" => @mod.id } } }
  end

  test "a module start resolves even when its release window has no teaching days" do
    [ 0, 1 ].each do |total_days|
      @mod.update!(total_days: total_days)

      result = resolve

      assert_equal({ start_date: Date.new(2026, 12, 8), end_date: nil }, result.fetch(:resolved_phases).fetch("live"))
      assert_equal [ [ "phase_bindings.live.end_anchor", "unresolved_anchor" ] ],
        result.fetch(:validation_errors).map { |issue| issue.values_at(:path, :code) }
    end
  end

  test "a module end uses the last teaching day in its release window" do
    @mod.update!(total_days: 4)

    result = resolve

    assert_equal({ start_date: Date.new(2026, 12, 8), end_date: Date.new(2026, 12, 10) }, result.fetch(:resolved_phases).fetch("live"))
    assert_empty result.fetch(:validation_errors)
  end

  test "module anchors read published effective teaching slots even when learning_skip_dates is off" do
    @mod.update!(schedule_days: "weekdays")
    @mod.lessons.create!(school_id: @school.id, curriculum_id: @curriculum.id, title: "Day 1", release_day: 0, position: 0, published: true)
    @mod.lessons.create!(school_id: @school.id, curriculum_id: @curriculum.id, title: "Day 3", release_day: 2, position: 1, published: true)
    setting = SchoolSetting.create!(school_id: @school.id, features: { "learning_skip_dates" => false })
    @cohort.cohort_learning_date_adjustments.create!(
      school: @school,
      schedule_item_key: CohortLearningDateAdjustment.module_slot_key(@mod.id, 0),
      nominal_value: "2026-12-07",
      effective_value: "2026-12-08",
      frozen_at: Time.utc(2026, 12, 8, 6)
    )
    @cohort.cohort_learning_date_adjustments.create!(
      school: @school,
      schedule_item_key: CohortLearningDateAdjustment.module_slot_key(@mod.id, 2),
      nominal_value: "2026-12-09",
      effective_value: "2026-12-11"
    )

    assert_equal false, FeatureSwitches.for_setting(setting, school_id: @school.id, school_slug: @school.slug).fetch("learning_skip_dates")
    result = resolve

    assert_equal({ start_date: Date.new(2026, 12, 8), end_date: Date.new(2026, 12, 11) }, result.fetch(:resolved_phases).fetch("live"))
    assert_empty result.fetch(:validation_errors)
  end

  test "affected_date_boundaries isolates module_end changes from module_start and offset dependents" do
    bindings = {
      "live" => {
        "label" => "Live",
        "start_anchor" => { "kind" => "module_start", "module_id" => @mod.id },
        "end_anchor" => { "kind" => "module_end", "module_id" => @mod.id }
      },
      "from_start" => {
        "label" => "From Start",
        "start_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "live", "days" => 2 }
      },
      "from_end" => {
        "label" => "From End",
        "start_anchor" => { "kind" => "offset", "relative_to" => "phase_end", "phase_key" => "live", "days" => 1 }
      },
      "after_end" => {
        "label" => "After End",
        "start_anchor" => { "kind" => "offset", "relative_to" => "phase_start", "phase_key" => "from_end", "days" => 1 }
      }
    }
    validator = CohortEmails::PhaseBindingValidator.new(@cohort, bindings, context: @context)

    end_only = validator.affected_date_boundaries(changed_module_boundaries: [ [ @mod.id, "module_end" ] ])
    assert_equal Set[[ "live", "end_anchor" ], [ "from_end", "start_anchor" ], [ "after_end", "start_anchor" ]], end_only

    start_only = validator.affected_date_boundaries(changed_module_boundaries: [ [ @mod.id, "module_start" ] ])
    assert_equal Set[[ "live", "start_anchor" ], [ "from_start", "start_anchor" ]], start_only

    coarse = validator.affected_date_boundaries([ @mod.id ])
    assert_equal end_only | start_only, coarse
  end

  test "module slot loading is batched and does not grow with bound module count" do
    modules = Array.new(6) do |index|
      mod = @curriculum.modules.create!(name: "Module #{index}", position: index + 1, day_offset: index * 7, schedule_days: "weekdays")
      mod.lessons.create!(school_id: @school.id, curriculum_id: @curriculum.id, title: "L#{index}", release_day: 0, position: 0, published: true)
      mod
    end
    @cohort.update!(content_defaults: nil)
    small_bindings = modules.first(2).each_with_index.to_h do |mod, idx|
      [ "p#{idx}", { "label" => "P#{idx}", "start_anchor" => { "kind" => "module_start", "module_id" => mod.id },
        "end_anchor" => { "kind" => "module_end", "module_id" => mod.id } } ]
    end
    large_bindings = modules.each_with_index.to_h do |mod, idx|
      [ "p#{idx}", { "label" => "P#{idx}", "start_anchor" => { "kind" => "module_start", "module_id" => mod.id },
        "end_anchor" => { "kind" => "module_end", "module_id" => mod.id } } ]
    end

    small_result = nil
    large_result = nil
    small_queries = capture_queries { small_result = CohortEmails::PhaseBindingValidator.new(@cohort, small_bindings, context: @context).call }
    large_queries = capture_queries { large_result = CohortEmails::PhaseBindingValidator.new(@cohort, large_bindings, context: @context).call }
    assert_empty small_result.fetch(:validation_errors)
    assert_empty large_result.fetch(:validation_errors)
    assert_equal small_queries.size, large_queries.size
    assert_equal 1, large_queries.count { |sql| sql.include?('FROM "cohort_learning_date_adjustments"') }
  end

  private

  def resolve
    CohortEmails::PhaseBindingValidator.new(@cohort, @bindings, context: @context).call
  end
end
