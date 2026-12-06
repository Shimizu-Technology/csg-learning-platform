require "test_helper"

class Ai::CohortOptInGateTest < ActiveSupport::TestCase
  setup do
    @school = School.create!(slug: "gate-school-#{SecureRandom.hex(4)}", name: "Gate School", time_zone: "Pacific/Guam")
    @other_school = School.create!(slug: "other-gate-#{SecureRandom.hex(4)}", name: "Other School", time_zone: "America/Chicago")
    @curriculum = Curriculum.create!(name: "Gate Curriculum", school_id: @school.id)
    @cohort = Cohort.create!(
      name: "Gate Cohort",
      curriculum: @curriculum,
      school_id: @school.id,
      start_date: Date.current,
      status: :active
    )
    Ai::CohortOptInGate.reset!
  end

  teardown do
    Ai::CohortOptInGate.reset!
  end

  test "passes by default for recognized features when cohort belongs to school" do
    Ai::Features::KEYS.each do |feature_key|
      assert_equal true, Ai::CohortOptInGate.validate!(feature_key: feature_key, cohort: @cohort, school_id: @school.id)
    end
  end

  test "raises UnknownFeatureError for unrecognized feature key" do
    assert_raises(Ai::UnknownFeatureError) do
      Ai::CohortOptInGate.validate!(feature_key: "unknown_feature", cohort: @cohort, school_id: @school.id)
    end

    assert_raises(Ai::UnknownFeatureError) do
      Ai::CohortOptInGate.register("unknown_feature", ->(**) { true })
    end
  end

  test "rejects cohort that does not belong to school" do
    error = assert_raises(Ai::CohortOptInGate::RejectedError) do
      Ai::CohortOptInGate.validate!(feature_key: "grading", cohort: @cohort, school_id: @other_school.id)
    end
    assert_kind_of ArgumentError, error
    assert_match(/does not belong/, error.message)
  end

  test "enforces registered callable that raises or returns false" do
    Ai::CohortOptInGate.register("study_helper") do |cohort:, school_id:|
      raise ArgumentError, "Course version gate has not passed for cohort #{cohort.id} in school #{school_id}"
    end

    assert Ai::CohortOptInGate.registered?("study_helper")
    error = assert_raises(ArgumentError) do
      Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id)
    end
    assert_match(/Course version gate has not passed/, error.message)
    assert_equal true, Ai::CohortOptInGate.validate!(feature_key: "grading", cohort: @cohort, school_id: @school.id)

    Ai::CohortOptInGate.register("study_helper", ->(cohort:, school_id:) { cohort.id == -1 && school_id == -1 })
    assert_raises(Ai::CohortOptInGate::RejectedError) do
      Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id)
    end
  end

  test "passes feature_key when registered gate accepts it and restores default after unregister" do
    observed = nil
    Ai::CohortOptInGate.register("grading") do |feature_key:, cohort:, school_id:|
      observed = [ feature_key, cohort.id, school_id ]
      true
    end

    assert_equal true, Ai::CohortOptInGate.validate!(feature_key: :grading, cohort: @cohort, school_id: @school.id)
    assert_equal [ "grading", @cohort.id, @school.id ], observed

    Ai::CohortOptInGate.unregister("grading")
    refute Ai::CohortOptInGate.registered?("grading")
    assert_equal true, Ai::CohortOptInGate.validate!(feature_key: "grading", cohort: @cohort, school_id: @school.id)
  end
end
