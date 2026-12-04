require "test_helper"

class CohortEmails::PhaseBindingValidatorTest < ActiveSupport::TestCase
  setup do
    school = School.create!(name: "Calendar School", slug: "calendar-school", time_zone: "America/Chicago")
    curriculum = Curriculum.create!(school_id: school.id, name: "Calendar curriculum")
    @mod = curriculum.modules.create!(name: "Tuesday and Thursday", position: 0, day_offset: 0, schedule_days: "tth")
    @cohort = Cohort.create!(school_id: school.id, curriculum: curriculum, name: "Calendar cohort", start_date: Date.new(2026, 12, 7))
    @context = SchoolContext.new(user_id: nil, school_id: school.id, school_slug: school.slug, membership_id: nil, state: "active", role: "admin")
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

  private

  def resolve
    CohortEmails::PhaseBindingValidator.new(@cohort, @bindings, context: @context).call
  end
end
