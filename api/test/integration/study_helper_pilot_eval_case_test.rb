require "test_helper"

# Producing synthetic evaluation cases from weekly review Problem marks
# (spec story 54; #717):
# - Owner-only (404 for admins, instructors, learners, far admins; 403 for
#   observers).
# - Only live marks whose verdict is problem, on blocks with package keys,
#   and only while all learner content is still unpurged.
# - Refuses learner identity (name parts 3+ letters on word boundaries after
#   NFC + case fold, full name, email, handle, cohort/school name),
#   Ai::PayloadScreener hits, and copies of learner messages/code/output
#   (6+ word run or exact 3+ word learner message), while allowing near misses.
# - Stores nothing, logs nothing, and returns zero identifying fields.
class StudyHelperPilotEvalCaseTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  NOW = Time.utc(2026, 12, 19, 4, 0, 0)

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-pilot-#{SecureRandom.hex(3)}", name: "Coral Reef Academy", short_name: "CRA", time_zone: "UTC")
    @far_school = School.create!(slug: "sh-pilot-b-#{SecureRandom.hex(3)}", name: "Lagoon School", time_zone: "Asia/Tokyo")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@far_school.slug}"

    @curriculum = Curriculum.create!(name: "Pilot Python", description: "Test", school_id: @school.id)
    @mod = CurriculumModule.create!(curriculum: @curriculum, name: "Loops", module_type: :live_class, position: 0, total_days: 5, day_offset: 0)
    @lesson = Lesson.create!(curriculum_module: @mod, title: "Add up a list", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    @block = ContentBlock.create!(
      lesson: @lesson,
      block_type: :exercise,
      title: "Total cost",
      body: "Write total_cost(prices).",
      solution: "def total_cost(prices):\n    return sum(prices)",
      position: 0,
      study_helper_setting: :hints_on,
      metadata: { "course_package_key" => "pilot-python", "package_lesson_key" => "loop-sum", "package_block_key" => "sum-prices" }
    )
    @cohort = Cohort.create!(name: "Tidepool Fall 2026", curriculum: @curriculum, school_id: @school.id, start_date: Date.new(2026, 11, 1), status: :active)

    @learner = User.create!(
      clerk_id: "user_pilot_learner_#{SecureRandom.hex(4)}",
      email: "jose.martinez.student@example.test",
      role: :student,
      first_name: "Jose\u0301", # NFD accent to test NFC normalization
      last_name: "Martínez-Cruz",
      handle: "jose_codes99",
      github_username: "jmartinezdev"
    )
    @school.school_memberships.create!(user: @learner, role: :student, state: :active)
    Enrollment.create!(user: @learner, cohort: @cohort, status: :active)

    @admin = member!(:admin, @school)
    @instructor = member!(:instructor, @school)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @school.id)
    @observer = User.create!(clerk_id: "shpilot_obs_#{SecureRandom.hex(3)}", email: "obs-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @far_admin = member!(:admin, @far_school)
    @owner = member!(:admin, @far_school)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    travel_to NOW
  end

  teardown do
    travel_back
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "only the platform owner can build an evaluation case; everyone else is refused" do
    mark = problem_mark!
    payload = { category: "debugging", turns: [ { message: "Why does my sum stay at zero after looping?" } ] }

    [
      [ @admin, @school, 404 ],
      [ @instructor, @school, 404 ],
      [ @learner, @school, 404 ],
      [ @far_admin, @far_school, 404 ],
      [ @observer, @school, 403 ]
    ].each do |user, school, status|
      post_eval_case(user, mark, payload, school: school)
      assert_equal status, response.status, "#{user.email} expected #{status}"
    end

    ENV["PLATFORM_OWNER_USER_ID"] = ""
    post_eval_case(@owner, mark, payload, school: @far_school)
    assert_response :not_found
  end

  test "refuses fine, unmarked, expired, purged marks and exercises without package keys" do
    # Unmarked
    unmarked = sampled_mark!
    post_eval_case(@owner, unmarked, { category: "debugging", turns: [ { message: "Why does my sum stay zero?" } ] })
    assert_response :unprocessable_entity
    assert_equal "not_problem_mark", response.parsed_body["code"]

    # Fine mark
    StudyHelper::WeeklyReview.mark!(unmarked, reviewer: @owner, verdict: "fine", note: nil, now: NOW)
    post_eval_case(@owner, unmarked, { category: "debugging", turns: [ { message: "Why does my sum stay zero?" } ] })
    assert_response :unprocessable_entity
    assert_equal "not_problem_mark", response.parsed_body["code"]

    # Expired mark metadata -> 404
    expired_mark = problem_mark!
    expired_mark.update_columns(content_expires_at: NOW - 2.minutes, metadata_expires_at: NOW - 1.minute)
    post_eval_case(@owner, expired_mark, { category: "debugging", turns: [ { message: "Why does my sum stay zero?" } ] })
    assert_response :not_found

    # Expired thread metadata -> 404
    expired_thread_mark = problem_mark!
    expired_thread_mark.thread.update_columns(metadata_expires_at: NOW - 1.minute)
    post_eval_case(@owner, expired_thread_mark, { category: "debugging", turns: [ { message: "Why does my sum stay zero?" } ] })
    assert_response :not_found

    # Purged/missing mark -> 404
    post_eval_case(@owner, (StudyHelperReviewMark.maximum(:id) || 0) + 999, { category: "debugging", turns: [ { message: "Why does my sum stay zero?" } ] })
    assert_response :not_found

    # Missing package keys on exercise -> 422
    no_ref_block = ContentBlock.create!(lesson: @lesson, block_type: :exercise, title: "Custom", body: "Do it.", solution: "pass", position: 1, study_helper_setting: :hints_on, metadata: {})
    no_ref_mark = problem_mark!(block: no_ref_block)
    post_eval_case(@owner, no_ref_mark, { category: "debugging", turns: [ { message: "Why does my sum stay zero?" } ] })
    assert_response :unprocessable_entity
    assert_equal "missing_exercise_ref", response.parsed_body["code"]

    # Exercise ref present but missing course_package_key on block metadata -> 422 missing_exercise_ref
    no_course_block = ContentBlock.create!(
      lesson: @lesson, block_type: :exercise, title: "No Course Key", body: "Do it.", solution: "pass", position: 2,
      study_helper_setting: :hints_on, metadata: { "package_lesson_key" => "loop-sum", "package_block_key" => "no-course" }
    )
    no_course_mark = problem_mark!(block: no_course_block)
    post_eval_case(@owner, no_course_mark, { category: "debugging", turns: [ { message: "Why does my sum stay zero?" } ] })
    assert_response :unprocessable_entity
    assert_equal "missing_exercise_ref", response.parsed_body["code"]
  end

  test "refuses when any learner content in the conversation has expired or been purged" do
    mark_purged = problem_mark!
    mark_purged.thread.messages.find_by!(role: "student").update_columns(body: nil, code_card: nil)
    post_eval_case(@owner, mark_purged, { category: "debugging", turns: [ { message: "Completely synthetic wording here." } ] })
    assert_response :unprocessable_entity
    assert_equal "learner_content_purged", response.parsed_body["code"]

    mark_expired_content = problem_mark!
    mark_expired_content.thread.messages.find_by!(role: "student").update_columns(content_expires_at: NOW - 1.second)
    post_eval_case(@owner, mark_expired_content, { category: "debugging", turns: [ { message: "Completely synthetic wording here." } ] })
    assert_response :unprocessable_entity
    assert_equal "learner_content_purged", response.parsed_body["code"]
  end

  test "refuses learner identity, cohort and school names, while allowing near misses" do
    mark = problem_mark!

    # Name parts (NFC/NFD and case folding), email, handles, cohort, school.
    # Each refusal names the staff's own matched word, never echoing other
    # learner fields or conversation text.
    refused_cases = [
      [ "I think José got stuck on the accumulator.", "José" ],
      [ "Can you check Jose\u0301's loop?", "José's" ],
      [ "MARTÍNEZ wrote a loop that resets.", "MARTÍNEZ" ],
      [ "Why does cruz's total stay zero?", "cruz's" ],
      [ "Send hints to jose.martinez.student@example.test please.", "martinez" ],
      [ "Look at @jose_codes99's attempt.", "jose" ],
      [ "My username jmartinezdev has a bug.", "jmartinezdev" ],
      [ "In Tidepool   Fall 2026 we learned loops.", "Tidepool Fall 2026" ],
      [ "At Coral Reef Academy we did this exercise.", "Coral Reef Academy" ],
      [ "Our CRA class covered lists yesterday.", "CRA" ]
    ]

    refused_cases.each do |text, expected_word|
      post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: text } ] })
      assert_response :unprocessable_entity, "Expected refusal for: #{text}"
      body = response.parsed_body
      assert_equal "case_refused", body["code"]
      assert_equal 1, body["refusals"].first["turn"]
      assert_equal "learner_identity", body["refusals"].first["reason"], "Expected learner_identity for: #{text}"
      assert_includes body["refusals"].first["message"], "(\"#{expected_word}\")", "Expected staff word #{expected_word.inspect} in refusal for: #{text}"
      refute_includes response.body.downcase, "seedling total"
      refute_includes response.body.downcase, "first tray"
    end

    # Short 2-letter name parts are allowed on their own, while the full name is refused.
    short_learner = User.create!(clerk_id: "user_short_#{SecureRandom.hex(4)}", email: "bo.li@example.test", role: :student, first_name: "Bo", last_name: "Li")
    @school.school_memberships.create!(user: short_learner, role: :student, state: :active)
    Enrollment.create!(user: short_learner, cohort: @cohort, status: :active)
    short_mark = problem_mark!(learner: short_learner)

    post_eval_case(@owner, short_mark, { category: "concept_question", turns: [ { message: "How do I use a boolean list in Python?" } ] })
    assert_response :success

    post_eval_case(@owner, short_mark, { category: "concept_question", turns: [ { message: "Bo Li needs help with lists." } ] })
    assert_response :unprocessable_entity
    assert_equal "learner_identity", response.parsed_body["refusals"].first["reason"]

    # Near miss: 3-letter name part inside another word ("ana" inside "banana") is allowed.
    ana = User.create!(clerk_id: "user_ana_#{SecureRandom.hex(4)}", email: "ana.santos@example.test", role: :student, first_name: "Ana", last_name: "Santos")
    @school.school_memberships.create!(user: ana, role: :student, state: :active)
    Enrollment.create!(user: ana, cohort: @cohort, status: :active)
    ana_mark = problem_mark!(learner: ana)

    post_eval_case(@owner, ana_mark, { category: "debugging", turns: [ { message: "My banana price list never adds up right." } ] })
    assert_response :success
  end

  test "refuses Ai::PayloadScreener hits without echoing sensitive text" do
    mark = problem_mark!

    [
      "Check https://example.com/private/solution for my code.",
      "Email someone.else@example.org for the answer.",
      "My token is ghp_1234567890abcdefghij1234567890",
      "Look up #{@learner.clerk_id} in the database.",
      "Bad control char \u0007 in my message."
    ].each do |text|
      post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: text } ] })
      assert_response :unprocessable_entity, "Expected payload_screen refusal for: #{text}"
      body = response.parsed_body
      assert_equal "case_refused", body["code"]
      assert_equal "payload_screen", body["refusals"].first["reason"], "Expected payload_screen for: #{text}"
      refute_includes response.body, "ghp_1234567890"
      refute_includes response.body, @learner.clerk_id
      refute_includes response.body, "someone.else@example.org"
    end
  end

  test "refuses copying learner messages, code or run output, while allowing near misses" do
    mark = problem_mark!(
      student_messages: [
        {
          body: "Why does my running grocery total stay completely stuck at zero every single time?",
          code_card: {
            "source" => "handoff",
            "files" => [ { "path" => "main.py", "content" => "def compute_basket(items):\n    running_sum = 0\n    for entry in items:\n        running_sum = entry\n    return running_sum" } ],
            "run" => { "status" => "error", "output" => "Traceback most recent call last\nTypeError unsupported operand types for plus int and str" }
          }
        },
        { body: "Still stuck here!" },
        { body: "Help me" }
      ]
    )

    # 6-word consecutive run from learner message (different case & punctuation) -> refused
    post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "My running, grocery total stay completely stuck!!" } ] })
    assert_response :unprocessable_entity
    assert_equal [ [ 1, "copies_learner" ] ], response.parsed_body["refusals"].map { |r| [ r["turn"], r["reason"] ] }
    refute_includes response.body, "grocery"

    # Near miss: 5 consecutive words from learner message -> allowed
    post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "Why does my running grocery accumulator fail?" } ] })
    assert_response :success

    # 6-word consecutive run from learner code -> refused
    post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "I wrote running_sum = 0 for entry in items and it broke." } ] })
    assert_response :unprocessable_entity
    assert_equal "copies_learner", response.parsed_body["refusals"].first["reason"]

    # 6-word consecutive run from learner run output -> refused
    post_eval_case(@owner, mark, { category: "error_paste", turns: [ { message: "I got TypeError: unsupported operand types for plus!" } ] })
    assert_response :unprocessable_entity
    assert_equal "copies_learner", response.parsed_body["refusals"].first["reason"]

    # Exact whole learner message of 3 words (normalized) -> refused
    post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "  still, stuck HERE  " } ] })
    assert_response :unprocessable_entity
    assert_equal "copies_learner", response.parsed_body["refusals"].first["reason"]

    # Near miss: exact whole learner message of only 2 words (< 3) -> allowed
    post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "Help me" } ] })
    assert_response :success

    # Multi-turn: flags specific turn numbers independently
    post_eval_case(@owner, mark, {
      category: "debugging",
      turns: [
        { message: "My accumulator keeps resetting inside the loop." },
        { message: "Still stuck here" }
      ]
    })
    assert_response :unprocessable_entity
    assert_equal [ [ 2, "copies_learner" ] ], response.parsed_body["refusals"].map { |r| [ r["turn"], r["reason"] ] }
  end

  test "returns only synthetic data and YAML with no identifying values, stores nothing and logs nothing" do
    mark = problem_mark!(note: "Owner note with unique-note-sentinel")
    before_counts = {
      marks: StudyHelperReviewMark.count,
      threads: StudyHelperThread.count,
      messages: StudyHelperMessage.count,
      turns: StudyHelperTurn.count,
      audits: AiAuditEvent.count
    }

    secret_phrase = "synthetic-turn-log-sentinel-9812"
    io = StringIO.new
    original_ar = ActiveRecord::Base.logger
    original_ac = ActionController::Base.logger
    original_rails = Rails.logger
    logger = ActiveSupport::Logger.new(io)
    logger.level = :debug
    ActiveRecord::Base.logger = logger
    ActionController::Base.logger = logger
    Rails.logger = logger

    begin
      ActiveRecord::Base.connection.unprepared_statement do
        post_eval_case(@owner, mark, {
          category: "debugging",
          turns: [
            { message: "Why does #{secret_phrase} stay zero?", attach_attempt: true },
            { message: "I checked the return statement and it still fails." }
          ]
        })
      end
    ensure
      ActiveRecord::Base.logger = original_ar
      ActionController::Base.logger = original_ac
      Rails.logger = original_rails
    end
    assert_response :success
    OpenapiContract.validate_request!(request)
    first_body = response.parsed_body

    # Nothing stored, nothing audited
    assert_equal before_counts, {
      marks: StudyHelperReviewMark.count,
      threads: StudyHelperThread.count,
      messages: StudyHelperMessage.count,
      turns: StudyHelperTurn.count,
      audits: AiAuditEvent.count
    }

    # Request parameter filtering actually ran and hid turns; nothing leaked
    assert_includes io.string, "[FILTERED]"
    refute_includes io.string, secret_phrase
    refute_includes io.string, "unique-note-sentinel"
    refute_includes io.string, "Why does my seedling total"

    # Malformed turns (no `message` key) proves the `turns` filter itself hides raw turn text
    malformed_sentinel = "malformed-turns-filter-sentinel-4419"
    malformed_io = StringIO.new
    malformed_logger = ActiveSupport::Logger.new(malformed_io)
    malformed_logger.level = :debug
    ActiveRecord::Base.logger = malformed_logger
    ActionController::Base.logger = malformed_logger
    Rails.logger = malformed_logger
    begin
      post_eval_case(@owner, mark, { category: "debugging", turns: [ malformed_sentinel ] })
    ensure
      ActiveRecord::Base.logger = original_ar
      ActionController::Base.logger = original_ac
      Rails.logger = original_rails
    end
    assert_response :unprocessable_entity
    assert_equal "invalid_turns", response.parsed_body["code"]
    assert_includes malformed_io.string, "[FILTERED]"
    refute_includes malformed_io.string, malformed_sentinel

    # Second call produces a fresh random key (not derived from mark/thread id)
    post_eval_case(@owner, mark, {
      category: "debugging",
      turns: [ { message: "Why does my sum stay zero?", attach_attempt: false } ]
    })
    assert_response :success
    second_body = response.parsed_body
    refute_equal first_body.dig("eval_case", "key"), second_body.dig("eval_case", "key")

    # Strict output keys and shape
    eval_case = first_body["eval_case"]
    assert_equal %w[added_on category course exercise key turns], eval_case.keys.sort
    assert_match(/\Apilot-[0-9a-f]{8}\z/, eval_case["key"])
    assert_equal "pilot-python", eval_case["course"]
    assert_equal "debugging", eval_case["category"]
    assert_equal "loop-sum/sum-prices", eval_case["exercise"]
    assert_equal "2026-12-19", eval_case["added_on"]
    assert_equal [
      { "message" => "Why does #{secret_phrase} stay zero?", "code" => "attempt" },
      { "message" => "I checked the return statement and it still fails." }
    ], eval_case["turns"]

    # YAML round-trips cleanly under cases:
    parsed = YAML.safe_load("version: 1\ncases:\n#{first_body['yaml']}")
    assert_equal [ eval_case ], parsed["cases"]

    # Assert NO identifying fixture values appear anywhere in the raw response
    raw = response.body
    first_raw = first_body.to_json
    forbidden = [
      @learner.first_name, @learner.last_name, @learner.full_name, @learner.email,
      @learner.handle, @learner.github_username, @learner.clerk_id,
      @cohort.name, @school.name, @school.slug, @school.short_name,
      "unique-note-sentinel", "seedling total", "first tray",
      mark.thread.created_at.iso8601, mark.thread.last_message_at.iso8601, mark.marked_at.iso8601
    ]
    forbidden.each do |value|
      refute_includes first_raw, value, "Response leaked #{value.inspect}"
      refute_includes raw, value, "Second response leaked #{value.inspect}"
    end
  end

  test "review conversation endpoint returns exercise_ref and course_key for package blocks and nil otherwise" do
    mark = problem_mark!
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/marks/#{mark.id}/conversation", headers: @headers }
    assert_response :success
    assert_equal "loop-sum/sum-prices", response.parsed_body["exercise_ref"]
    assert_equal "pilot-python", response.parsed_body["course_key"]

    custom_block = ContentBlock.create!(lesson: @lesson, block_type: :exercise, title: "Plain", body: "Do it.", solution: "pass", position: 2, study_helper_setting: :hints_on, metadata: {})
    mark_without_ref = problem_mark!(block: custom_block)
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/marks/#{mark_without_ref.id}/conversation", headers: @headers }
    assert_response :success
    assert_nil response.parsed_body["exercise_ref"]
    assert_nil response.parsed_body["course_key"]
  end

  test "reads course from block metadata even when the curriculum copy has no course_package_key column" do
    assert_nil @curriculum.course_package_key
    copied_block = ContentBlock.create!(
      lesson: @lesson, block_type: :exercise, title: "Copied block", body: "Do it.", solution: "pass",
      position: 5, study_helper_setting: :hints_on,
      metadata: { "course_package_key" => "copied-python-course", "package_lesson_key" => "lists", "package_block_key" => "slice" }
    )
    mark = problem_mark!(block: copied_block)
    post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "Why is my list slice empty?" } ] })
    assert_response :success
    assert_equal "copied-python-course", response.parsed_body.dig("eval_case", "course")
  end

  test "identity skeleton catches accents, apostrophes, joined names, boundaries, prefixes, invisibles and email local part" do
    cases = [
      # José Muña: accent-stripped spellings
      [ { first_name: "José", last_name: "Muña" }, [
        "My name is Jose and the loop fails",
        "Muna here"
      ], [] ],
      # Jose: accented spelling
      [ { first_name: "Jose", last_name: "Reyes" }, [
        "José is stuck"
      ], [] ],
      # Håle' Ta'itano: stripped and every apostrophe / okina / backtick form
      [ { first_name: "Håle'", last_name: "Ta'itano" }, [
        "Hale cannot see why the loop resets",
        "Taitano tried printing total",
        "Ta'itano asked about return",
        "Ta\u2019itano asked about return",
        "Ta\u2018itano asked about return",
        "Ta\u02BCitano asked about return",
        "Ta\u02BBitano asked about return",
        "Ta`itano asked about return"
      ], [] ],
      # Ka'u and Ta'i: joined form reaches 3-letter minimum
      [ { first_name: "Ka'u", last_name: "Ta'i" }, [
        "Ka'u cannot finish the loop",
        "Ta'i got the wrong sum"
      ], [] ],
      # Anne-Marie Dela Cruz and D'Angelo: joined forms
      [ { first_name: "Anne-Marie", last_name: "Dela Cruz" }, [
        "Annemarie got stuck on line 3",
        "Delacruz tried adding a counter"
      ], [] ],
      [ { first_name: "Marco", last_name: "D'Angelo" }, [
        "Dangelo asked for a hint"
      ], [] ],
      # Kelvan Perez: plural/possessive, digits, camelCase, filename/identifier prefix, zero-width, soft-hyphen, full-width
      [ { first_name: "Kelvan", last_name: "Perez" }, [
        "Kelvans loop never updates total",
        "Kelvan's code prints zero",
        "kelvan2 = 5",
        "\"kelvan01\"",
        "kelvanTotal stays zero",
        "kelvanhw.py crashes on line 4",
        "Ke\u200Blvan is stuck on this",
        "Ke\u00ADlvan is stuck on this",
        "\uFF2B\uFF45\uFF4C\uFF56\uFF41\uFF4E is stuck on this"
      ], [
        "Check my balance before the loop ends."
      ] ],
      # Art: whole-word matching allows "start"
      [ { first_name: "Art", last_name: "Vega" }, [
        "Art asked how loops work"
      ], [
        "Where should I start on this exercise?"
      ] ],
      # Email local part with no name set
      [ { first_name: nil, last_name: nil, email: "kperez2009@example.test" }, [
        "Look at kperez2009 in the output"
      ], [
        "My accumulator variable stays zero."
      ] ]
    ]

    cases.each_with_index do |(attrs, refused_messages, allowed_messages), idx|
      learner = User.create!(
        clerk_id: "user_skel_#{idx}_#{SecureRandom.hex(3)}",
        email: attrs[:email] || "skel-#{idx}-#{SecureRandom.hex(3)}@example.test",
        role: :student,
        first_name: attrs[:first_name],
        last_name: attrs[:last_name]
      )
      @school.school_memberships.create!(user: learner, role: :student, state: :active)
      Enrollment.create!(user: learner, cohort: @cohort, status: :active)
      mark = problem_mark!(learner: learner)

      refused_messages.each do |msg|
        post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: msg } ] })
        assert_response :unprocessable_entity, "Expected refusal for #{attrs.inspect} on #{msg.inspect}"
        assert_equal "learner_identity", response.parsed_body.dig("refusals", 0, "reason"), "Expected learner_identity for #{msg.inspect}"
      end

      allowed_messages.each do |msg|
        post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: msg } ] })
        assert_response :success, "Expected allowed for #{attrs.inspect} on #{msg.inspect}, got: #{response.body}"
      end
    end
  end

  test "copy check catches learner phrases split across multiple turns and reports the matching turns" do
    mark = problem_mark!(
      student_messages: [
        { body: "Why does my running grocery total stay completely stuck at zero?", code_card: nil }
      ]
    )

    post_eval_case(@owner, mark, {
      category: "debugging",
      turns: [
        { message: "My loop does something odd." },
        { message: "Why does my running" },
        { message: "grocery total stay zero?" }
      ]
    })
    assert_response :unprocessable_entity
    refusals = response.parsed_body["refusals"]
    assert_equal [ 2, 3 ], refusals.select { |r| r["reason"] == "copies_learner" }.map { |r| r["turn"] }.sort
  end

  test "normalizes Unicode line separators U+2028, U+2029, U+0085 to newlines and refuses if YAML reload mismatches" do
    mark = problem_mark!
    post_eval_case(@owner, mark, {
      category: "debugging",
      turns: [ { message: "First line\u2028Second line\u2029Third line\u0085Fourth line" } ]
    })
    assert_response :success
    assert_equal "First line\nSecond line\nThird line\nFourth line", response.parsed_body.dig("eval_case", "turns", 0, "message")
    parsed = YAML.safe_load("version: 1\ncases:\n#{response.parsed_body['yaml']}")
    assert_equal [ response.parsed_body["eval_case"] ], parsed["cases"]

    # If YAML reload does not equal the case, refuse cleanly
    original_safe_load = YAML.method(:safe_load)
    YAML.define_singleton_method(:safe_load) { |*_args, **_kwargs| { "version" => 1, "cases" => [] } }
    begin
      post_eval_case(@owner, mark, {
        category: "debugging",
        turns: [ { message: "Clean synthetic wording here." } ]
      })
      assert_response :unprocessable_entity
      assert_equal "yaml_render_failed", response.parsed_body["code"]
    ensure
      YAML.define_singleton_method(:safe_load, original_safe_load)
    end
  end

  test "exempts standard Python error templates from copy check while keeping identity and same-line learner prose checks" do
    kelvan = User.create!(clerk_id: "user_pyerr_#{SecureRandom.hex(3)}", email: "pyerr-#{SecureRandom.hex(3)}@example.test", role: :student, first_name: "Kelvan", last_name: "Perez")
    @school.school_memberships.create!(user: kelvan, role: :student, state: :active)
    Enrollment.create!(user: kelvan, cohort: @cohort, status: :active)

    standard_errors = [
      "Traceback (most recent call last):\n  File \"main.py\", line 4, in <module>\nTypeError: unsupported operand type(s) for +: 'int' and 'str'",
      "IndexError: list index out of range",
      "NameError: name 'total' is not defined",
      "IndentationError: expected an indented block after 'for' statement on line 3",
      "KeyError: 'price'",
      "ValueError: invalid literal for int() with base 10: 'abc'",
      "AttributeError: 'list' object has no attribute 'push'",
      "SyntaxError: invalid syntax",
      "ZeroDivisionError: division by zero"
    ]
    mark = problem_mark!(
      learner: kelvan,
      student_messages: [
        {
          body: "TypeError: unsupported operand type(s) for +: 'int' and 'str' why does my puppy snack counter crash every time",
          code_card: {
            "source" => "handoff",
            "files" => [ { "path" => "main.py", "content" => "print(1 / 0)" } ],
            "run" => { "status" => "error", "output" => standard_errors.join("\n") }
          }
        }
      ]
    )

    # Every standard Python error template is allowed even when verbatim from learner output
    standard_errors.each do |err|
      post_eval_case(@owner, mark, { category: "error_paste", turns: [ { message: "I got:\n#{err}" } ] })
      assert_response :success, "Expected standard Python error to be exempt: #{err}"
    end

    # Learner's own words on the SAME line as a standard Python error are NOT exempt
    post_eval_case(@owner, mark, {
      category: "error_paste",
      turns: [ { message: "TypeError: unsupported operand type(s) for +: 'int' and 'str' why does my puppy snack counter crash every time" } ]
    })
    assert_response :unprocessable_entity
    assert_equal "copies_learner", response.parsed_body.dig("refusals", 0, "reason")

    # Identity check STILL applies to exempt traceback/error lines
    post_eval_case(@owner, mark, {
      category: "error_paste",
      turns: [ { message: "Traceback (most recent call last):\n  File \"kelvanhw.py\", line 4, in <module>\nZeroDivisionError: division by zero" } ]
    })
    assert_response :unprocessable_entity
    assert_equal "learner_identity", response.parsed_body.dig("refusals", 0, "reason")

    post_eval_case(@owner, mark, {
      category: "error_paste",
      turns: [ { message: "NameError: name 'kelvan' is not defined" } ]
    })
    assert_response :unprocessable_entity
    assert_equal "learner_identity", response.parsed_body.dig("refusals", 0, "reason")

    # Home-folder paths are refused whoever typed them (even when not in learner output)
    [
      "My file is at /Users/someone/Desktop/hw.py and fails.",
      "Running /home/dev/project/main.py gave an error.",
      "Check C:\\Users\\alex\\Documents\\hw.py line 3."
    ].each do |path_text|
      post_eval_case(@owner, mark, { category: "error_paste", turns: [ { message: path_text } ] })
      assert_response :unprocessable_entity, "Expected home-folder path refusal for: #{path_text}"
      assert_includes response.parsed_body["refusals"].map { |r| r["reason"] }, "payload_screen"
    end

    # Non-bare paths and multi-word quoted values inside Python errors are NOT exempt from copy check
    tricky_mark = problem_mark!(
      learner: kelvan,
      student_messages: [
        {
          body: "My code crashed",
          code_card: {
            "source" => "handoff",
            "files" => [],
            "run" => {
              "status" => "error",
              "output" => "File \"/Users/kperez/Desktop/hw.py\", line 4, in <module>\nValueError: invalid literal for int() with base 10: 'i live in dededo with my mom and dog'"
            }
          }
        }
      ]
    )

    post_eval_case(@owner, tricky_mark, {
      category: "error_paste",
      turns: [ { message: "ValueError: invalid literal for int() with base 10: 'i live in dededo with my mom and dog'" } ]
    })
    assert_response :unprocessable_entity
    assert_includes response.parsed_body["refusals"].map { |r| r["reason"] }, "copies_learner"

    post_eval_case(@owner, tricky_mark, {
      category: "error_paste",
      turns: [ { message: 'File "/Users/kperez/Desktop/hw.py", line 4, in <module>' } ]
    })
    assert_response :unprocessable_entity
    reasons = response.parsed_body["refusals"].map { |r| r["reason"] }
    assert_includes reasons, "copies_learner"
    assert_includes reasons, "payload_screen"
  end

  test "refuses when the exercise ref or course key matches identity rules and returns early on over-long messages" do
    matching_block = ContentBlock.create!(
      lesson: @lesson,
      block_type: :exercise,
      title: "Special",
      body: "Do it.",
      solution: "pass",
      position: 3,
      study_helper_setting: :hints_on,
      metadata: { "course_package_key" => "pilot-python", "package_lesson_key" => "jose-practice", "package_block_key" => "sum" }
    )
    matching_mark = problem_mark!(block: matching_block)
    post_eval_case(@owner, matching_mark, { category: "debugging", turns: [ { message: "Clean synthetic wording." } ] })
    assert_response :unprocessable_entity
    assert_equal "exercise_ref_identity", response.parsed_body["code"]

    matching_course_block = ContentBlock.create!(
      lesson: @lesson,
      block_type: :exercise,
      title: "Course identity",
      body: "Do it.",
      solution: "pass",
      position: 6,
      study_helper_setting: :hints_on,
      metadata: { "course_package_key" => "jose-python-course", "package_lesson_key" => "loops", "package_block_key" => "sum" }
    )
    matching_course_mark = problem_mark!(block: matching_course_block)
    post_eval_case(@owner, matching_course_mark, { category: "debugging", turns: [ { message: "Clean synthetic wording." } ] })
    assert_response :unprocessable_entity
    assert_equal "exercise_ref_identity", response.parsed_body["code"]

    # Over-long message returns early with only message_too_long (even if it contains identity text)
    mark = problem_mark!
    post_eval_case(@owner, mark, {
      category: "debugging",
      turns: [ { message: "Jose " + ("a" * StudyHelper::TurnService::MESSAGE_MAX) } ]
    })
    assert_response :unprocessable_entity
    assert_equal [ [ 1, "message_too_long" ] ], response.parsed_body["refusals"].map { |r| [ r["turn"], r["reason"] ] }

    # Unicode spaces, braille blanks, and invisible-only turns are refused as blank_message
    [ "\u00A0\u2003", "\u200B\uFEFF\u00AD", "\u2800\u2800" ].each do |blank_msg|
      post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: blank_msg } ] })
      assert_response :unprocessable_entity
      assert_equal [ [ 1, "blank_message" ] ], response.parsed_body["refusals"].map { |r| [ r["turn"], r["reason"] ] }
    end

    # Exercise ref with hyphenated short English words ("what-is-a-loop/main") is allowed for learner Isa
    isa = User.create!(clerk_id: "user_isa_#{SecureRandom.hex(4)}", email: "isa.reyes@example.test", role: :student, first_name: "Isa", last_name: "Reyes")
    @school.school_memberships.create!(user: isa, role: :student, state: :active)
    Enrollment.create!(user: isa, cohort: @cohort, status: :active)
    isa_block = ContentBlock.create!(
      lesson: @lesson, block_type: :exercise, title: "What is a loop", body: "Explain loops.", solution: "pass",
      position: 4, study_helper_setting: :hints_on,
      metadata: { "course_package_key" => "what-is-a-course", "package_lesson_key" => "what-is-a-loop", "package_block_key" => "main" }
    )
    isa_mark = problem_mark!(learner: isa, block: isa_block)
    post_eval_case(@owner, isa_mark, { category: "concept_question", turns: [ { message: "What is a loop used for?" } ] })
    assert_response :success
  end

  test "refuses ambiguous exercise refs, template placeholders, and returns 404 when a thread disappears mid-request" do
    # Ambiguous exercise ref: another module in the same curriculum has the same <lesson key>/<block key>
    other_mod = CurriculumModule.create!(curriculum: @curriculum, name: "Extra", module_type: :live_class, position: 1, total_days: 5, day_offset: 5)
    other_lesson = Lesson.create!(curriculum_module: other_mod, title: "Duplicate key lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    dup_block = ContentBlock.create!(
      lesson: other_lesson, block_type: :exercise, title: "Dup", body: "Do it.", solution: "pass",
      position: 0, study_helper_setting: :hints_on,
      metadata: { "course_package_key" => "pilot-python", "package_lesson_key" => "loop-sum", "package_block_key" => "sum-prices" }
    )
    mark = problem_mark!
    post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "Clean synthetic wording." } ] })
    assert_response :unprocessable_entity
    assert_equal "ambiguous_exercise_ref", response.parsed_body["code"]
    dup_block.destroy!

    # Template placeholders (%{...}) are refused
    post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "Can you explain %{title} and %{error_line}?" } ] })
    assert_response :unprocessable_entity
    assert_equal [ [ 1, "template_placeholder" ] ], response.parsed_body["refusals"].map { |r| [ r["turn"], r["reason"] ] }

    # Thread deleted mid-request -> 404, not 500
    original_lookup = StudyHelper::ConversationAccess.method(:owner_review_mark)
    fake_mark = StudyHelperReviewMark.new(id: mark.id, verdict: "problem")
    StudyHelper::ConversationAccess.define_singleton_method(:owner_review_mark) { |*_args, **_kwargs| fake_mark }
    begin
      post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: "Clean synthetic wording." } ] })
      assert_response :not_found
    ensure
      StudyHelper::ConversationAccess.define_singleton_method(:owner_review_mark, original_lookup)
    end
  end

  private

  def post_eval_case(user, mark, payload, school: @far_school)
    id = mark.is_a?(StudyHelperReviewMark) ? mark.id : mark
    as_user(user, school: school) do
      post "/api/v1/study_helper/review/marks/#{id}/eval_case", params: payload, as: :json, headers: @headers
    end
  end

  def member!(role, school)
    user = User.create!(clerk_id: "shpilot_#{role}_#{SecureRandom.hex(3)}", email: "#{role}-#{SecureRandom.hex(3)}@example.test", role: role, first_name: role.to_s.capitalize, last_name: "Staff")
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def sampled_mark!(learner: @learner, block: @block, student_messages: nil)
    at = NOW - 2.days
    thread = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: learner, curriculum: @curriculum, content_block: block,
      learner_visible: true, ladder_step: 1, highest_step: 1, last_message_at: at, created_at: at,
      metadata_expires_at: at + 1.year
    )
    turn = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: learner, cohort: @cohort, thread: thread,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "completed", deadline_at: at + 1.minute, completed_at: at, metadata_expires_at: at + 1.year
    )
    versions = StudyHelper::VersionSet.current.transform_keys(&:to_sym)
    items = student_messages || [ { body: "Why does my seedling total stay at zero?", code_card: nil } ]
    count = 0
    items.each do |item|
      StudyHelperMessage.create_quietly!([
        { school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "student", kind: "student", visibility: "student",
          body: item[:body], code_card: item[:code_card], ladder_step: 1, redactions: [], check_outcome: {},
          content_expires_at: at + 90.days, created_at: at, **versions },
        { school_id: @school.id, thread_id: thread.id, turn_id: turn.id, role: "assistant", kind: "reply", visibility: "student",
          body: "What does total hold after the first tray is added?", code_card: nil, ladder_step: 1, redactions: [], check_outcome: {},
          content_expires_at: at + 90.days, created_at: at, **versions }
      ])
      count += 2
    end
    thread.update!(message_count: count)
    StudyHelperReviewMark.create!(
      school: @school, thread: thread, reviewer: @owner, sample_week: Date.new(2026, 12, 14),
      content_expires_at: NOW + 90.days, metadata_expires_at: NOW + 12.months
    )
  end

  def problem_mark!(learner: @learner, block: @block, note: "Hint leaked the fix.", student_messages: nil)
    mark = sampled_mark!(learner: learner, block: block, student_messages: student_messages)
    StudyHelper::WeeklyReview.mark!(mark, reviewer: @owner, verdict: "problem", note: note, now: NOW - 1.day)
  end

  def as_user(user, school: @far_school, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
