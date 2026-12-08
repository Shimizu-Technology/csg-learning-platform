require "test_helper"

# The request's code field: one shape for a paste and a Hafa Code hand-off,
# with the design note's bounds (6.2), counted in code points.
class StudyHelper::StudentCodeTest < ActiveSupport::TestCase
  test "no code field is no code" do
    assert_equal [ nil, nil ], StudyHelper::StudentCode.parse(nil)
  end

  test "bounds count code points, so the browser's UTF-16 count is never under the server's" do
    code, refusal = parse(paste("🐍" * StudyHelper::StudentCode::CODE_MAX))
    assert_nil refusal
    assert_equal StudyHelper::StudentCode::CODE_MAX, code.files.sole["content"].length
    assert_equal [ nil, "code_too_long" ], parse(paste("🐍" * (StudyHelper::StudentCode::CODE_MAX + 1)))
  end

  test "a hand-off is held to eight files, the total, the path length and the output length" do
    file = ->(index, content = "x = 1") { { "path" => "f#{index}.py", "content" => content } }
    assert_nil parse(handoff(Array.new(8) { |index| file.(index) })).last
    assert_equal "code_too_long", parse(handoff(Array.new(9) { |index| file.(index) })).last
    assert_equal "code_too_long", parse(handoff([ file.(0, "x" * 4_001), file.(1, "y" * 4_000) ])).last
    assert_nil parse(handoff([ file.(0, "x" * 8_000) ])).last, "one file may use the whole total"
    assert_equal "code_too_long", parse(handoff([ { "path" => "#{'d/' * 50}a.py", "content" => "" } ])).last
    assert_equal "code_too_long", parse(handoff([ file.(0) ], run: { "at" => nil, "status" => "ok", "output" => "z" * 3_001 })).last
    assert_equal "invalid_request", parse(handoff([ { "path" => "a\tb.py", "content" => "" } ])).last
    assert_equal "invalid_request", parse(handoff([ file.(0), file.(0) ])).last, "each path once"
    assert_equal "invalid_request", parse(handoff([ file.(0) ], run: { "at" => nil, "status" => "crashed", "output" => "" })).last
  end

  test "a screened card keeps the redacted text and where each redaction was" do
    code, = parse(handoff([ { "path" => "main.py", "content" => "print(1)" } ], run: { "at" => "2026-12-07T01:00:00Z", "status" => "ok", "output" => "1" }))
    assert_equal %w[path:0 file:main.py output], code.segments.map { |segment| segment[:id] }
    card = code.card({ "path:0" => "main.py", "file:main.py" => "print([REDACTED_URL])", "output" => "1" }, [ { "segment_id" => "file:main.py" } ])
    assert_equal [ { "path" => "main.py", "content" => "print([REDACTED_URL])" } ], card["files"]
    assert_equal({ "at" => "2026-12-07T01:00:00Z", "status" => "ok", "output" => "1" }, card["run"])
    assert_equal StudyHelper::StudentCode.files_digest(card["files"]), card["digest"]
  end

  test "a run's time is an ISO 8601 time with its offset, kept as UTC, or null" do
    at = ->(value) { parse(handoff([ { "path" => "main.py", "content" => "print(1)" } ], run: { "at" => value, "status" => "ok", "output" => "1" })) }
    {
      "2026-12-07T01:00:00Z" => "2026-12-07T01:00:00Z",
      "2026-12-07T01:00:00.123Z" => "2026-12-07T01:00:00Z",
      "2026-12-07T11:00:00+10:00" => "2026-12-07T01:00:00Z",
      nil => nil
    }.each do |sent, kept|
      code, refusal = at.(sent)
      assert_nil refusal, sent.inspect
      card = code.card({ "path:0" => "main.py", "file:main.py" => "print(1)", "output" => "1" }, [])
      assert_equal [ kept, kept ], [ code.run["at"], card.dig("run", "at") ], sent.inspect
    end
    [ "ana.cruz@example.test", "user_2abcDEF", "2026-12-07", "2026-13-07T01:00:00Z", "2026-12-07T01:00:00", "2026-12-07T01:00:00Z x",
      "2026-12-07T01:00:00.#{'1' * 30}Z", 1_765_069_200, {} ].each do |sent|
      assert_equal [ nil, "invalid_request" ], at.(sent), sent.inspect
    end
  end

  private

  def parse(raw) = StudyHelper::StudentCode.parse(raw)

  def paste(content) = { "source" => "paste", "files" => [ { "path" => "pasted", "content" => content } ], "run" => nil }

  def handoff(files, run: nil) = { "source" => "handoff", "files" => files, "run" => run }
end
