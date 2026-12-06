require "test_helper"

class Ai::ProcessSlotTest < ActiveSupport::TestCase
  setup do
    Ai::ProcessSlot.reset!
  end

  teardown do
    Ai::ProcessSlot.reset!
  end

  test "enforces single nonblocking slot across features before DB reservation and tracks feature telemetry" do
    entered = Queue.new
    release_gate = Queue.new

    holder = Thread.new do
      Ai::ProcessSlot.with_slot(feature_key: "grading") do
        entered << true
        release_gate.pop
        :completed
      end
    end

    entered.pop

    # Second call from study_helper returns :busy immediately without blocking or touching the DB
    busy_result = Ai::ProcessSlot.with_slot(feature_key: "study_helper") do
      flunk "block must not execute while process slot is occupied"
    end

    assert busy_result.busy?
    assert_not busy_result.acquired?
    assert_equal "study_helper", busy_result.feature_key
    assert_equal "grading", busy_result.active_feature

    stats_during = Ai::ProcessSlot.stats
    assert_equal 1, stats_during[:active_count]
    assert_equal 1, stats_during[:acquired_by_feature]["grading"]
    assert_equal 1, stats_during[:busy_by_feature]["study_helper"]

    release_gate << true
    holder_result = holder.value
    assert holder_result.acquired?
    assert_equal :completed, holder_result.value

    # Slot is now released and available for study_helper
    second = Ai::ProcessSlot.with_slot(feature_key: "study_helper") { :helper_ok }
    assert second.acquired?
    assert_equal :helper_ok, second.value
    assert_equal 0, Ai::ProcessSlot.stats[:active_count]
  end

  test "releases slot in ensure even when block raises and rejects unknown features" do
    assert_raises(RuntimeError) do
      Ai::ProcessSlot.with_slot(feature_key: "grading") { raise "boom" }
    end

    assert_equal 0, Ai::ProcessSlot.stats[:active_count]
    after = Ai::ProcessSlot.with_slot(feature_key: "grading") { :recovered }
    assert after.acquired?
    assert_equal :recovered, after.value

    assert_raises(Ai::UnknownFeatureError) do
      Ai::ProcessSlot.with_slot(feature_key: "bogus") { :never }
    end
  end
end
