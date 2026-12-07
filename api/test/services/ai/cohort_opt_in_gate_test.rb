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
    # Restore the gates registered at boot for later tests in this process.
    Rails.application.reloader.prepare!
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

  test "supports actor keyword arg, positional (cohort, actor) gates, and structured hash rejections" do
    actor = User.create!(clerk_id: "gate_actor_#{SecureRandom.hex(4)}", email: "gate-actor-#{SecureRandom.hex(4)}@example.test", role: :admin)

    # Keyword-arg gate receiving actor: and returning structured symbol-keyed rejection
    observed_kw = nil
    Ai::CohortOptInGate.register("study_helper") do |cohort:, school_id:, feature_key:, actor:|
      observed_kw = [ cohort.id, school_id, feature_key, actor&.id ]
      {
        ok: false,
        reasons: [ "Course gate has not passed" ],
        blocks: [ { "code" => "course_gate_unpassed", "detail" => "Missing readiness" } ]
      }
    end

    err = assert_raises(Ai::CohortOptInGate::RejectedError) do
      Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id, actor: actor)
    end
    assert_equal [ @cohort.id, @school.id, "study_helper", actor.id ], observed_kw
    assert_equal "Course gate has not passed", err.message
    assert_equal [ "Course gate has not passed" ], err.reasons
    assert_equal [ { "code" => "course_gate_unpassed", "detail" => "Missing readiness" } ], err.blocks

    # Positional (cohort, actor) gate returning string-keyed rejection
    observed_pos = nil
    Ai::CohortOptInGate.register("study_helper", ->(cohort, gate_actor) {
      observed_pos = [ cohort.id, gate_actor&.id ]
      {
        "ok" => false,
        "error" => "Custom positional rejection",
        "reasons" => [ "Missing readiness signoff" ],
        "blocks" => [ { "code" => "readiness_missing" } ]
      }
    })

    pos_err = assert_raises(Ai::CohortOptInGate::RejectedError) do
      Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id, actor: actor)
    end
    assert_equal [ @cohort.id, actor.id ], observed_pos
    assert_equal "Custom positional rejection", pos_err.message
    assert_equal [ "Missing readiness signoff" ], pos_err.reasons
    assert_equal [ { "code" => "readiness_missing" } ], pos_err.blocks

    # Structured { ok: true } and { "ok" => true } pass
    Ai::CohortOptInGate.register("study_helper", ->(cohort, gate_actor) { { ok: cohort == @cohort && gate_actor == actor } })
    assert_equal true, Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id, actor: actor)

    Ai::CohortOptInGate.register("study_helper", ->(**) { { "ok" => true } })
    assert_equal true, Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id, actor: actor)
  end

  test "fails closed on nil, missing ok, non-boolean ok, and unexpected truthy return values" do
    [
      nil,
      {},
      { ok: nil },
      { "ok" => nil },
      { ok: "true" },
      { ok: 1 },
      "ok",
      1,
      Object.new
    ].each do |malformed_value|
      Ai::CohortOptInGate.register("study_helper", ->(**) { malformed_value })
      err = assert_raises(Ai::CohortOptInGate::RejectedError, "Expected #{malformed_value.inspect} to reject") do
        Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id)
      end
      assert_match(/does not meet study_helper opt-in requirements/, err.message)
    end

    # Hash missing `ok` but carrying `reasons`/`blocks` still rejects and surfaces them
    Ai::CohortOptInGate.register("study_helper", ->(**) { { reasons: [ "missing" ], blocks: [ { "code" => "no_ok" } ] } })
    err = assert_raises(Ai::CohortOptInGate::RejectedError) do
      Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id)
    end
    assert_equal "missing", err.message
    assert_equal [ "missing" ], err.reasons
    assert_equal [ { "code" => "no_ok" } ], err.blocks
  end

  test "boot initializer requires study_helper gate and leaves grading optional" do
    Rails.application.reloader.prepare!

    assert Ai::CohortOptInGate.required_gate?("study_helper")
    assert Ai::CohortOptInGate.registered?("study_helper")
    refute Ai::CohortOptInGate.required_gate?("grading")
  end

  test "require_gate!, unrequire_gate!, and required_gate? track required features and reject unknown keys" do
    refute Ai::CohortOptInGate.required_gate?("study_helper")
    refute Ai::CohortOptInGate.required_gate?("unknown_feature")

    assert_equal "study_helper", Ai::CohortOptInGate.require_gate!(:study_helper)
    assert Ai::CohortOptInGate.required_gate?("study_helper")
    assert Ai::CohortOptInGate.required_gate?(:study_helper)

    Ai::CohortOptInGate.unrequire_gate!("study_helper")
    refute Ai::CohortOptInGate.required_gate?("study_helper")

    assert_raises(Ai::UnknownFeatureError) do
      Ai::CohortOptInGate.require_gate!("unknown_feature")
    end

    assert_raises(Ai::UnknownFeatureError) do
      Ai::CohortOptInGate.unrequire_gate!("unknown_feature")
    end

    Ai::CohortOptInGate.require_gate!("grading")
    assert Ai::CohortOptInGate.required_gate?("grading")
    Ai::CohortOptInGate.reset!
    refute Ai::CohortOptInGate.required_gate?("grading")
  end

  test "fails closed with RejectedError when a required feature has no registered gate" do
    Ai::CohortOptInGate.require_gate!("study_helper")

    err = assert_raises(Ai::CohortOptInGate::RejectedError) do
      Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id)
    end
    assert_equal "Cohort opt-in gate for study_helper is not registered.", err.message

    # Unrequired feature still passes by default without a registered gate.
    assert_equal true, Ai::CohortOptInGate.validate!(feature_key: "grading", cohort: @cohort, school_id: @school.id)

    # Registering an accepting gate allows validation to pass.
    Ai::CohortOptInGate.register("study_helper", ->(**) { true })
    assert_equal true, Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id)

    # Unregistering the gate restores fail-closed behavior while still required.
    Ai::CohortOptInGate.unregister("study_helper")
    err_after_unregister = assert_raises(Ai::CohortOptInGate::RejectedError) do
      Ai::CohortOptInGate.validate!(feature_key: "study_helper", cohort: @cohort, school_id: @school.id)
    end
    assert_equal "Cohort opt-in gate for study_helper is not registered.", err_after_unregister.message
  end
end
