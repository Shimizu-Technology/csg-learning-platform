require "test_helper"

class VideoSegmentSetTest < ActiveSupport::TestCase
  test "normalizes and sorts recording sections" do
    assert_equal [
      { "label" => "Schema planning", "start_seconds" => 12, "end_seconds" => 95, "required" => true },
      { "label" => "Optional review", "start_seconds" => 120, "end_seconds" => 180, "required" => false }
    ], VideoSegmentSet.normalize([
      { label: " Optional review ", start_seconds: "120", end_seconds: "180", required: false },
      { label: "Schema planning", start_seconds: 12, end_seconds: 95 }
    ])
  end

  test "rejects invalid recording sections" do
    error = assert_raises(ArgumentError) do
      VideoSegmentSet.normalize([ { label: "Broken", start_seconds: 10, end_seconds: 10 } ])
    end

    assert_equal "Recording section 1 must end after it starts", error.message
  end

  test "preserves source order when sections share the same start_seconds" do
    normalized = VideoSegmentSet.normalize_for_authoring([
      { label: "Core walkthrough", start_seconds: 30, end_seconds: 120, required: true },
      { label: "Optional context", start_seconds: 30, end_seconds: 120, required: false }
    ])

    assert_equal [ "Core walkthrough", "Optional context" ], normalized.map { |s| s["label"] }
    assert_equal [ true, false ], normalized.map { |s| s["required"] }
  end
end
