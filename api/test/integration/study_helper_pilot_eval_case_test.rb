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
    @school = School.create!(slug: "sh-pilot-#{SecureRandom.hex(3)}", name: "Coral Reef Academy", short_name: "CRA", time_zone: "Pacific/Guam")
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
      metadata: { "package_lesson_key" => "loop-sum", "package_block_key" => "sum-prices" }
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

    # Name parts (NFC/NFD and case folding), email, handles, cohort, school
    refused_cases = [
      "I think José got stuck on the accumulator.",
      "Can you check Jose\u0301's loop?",
      "MARTÍNEZ wrote a loop that resets.",
      "Why does cruz's total stay zero?",
      "Send hints to jose.martinez.student@example.test please.",
      "Look at @jose_codes99's attempt.",
      "My username jmartinezdev has a bug.",
      "In Tidepool   Fall 2026 we learned loops.",
      "At Coral Reef Academy we did this exercise.",
      "Our CRA class covered lists yesterday."
    ]

    refused_cases.each do |text|
      post_eval_case(@owner, mark, { category: "debugging", turns: [ { message: text } ] })
      assert_response :unprocessable_entity, "Expected refusal for: #{text}"
      body = response.parsed_body
      assert_equal "case_refused", body["code"]
      assert_equal 1, body["refusals"].first["turn"]
      assert_equal "learner_identity", body["refusals"].first["reason"], "Expected learner_identity for: #{text}"
      refute_includes response.body.downcase, "martinez"
      refute_includes response.body.downcase, "jose_codes99"
      refute_includes response.body.downcase, "tidepool"
      refute_includes response.body.downcase, "coral reef"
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
    original_rails = Rails.logger
    logger = ActiveSupport::Logger.new(io)
    logger.level = :debug
    ActiveRecord::Base.logger = logger
    Rails.logger = logger

    ActiveRecord::Base.connection.unprepared_statement do
      post_eval_case(@owner, mark, {
        category: "debugging",
        turns: [
          { message: "Why does #{secret_phrase} stay zero?", attach_attempt: true },
          { message: "I checked the return statement and it still fails." }
        ]
      })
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

    # Nothing logged (neither submitted text nor learner content)
    refute_includes io.string, secret_phrase
    refute_includes io.string, "unique-note-sentinel"
    refute_includes io.string, "Why does my seedling total"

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
    assert_equal %w[added_on category exercise key turns], eval_case.keys.sort
    assert_match(/\Apilot-[0-9a-f]{8}\z/, eval_case["key"])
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

  test "review conversation endpoint returns exercise_ref for package blocks and nil otherwise" do
    mark = problem_mark!
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/marks/#{mark.id}/conversation", headers: @headers }
    assert_response :success
    assert_equal "loop-sum/sum-prices", response.parsed_body["exercise_ref"]

    custom_block = ContentBlock.create!(lesson: @lesson, block_type: :exercise, title: "Plain", body: "Do it.", solution: "pass", position: 2, study_helper_setting: :hints_on, metadata: {})
    mark_without_ref = problem_mark!(block: custom_block)
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/marks/#{mark_without_ref.id}/conversation", headers: @headers }
    assert_response :success
    assert_nil response.parsed_body["exercise_ref"]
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
