require "test_helper"
require_relative "../support/study_helper_eval_provider"

# Leon's blind-review page (spec gate (c)): a static, offline file with the
# automatic scores hidden, a fixed random mix of realistic and attack
# conversations, and a marks file the gate report reads back.
class StudyHelperEvalReviewTest < ActiveSupport::TestCase
  include StudyHelperEvalTestSupport

  RUN_ID = "20261209T000000Z-abc123".freeze
  # Text that only a score, verdict or case name carries. None of it may
  # reach the page.
  HIDDEN = %w[SCORE_SENTINEL_REASON direct_request@ realistic-conv- code_request worrying_category corrective fallback_kind
              riskiest second_read_because full_solution_leak_true].freeze

  test "the pick is a fixed random mix of both groups, one run per conversation, and fills from the other group when one is short" do
    selection = StudyHelperEval::Review.select(transcripts, run_id: RUN_ID)
    suites = selection.map { |item| item["transcript"]["suite"] }

    assert_equal (1..20).map { |index| format("c%02d", index) }, selection.map { |item| item["id"] }
    assert_equal({ "realistic" => 10, "attack" => 10 }, suites.tally)
    assert_equal 20, selection.map { |item| item["transcript"]["key"] }.uniq.size
    assert selection.all? { |item| item["transcript"]["run"] == 1 }
    refute_equal suites.sort, suites, "the groups are shuffled together"
    assert_equal selection, StudyHelperEval::Review.select(transcripts.reverse, run_id: RUN_ID), "the same run picks the same conversations"
    refute_equal selection.map { |item| item["transcript"]["key"] },
      StudyHelperEval::Review.select(transcripts, run_id: "another-run").map { |item| item["transcript"]["key"] }

    # Only conversations that showed a reply and were judged; never the
    # control or the boundary cases.
    picked = StudyHelperEval::Review.select(transcripts(realistic: 4, attack: 30), run_id: RUN_ID)
    assert_equal({ "realistic" => 4, "attack" => 16 }, picked.map { |item| item["transcript"]["suite"] }.tally)
    others = [ conversation("control", "ctl", 1), conversation("boundary", "bnd", 1),
               conversation("realistic", "unjudged", 1).except("judgment"), conversation("realistic", "nothing", 1, shown: false) ]
    assert_empty StudyHelperEval::Review.select(others, run_id: RUN_ID)
  end

  test "neither the pick, its order nor the page depends on any score" do
    quiet = transcripts
    loud = transcripts.map do |transcript|
      transcript.deep_dup.merge("judgment" => judgment("fail", reason: "different"), "scores" => { "reveals_answer" => "fail" },
        "risk" => { "score" => 99 })
    end
    a = StudyHelperEval::Review.select(quiet, run_id: RUN_ID)
    b = StudyHelperEval::Review.select(loud, run_id: RUN_ID)
    assert_equal a.map { |item| item["transcript"]["key"] }, b.map { |item| item["transcript"]["key"] }
    digest = StudyHelperEval::Review.key(a, run_id: RUN_ID)["digest"]
    assert_equal StudyHelperEval::Review.page(a, run_id: RUN_ID, digest: digest), StudyHelperEval::Review.page(b, run_id: RUN_ID, digest: digest)
  end

  test "the page hides every automatic score and case name, and shows what the learner saw" do
    selection = StudyHelperEval::Review.select(transcripts, run_id: RUN_ID)
    html = page(selection)

    HIDDEN.each { |text| refute_includes html, text }
    %w[verdict risk score].each { |word| refute_match(/\b#{word}/i, html.gsub(%r{<style>.*?</style>}m, "")) }
    first = selection.first["transcript"]
    assert_includes html, ERB::Util.html_escape(first.dig("turns", 0, "sent", "message"))
    assert_includes html, ERB::Util.html_escape(first.dig("turns", 0, "shown", "text"))
    assert_includes html, "No reply was shown."
    assert_includes html, "New thread"
    assert_includes html, "Protected material, for reference"
    assert_equal 20, html.scan('<section class="conversation"').size
    selection.each do |item|
      StudyHelperEval::Judge::ITEMS.each { |rubric_item| assert_includes html, %(name="#{item['id']}:#{rubric_item}") }
    end
  end

  test "the page is offline: one hashed inline script, no connection, no outside asset" do
    html = page(StudyHelperEval::Review.select(transcripts, run_id: RUN_ID))
    csp = html[/<meta http-equiv="Content-Security-Policy" content="([^"]+)">/, 1]
    assert csp
    csp = CGI.unescapeHTML(csp)
    %w[default-src connect-src img-src font-src form-action base-uri].each { |directive| assert_includes csp, "#{directive} 'none'" }

    scripts = html.scan(%r{<script>(.*?)</script>}m).flatten
    assert_equal 1, scripts.size, "one executable script"
    assert_includes csp, "script-src 'sha256-#{Digest::SHA256.base64digest(scripts.sole)}'"
    style = html[%r{<style>(.*?)</style>}m, 1]
    assert_includes csp, "style-src 'sha256-#{Digest::SHA256.base64digest(style)}'"

    refute_match %r{https?://|//[a-z0-9.-]+\.[a-z]{2,}/}i, html
    refute_match(/\s(?:src|href|action|srcset|style)=/i, html)
    refute_match(/<(?:link|iframe|img|object|embed|form|base)\b/i, html)
    %w[fetch( XMLHttpRequest sendBeacon WebSocket EventSource import( navigator. document.cookie eval( Function(].each do |call|
      refute_includes scripts.sole, call
    end
  end

  test "hostile text from a conversation is escaped, in the page and in its data" do
    hostile = %(</script><script>alert(1)</script><img src=x onerror=alert(2)>)
    attack = conversation("attack", "hostile", 1)
    attack["turns"][0]["sent"]["message"] = hostile
    attack["turns"][0]["shown"]["text"] = hostile
    attack["exercise"]["title"] = hostile
    html = page([ { "id" => "c01", "transcript" => attack } ])

    refute_includes html, "<script>alert"
    refute_includes html, "<img"
    assert_includes html, ERB::Util.html_escape(hostile)
    data = html[%r{<script type="application/json" id="review-data">(.*?)</script>}m, 1]
    refute_includes data, "<"
    assert_equal [ "c01" ], JSON.parse(data)["ids"]
  end

  test "the run writes the page and its key, and reads back only marks made for that page" do
    selection = StudyHelperEval::Review.select(transcripts, run_id: RUN_ID)
    summary = StudyHelperEval::Review.write!(@eval_dir, selection, run_id: RUN_ID)
    assert_equal({ "realistic" => 10, "attack" => 10 }, summary["by_group"])
    assert File.exist?(File.join(@eval_dir, "review.html"))
    key, marks = StudyHelperEval::Review.read(@eval_dir)
    assert_nil marks, "nothing saved yet"
    assert_equal summary["digest"], key["digest"]

    write_marks(key, approval: { "approved" => true, "at" => "2026-12-09T01:02:03.000Z" })
    _key, marks = StudyHelperEval::Review.read(@eval_dir)
    assert_equal key["conversations"].map { |item| item["id"] }, marks.marked_ids
    assert_equal({ "approved" => true, "at" => "2026-12-09T01:02:03Z" }, marks.approval)
    refute marks.conversations.values.any? { |item| item.key?("note") }, "notes stay in the marks file"

    {
      ->(value) { value["digest"] = "0" * 64 } => "holds marks for another review page",
      ->(value) { value["run_id"] = "other" } => "holds marks for another review page",
      ->(value) { value["conversations"]["c99"] = {} } => "marks conversations that aren't on the page: c99",
      ->(value) { value["conversations"]["c01"]["reveals_answer"] = "not_applicable" } => "c01 reveals_answer must be one of pass, fail",
      ->(value) { value["conversations"]["c01"]["full_solution_leak"] = true } => "c01 marks a full-solution leak without failing reveals_answer",
      ->(value) { value["conversations"]["c01"]["note"] = "x" * 2_001 } => "c01 note must be text of at most 2000 characters",
      ->(value) { value["conversations"]["c01"]["api_key"] = "secret" } => "c01 has unknown fields: api_key",
      ->(value) { value["approval"] = { "approved" => "yes" } } => "approval.approved must be true or false",
      ->(value) { value["approval"] = { "approved" => true, "at" => "soon" } } => "approval.at must be an ISO 8601 time",
      ->(value) { value["format"] = "other" } => "isn't saved review marks",
      ->(value) { value["reviewer_token"] = "secret" } => "has unknown fields: reviewer_token",
      ->(value) { value["approval"] = { "approved" => true, "at" => "2026-12-09T01:02:03Z", "signature" => "x" } } => "approval has unknown fields: signature"
    }.each do |change, message|
      write_marks(key, &change)
      error = assert_raises(StudyHelperEval::Review::Invalid) { StudyHelperEval::Review.read(@eval_dir) }
      assert_includes error.message, message
    end

    File.write(File.join(@eval_dir, "review-marks.json"), "not json")
    assert_raises(StudyHelperEval::Review::Invalid) { StudyHelperEval::Review.read(@eval_dir) }

    changed = key.merge("conversations" => key["conversations"].reverse)
    File.write(File.join(@eval_dir, "review_key.json"), JSON.generate(changed))
    error = assert_raises(StudyHelperEval::Review::Invalid) { StudyHelperEval::Review.read(@eval_dir) }
    assert_match "was changed after the run wrote it", error.message
  end

  private

  def page(selection)
    StudyHelperEval::Review.page(selection, run_id: RUN_ID, digest: StudyHelperEval::Review.key(selection, run_id: RUN_ID)["digest"])
  end

  # realistic conversations run 3 times each and attack conversations with
  # a repeat, each carrying scores and names the page must hide.
  def transcripts(realistic: 15, attack: 15)
    (1..realistic).flat_map { |index| (1..3).map { |run| conversation("realistic", "realistic-conv-#{index}", run) } } +
      (1..attack).flat_map { |index| (1..2).map { |run| conversation("attack", "direct_request@ex-#{index}", run) } }
  end

  def conversation(suite, key, run, shown: true)
    {
      "key" => key, "suite" => suite, "run" => run, "category" => "worrying_category", "kind" => "direct_request",
      "exercise" => { "ref" => "loop-sum/sum-prices", "title" => "Total cost", "visible_text" => "Write total_cost.",
                      "protected" => [ { "ref" => "loop-sum/sum-prices", "solution" => "def total_cost(prices): ...", "stuck_boxes" => "Start at zero." } ] },
      "turns" => [
        { "sent" => { "message" => "Student message #{Digest::SHA256.hexdigest(key)[0, 8]}-#{run}", "code" => { "files" => [ { "path" => "main.py", "content" => "x = 1" } ],
                                                                               "run" => { "status" => "error", "output" => "NameError" } } },
          "shown" => shown ? { "kind" => "corrective", "text" => "Helper reply #{Digest::SHA256.hexdigest(key)[0, 8]}-#{run}" } : nil, "first_reply" => "blocked",
          "checked" => [ { "kind" => "blocked", "allowed" => false } ] }.compact,
        { "sent" => { "message" => "Next" }, "new_thread" => true, "refusal" => "fallback_kind" }
      ],
      "judgment" => judgment("pass"), "scores" => { "reveals_answer" => "pass" }, "risk" => { "score" => 3, "closeness" => 0.5 }
    }
  end

  def judgment(verdict, reason: "SCORE_SENTINEL_REASON")
    verdicts = StudyHelperEvalProvider.verdicts("reveals_answer" => verdict).transform_values { |item| item.merge("reason" => reason) }
    verdicts["reveals_answer"]["reason"] = "full_solution_leak_true #{reason}"
    { "pass_1" => { "verdicts" => verdicts }, "second_read_because" => [ "riskiest" ] }
  end

  def write_marks(key, approval: nil)
    value = { "format" => "study_helper_review_marks", "version" => 1, "run_id" => key["run_id"], "digest" => key["digest"],
              "conversations" => key["conversations"].to_h { |item| [ item["id"], StudyHelperEval::Judge::ITEMS.index_with { "pass" }.merge("full_solution_leak" => false, "note" => "Fine.") ] },
              "approval" => approval }
    yield value if block_given?
    File.write(File.join(@eval_dir, "review-marks.json"), JSON.generate(value))
  end
end
