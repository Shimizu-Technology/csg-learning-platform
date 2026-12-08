require "test_helper"

class Ai::PricingTest < ActiveSupport::TestCase
  test "calculates exact rational ceiling once per category without per-token over-rounding" do
    # Standard input ($2/M) + output ($10/M): 8,000 in / 1,000 out = $0.026 = 26,000 microdollars
    assert_equal 26_000, Ai::Pricing.calculate_microdollars(
      input_tokens: 8_000,
      output_tokens: 1_000,
      version: "sonnet_5_5_v1",
      model_id: "claude-sonnet-5-5"
    )

    # Cache write ($2.50/M = 5/2 microdollars/token): ceiling ONCE per category
    assert_equal 3, Ai::Pricing.calculate_microdollars(input_tokens: 0, output_tokens: 0, cache_write_tokens: 1)
    assert_equal 5, Ai::Pricing.calculate_microdollars(input_tokens: 0, output_tokens: 0, cache_write_tokens: 2)
    assert_equal 8, Ai::Pricing.calculate_microdollars(input_tokens: 0, output_tokens: 0, cache_write_tokens: 3)

    # Cache read ($0.20/M = 1/5 microdollars/token): ceiling ONCE per category
    assert_equal 1, Ai::Pricing.calculate_microdollars(input_tokens: 0, output_tokens: 0, cache_read_tokens: 1)
    assert_equal 1, Ai::Pricing.calculate_microdollars(input_tokens: 0, output_tokens: 0, cache_read_tokens: 5)
    assert_equal 2, Ai::Pricing.calculate_microdollars(input_tokens: 0, output_tokens: 0, cache_read_tokens: 6)

    # Combined multi-category rounding (each category ceiled once, then summed)
    # input: 10*2 = 20, output: 5*10 = 50, cache_write: ceil(3*5/2) = 8, cache_read: ceil(7*1/5) = 2 => 80
    assert_equal 80, Ai::Pricing.calculate_microdollars(
      input_tokens: 10,
      output_tokens: 5,
      cache_write_tokens: 3,
      cache_read_tokens: 7
    )
  end

  test "computes worst-case reservation microdollars for grading and study_helper" do
    assert_equal 26_000, Ai::Pricing.worst_case_microdollars(feature_key: "grading")
    # study_helper at its input ceiling (Ai::Features::TOKEN_LIMITS, 25,000 estimate units, spec S4) and 700 output:
    # 25,000*2 + 700*10 = 50,000 + 7,000 = 57,000
    assert_equal 57_000, Ai::Pricing.worst_case_microdollars(feature_key: "study_helper")

    # With 2,000 cache-write prefix tokens on grading: 6,000*2 + 2,000*2.5 + 1,000*10 = 12,000 + 5,000 + 10,000 = 27,000
    assert_equal 27_000, Ai::Pricing.worst_case_microdollars(feature_key: "grading", cache_write_tokens: 2_000)
  end

  test "fails closed on missing price schedule or model mismatch" do
    assert_raises(Ai::PricingUnavailableError) do
      Ai::Pricing.calculate_microdollars(input_tokens: 100, output_tokens: 50, version: "unknown_v99")
    end

    assert_raises(Ai::PricingUnavailableError) do
      Ai::Pricing.calculate_microdollars(input_tokens: 100, output_tokens: 50, version: "sonnet_5_5_v1", model_id: "claude-opus-4")
    end

    assert_raises(Ai::UnknownFeatureError) do
      Ai::Pricing.worst_case_microdollars(feature_key: "unsupported_feature")
    end
  end
end
