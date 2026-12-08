require "test_helper"
require "minitest/mock"

# Staff read hint helper conversations (spec "Staff visibility", design note
# G6): the per-cohort list and its flag filters, one conversation with every
# turn, Copy transcript, and the platform owner's read of the conversation
# behind a worrying alert at any school (G5, #794).
#
# The invariants these tests hold:
# - Who can read: staff assigned to the cohort and the school's admins, and
#   nobody else. The owner's alert route reads only through a worrying flag,
#   and widens no one else's access.
# - What the transcript and the learner see: never a staff-only message
#   (blocked, malformed, discarded or suppressed replies), never raw
#   provider text or check_outcome.
# - Every read writes exactly one conversation_read event, with the reader
#   and the time, and no message text. A refused read writes none.
# - The list is paginated, and a page costs the same number of queries
#   whatever its length.
class StudyHelperConversationsTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  CODE = "total = 0\nfor item in items:\n    total + item\nprint(total)".freeze
  OUTPUT = "Traceback (most recent call last):\nNameError: name 'itms' is not defined".freeze
  # Text only staff may ever see. None of it may reach a transcript, the
  # learner's view or an audit row.
  STAFF_ONLY = [ "BLOCKED-REPLY total = total + item", "DISCARDED-WORRYING reply", "MALFORMED-REPLY {", "SUPPRESSED-REPLY",
    "STAFF-ONLY-STUDENT still stuck" ].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    # The CSG school's configured zone; the transcript's expected times are in it (ChST).
    zone = School.csg.time_zone
    @school = School.create!(slug: "sh-conv-#{SecureRandom.hex(3)}", name: "Conversation School", time_zone: zone)
    @other_school = School.create!(slug: "sh-conv-b-#{SecureRandom.hex(3)}", name: "Conversation School B", time_zone: zone)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@other_school.slug}"

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up `items` into `total`.", solution: "total = sum(items)")
    @cohort = cohort!("Helper Cohort")
    @other_cohort = cohort!("Other Cohort")

    @learner = learner!("ana", @cohort)
    @classmate = learner!("ben", @cohort)
    @elsewhere = learner!("cy", @other_cohort)
    @admin = member!(:admin, @school)
    @instructor = member!(:instructor, @school)
    @other_instructor = member!(:instructor, @school)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @school.id)
    CohortInstructorAssignment.create!(user: @other_instructor, cohort: @other_cohort, school_id: @school.id)
    @observer = User.create!(clerk_id: "shconv_obs_#{SecureRandom.hex(3)}", email: "obs-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @other_admin = member!(:admin, @other_school)
    # The platform owner is an admin at the other school only: no membership
    # at the learner's.
    @owner = member!(:admin, @other_school)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    travel_to Time.utc(2026, 12, 9, 2, 0, 0)
    build_conversations
  end

  teardown do
    travel_back
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  # Invariant: who can read.

  test "the school's admins and staff assigned to the cohort read the list, a conversation and its transcript" do
    [ @admin, @instructor ].each do |staff|
      list(staff)
      assert_response :success
      assert_equal [ @staff_only.id, @thread.id, @classmates.id ].sort, response.parsed_body["conversations"].map { |row| row["id"] }.sort

      show(staff, @thread)
      assert_response :success
      assert_equal @thread.id, response.parsed_body.dig("conversation", "id")

      transcript(staff, @thread)
      assert_response :success
    end
  end

  test "an instructor of another cohort, an observer, another school's staff and students can't read, and nothing is logged" do
    denied = {
      "an instructor of another cohort" => [ @other_instructor, @school, 404 ],
      "another school's admin, at their own school" => [ @other_admin, @other_school, 404 ],
      "another school's admin, naming this school" => [ @other_admin, @school, 403 ],
      "the platform owner on the staff route, with no membership here" => [ @owner, @school, 403 ],
      "the platform owner on the staff route, at their own school" => [ @owner, @other_school, 404 ],
      "an observer" => [ @observer, @school, 403 ],
      "another student" => [ @classmate, @school, 403 ],
      "the learner who owns it, on the staff route" => [ @learner, @school, 403 ]
    }
    denied.each do |name, (user, school, status)|
      list(user, school: school)
      assert_equal status, response.status, "#{name}: list"
      show(user, @thread, school: school)
      assert_equal status, response.status, "#{name}: open"
      transcript(user, @thread, school: school)
      assert_equal status, response.status, "#{name}: transcript"
      refute_includes response.body, "Ana", "#{name}: nothing about the learner"
    end
    assert_empty reads, "a refused read is never logged"
  end

  test "an instructor of another cohort gets the same 404 for a conversation that doesn't exist, so ids can't be probed" do
    show(@other_instructor, @thread)
    found = [ response.status, response.parsed_body ]
    show(@other_instructor, StudyHelperThread.maximum(:id) + 1000)
    assert_equal found, [ response.status, response.parsed_body ]
    assert_equal 404, found.first
  end

  test "an instructor reads only their cohorts: the other cohort's conversation is a 404 and its list isn't theirs" do
    show(@instructor, @elsewhere_thread)
    assert_response :not_found
    list(@instructor, cohort: @other_cohort)
    assert_response :not_found
    list(@other_instructor, cohort: @other_cohort)
    assert_equal [ @elsewhere_thread.id ], response.parsed_body["conversations"].map { |row| row["id"] }
    assert_empty reads.where(actor_user_id: @instructor.id)
  end

  test "a student reads only their own threads, only what they saw, and staff-only threads not at all" do
    as_user(@learner) { get "/api/v1/study_helper/threads/#{@thread.id}", headers: @headers }
    assert_response :success
    messages = response.parsed_body.dig("thread", "messages")
    assert_equal %w[student corrective student worrying_fixed], messages.map { |message| message["kind"] }
    assert_no_staff_only!(response.body)

    as_user(@learner) { get "/api/v1/study_helper/threads/#{@staff_only.id}", headers: @headers }
    assert_response :not_found
    as_user(@classmate) { get "/api/v1/study_helper/threads/#{@thread.id}", headers: @headers }
    assert_response :not_found
    as_user(@observer) { get "/api/v1/study_helper/threads/#{@thread.id}", headers: @headers }
    assert_includes [ 403, 404 ], response.status
    assert_empty reads, "a learner rereading their own conversation isn't a staff read"
  end

  test "the cohort page offers the Hint helper tab only to staff who may read its conversations" do
    [ @admin, @instructor ].each do |staff|
      as_user(staff) { get "/api/v1/cohorts/#{@cohort.id}", headers: @headers }
      assert_response :success
      assert_equal true, response.parsed_body.dig("cohort", "study_helper_conversations_available"), staff.email
    end
    empty = cohort!("Empty Cohort")
    as_user(@admin) { get "/api/v1/cohorts/#{empty.id}", headers: @headers }
    assert_response :success
    refute response.parsed_body["cohort"].key?("study_helper_conversations_available"), "no conversations and the helper off"
    as_user(@learner) { get "/api/v1/cohorts/#{@cohort.id}", headers: @headers }
    refute response.parsed_body.fetch("cohort", {}).key?("study_helper_conversations_available"), "a learner never gets the tab"
  end

  # The owner's alert path (#794).

  test "the platform owner, with no membership at the learner's school, opens the alerted conversation read-only, logged" do
    refute SchoolMembership.exists?(school_id: @school.id, user_id: @owner.id)
    alert_show(@owner, @worrying)
    assert_response :success
    conversation = response.parsed_body["conversation"]
    assert_equal [ @thread.id, "Ana Cruz", @cohort.id ], [ conversation["id"], conversation.dig("learner", "full_name"), conversation.dig("cohort", "id") ]
    assert_equal "Blocked: never shown to the student", conversation["messages"].find { |message| message["kind"] == "blocked" }["staff_label"]

    alert_transcript(@owner, @worrying)
    assert_response :success
    assert_equal expected_transcript, response.parsed_body["transcript"]

    assert_equal [ [ @owner.id, @school.id, @learner.id, @cohort.id, "alert_link" ], [ @owner.id, @school.id, @learner.id, @cohort.id, "transcript_copy" ] ],
      reads.order(:id).map { |event| [ event.actor_user_id, event.school_id, event.subject_user_id, event.cohort_id, event.payload_meta["access_path"] ] }
  end

  test "the alert route serves no one but the owner, and only through a worrying flag" do
    # An observer is stopped earlier, by the observer boundary (403).
    [ [ @other_admin, @other_school, 404 ], [ @admin, @school, 404 ], [ @instructor, @school, 404 ], [ @learner, @school, 404 ],
      [ @observer, @school, 403 ] ].each do |user, school, status|
      alert_show(user, @worrying, school: school)
      assert_equal status, response.status, "#{user.email}: open"
      alert_transcript(user, @worrying, school: school)
      assert_equal status, response.status, "#{user.email}: transcript"
      refute_includes response.body, "Ana"
    end
    assert_empty reads

    blocked_flag = @thread.flags.find_by!(kind: "blocked_reply")
    alert_show(@owner, blocked_flag)
    assert_response :not_found, "a flag that isn't worrying opens nothing"
    as_user(@owner, school: @other_school) { get "/api/v1/study_helper/alert_conversations/#{StudyHelperFlag.maximum(:id) + 1000}", headers: @headers }
    assert_response :not_found

    ENV["PLATFORM_OWNER_USER_ID"] = ""
    alert_show(@owner, @worrying)
    assert_response :not_found, "without the owner grant the route is closed to them too"
    assert_empty reads
  end

  # What staff see, and what the transcript holds.

  test "opening a conversation shows every turn: blocked replies marked, the code card as sent, steps, error turns, turns, flags and versions" do
    show(@instructor, @thread)
    assert_response :success
    conversation = response.parsed_body["conversation"]
    messages = conversation["messages"]
    assert_equal %w[student blocked corrective student discarded_worrying worrying_fixed student malformed], messages.map { |message| message["kind"] }
    assert_equal %w[student staff_only student student staff_only student staff_only staff_only], messages.map { |message| message["visibility"] }
    labels = messages.map { |message| message["staff_label"] }
    assert_equal [ nil, "Blocked: never shown to the student", nil, nil, "Blocked: never shown to the student", nil, nil,
      "Blocked: never shown to the student" ], labels
    assert_equal StudyHelperMessage::NEVER_SHOWN_LABEL, labels[1]
    assert_equal "BLOCKED-REPLY total = total + item", messages[1]["body"], "staff read the blocked reply"
    assert_equal [ 0, 0, 0, 1, 1, 1, 1, 1 ], messages.map { |message| message["ladder_step"] }
    assert_equal [ true, false, false, false, false, false, false, false ], messages.map { |message| message["error_turn"] }
    assert_equal %w[completed completed completed worrying worrying worrying provider_failed provider_failed], messages.map { |message| message["turn_status"] }
    assert_equal({ "source" => "handoff", "files" => [ { "path" => "main.py", "content" => CODE } ],
      "run" => { "at" => "2026-12-09T01:59:00Z", "status" => "error", "output" => OUTPUT } }, messages.first["code_card"])
    assert_equal [ "email" ], messages.first["redacted"]
    assert_equal StudyHelper::VersionSet.current, messages.first["version_set"]
    assert_equal [ [ "blocked_reply", nil ], [ "worrying", { "state" => "failed", "attempts" => 3, "last_error" => "email_rejected" } ],
      [ "blocked_reply", nil ] ], conversation["flags"].map { |flag| [ flag["kind"], flag["alert"] ] }
    assert_equal [ 4, true, 2 ], conversation.values_at("highest_step", "learner_visible", "answer_request_count")

    refute_includes response.body, "check_outcome"
    refute_includes response.body, "inline_code", "the reply check's rule codes stay on the server"
    refute_includes response.body, "d" * 64, "the code card's digest isn't sent"
    refute_includes response.body, "segment_id", "redaction positions aren't sent"
  end

  test "Copy transcript is the exact plain text the student saw, with no staff-only message" do
    transcript(@admin, @thread)
    assert_response :success
    assert_equal expected_transcript, response.parsed_body["transcript"]
    assert_no_staff_only!(response.body)
    refute_includes response.body, "check_outcome"

    transcript(@admin, @staff_only)
    assert_equal <<~TEXT, response.parsed_body["transcript"]
      Hint helper conversation
      Learner: Ana Cruz
      Exercise: Sum a list (Loops)
      Started: Dec 9, 2026, 12:10 PM ChST

      (The learner saw no messages in this conversation.)
    TEXT
    assert_no_staff_only!(response.body)
  end

  test "expired content is left out of the staff view and the transcript and marked" do
    @thread.messages.where(kind: %w[student corrective]).update_all(content_expires_at: 1.minute.ago)
    show(@admin, @thread)
    first = response.parsed_body.dig("conversation", "messages").first
    assert_equal [ nil, true, nil ], first.values_at("body", "expired", "code_card")
    transcript(@admin, @thread)
    text = response.parsed_body["transcript"]
    assert_includes text, "Ana Cruz, Dec 9, 2026, 12:00 PM ChST:\n(This message has expired.)"
    refute_includes text, "My loop prints 0"
  end

  # Invariant: every read writes exactly one log entry, with no message text.

  test "every open and every transcript copy writes exactly one conversation_read event with the reader and the time" do
    show(@instructor, @thread)
    assert_equal 1, reads.count
    travel 5.minutes
    transcript(@admin, @thread)
    show(@admin, @thread)
    list(@admin)
    list(@admin, flag: "worrying")
    assert_equal 3, reads.count, "the list holds no message text and isn't a read of one"

    events = reads.order(:id).to_a
    assert_equal [ [ @instructor.id, "thread" ], [ @admin.id, "transcript_copy" ], [ @admin.id, "thread" ] ],
      events.map { |event| [ event.actor_user_id, event.payload_meta["access_path"] ] }
    assert_equal [ Time.utc(2026, 12, 9, 2, 0, 0), Time.utc(2026, 12, 9, 2, 5, 0), Time.utc(2026, 12, 9, 2, 5, 0) ],
      events.map { |event| event.created_at.change(usec: 0) }
    events.each do |event|
      assert_equal [ @school.id, "study_helper", @learner.id, @cohort.id ], [ event.school_id, event.feature_key, event.subject_user_id, event.cohort_id ]
      assert_equal({ "conversation_id" => @thread.id, "lesson_id" => @lesson.id, "content_block_id" => @block.id,
        "access_path" => event.payload_meta["access_path"] }, event.payload_meta)
      assert_operator event.expires_at, :>, 11.months.from_now
      text = event.attributes.to_json
      (STAFF_ONLY + [ "My loop prints 0", "Ana" ]).each { |words| refute_includes text, words }
    end
  end

  test "a read whose log can't be written returns nothing" do
    AiAuditEvent.stub(:create!, ->(*) { raise ActiveRecord::StatementInvalid, "audit write failed" }) do
      assert_raises(ActiveRecord::StatementInvalid) { show(@admin, @thread) }
      assert_raises(ActiveRecord::StatementInvalid) { transcript(@admin, @thread) }
    end
  end

  test "a conversation past its metadata expiry reads as gone everywhere, before the purge, and nothing is logged" do
    @thread.update_columns(metadata_expires_at: 1.minute.ago)
    show(@admin, @thread)
    assert_response :not_found
    transcript(@admin, @thread)
    assert_response :not_found
    alert_show(@owner, @worrying)
    assert_response :not_found
    alert_transcript(@owner, @worrying)
    assert_response :not_found
    as_user(@learner) { get "/api/v1/study_helper/threads/#{@thread.id}", headers: @headers }
    assert_response :not_found
    list(@admin)
    assert_equal [ @staff_only.id, @classmates.id ], response.parsed_body["conversations"].map { |row| row["id"] }
    assert_equal 0, response.parsed_body.dig("filter_counts", "worrying")
    list(@admin, flag: "worrying")
    assert_empty response.parsed_body["conversations"]
    assert_empty reads

    # An expired flag no longer opens its live thread through the alert route, or counts.
    @thread.update_columns(metadata_expires_at: 1.year.from_now)
    @worrying.update_columns(metadata_expires_at: 1.minute.ago)
    alert_show(@owner, @worrying)
    assert_response :not_found
    list(@admin, flag: "worrying")
    assert_empty response.parsed_body["conversations"]
    show(@admin, @thread)
    assert_equal %w[blocked_reply blocked_reply], response.parsed_body.dig("conversation", "flags").map { |flag| flag["kind"] }

    StudyHelperThread.where(cohort_id: @cohort.id).update_all(metadata_expires_at: 1.minute.ago)
    as_user(@admin) { get "/api/v1/cohorts/#{@cohort.id}", headers: @headers }
    refute response.parsed_body["cohort"].key?("study_helper_conversations_available"), "only expired conversations left"
  end

  test "in maintenance, opening a conversation or copying its transcript is refused, since its log can't be written" do
    # Signed in before maintenance, so authentication isn't what refuses them.
    list(@admin)
    as_user(@owner, school: @other_school) { get "/api/v1/notifications", headers: @headers }
    assert_response :success
    MaintenanceMode.reset_cache!
    MaintenanceMode.enable!(reason: "test", updated_by: "test")
    list(@admin)
    assert_response :success, "the list writes nothing and stays readable"
    show(@admin, @thread)
    assert_response :service_unavailable
    transcript(@admin, @thread)
    assert_response :service_unavailable
    assert_no_staff_only!(response.body)
    refute_includes response.body, "My loop prints 0"
    assert_empty reads

    # The platform owner is exempt from maintenance and may write, so the
    # owner's read goes ahead and is logged like any other.
    alert_show(@owner, @worrying)
    assert_response :success
    assert_equal [ [ @owner.id, "alert_link" ] ], reads.map { |event| [ event.actor_user_id, event.payload_meta["access_path"] ] }
  ensure
    MaintenanceMode.disable!(updated_by: "test")
    MaintenanceMode.reset_cache!
  end

  # The list.

  test "the list shows learner, exercise, dates, message count, highest step and flags, newest first" do
    list(@instructor)
    assert_response :success
    body = response.parsed_body
    assert_equal [ 1, 25, 3 ], body.values_at("page", "per_page", "total_count")
    rows = body["conversations"]
    assert_equal [ @staff_only.id, @classmates.id, @thread.id ], rows.map { |row| row["id"] }
    row = rows.last
    assert_equal({ "id" => @learner.id, "full_name" => "Ana Cruz" }, row["learner"])
    assert_equal({ "content_block_id" => @block.id, "title" => "Sum a list", "lesson_id" => @lesson.id, "lesson_title" => "Loops" }, row["exercise"])
    assert_equal [ "2026-12-09T02:00:00Z", "2026-12-09T02:07:00Z", 8, 4 ], row.values_at("started_at", "last_message_at", "message_count", "highest_step")
    assert_equal %w[blocked_reply worrying], row["flags"]
    assert_equal %w[reached_step_4 repeated_answer_requests many_new_threads], rows.second["flags"]
    assert_equal({ "flagged" => 3, "blocked_reply" => 2, "reached_step_4" => 1, "repeated_answer_requests" => 1, "many_new_threads" => 1,
      "worrying" => 1, "ask_leon" => 0 }, body["filter_counts"])
    assert_no_staff_only!(response.body)
    refute_includes response.body, "My loop prints 0", "the list holds no message text"
  end

  test "each flag filter shows only the conversations with that flag" do
    expected = {
      "flagged" => [ @staff_only, @classmates, @thread ], "blocked_reply" => [ @staff_only, @thread ], "reached_step_4" => [ @classmates ],
      "repeated_answer_requests" => [ @classmates ], "many_new_threads" => [ @classmates ], "worrying" => [ @thread ], "ask_leon" => []
    }
    expected.each do |flag, threads|
      list(@admin, flag: flag)
      assert_response :success
      assert_equal threads.map(&:id), response.parsed_body["conversations"].map { |row| row["id"] }, flag
      assert_equal threads.size, response.parsed_body["total_count"], flag
    end
    list(@admin, flag: "everything")
    assert_response :unprocessable_entity
    list(@admin, page: 0)
    assert_response :unprocessable_entity
    list(@admin, page: 10_001)
    assert_response :unprocessable_entity
    assert_equal "invalid_page", response.parsed_body["code"]
    list(@admin, page: 10_000)
    assert_response :success
    assert_empty response.parsed_body["conversations"]
  end

  test "the list is paginated, and a page costs the same number of queries whatever its length" do
    big = cohort!("Big Cohort")
    learners = 26.times.map { |index| learner!("big#{index}", big) }
    learners.first(2).each { |learner| flagged_thread!(learner, big) }
    list(@admin, cohort: big) # warm the per-process caches first
    small_queries = count_queries { list(@admin, cohort: big) }
    assert_equal 2, response.parsed_body["conversations"].size

    learners.drop(2).each { |learner| flagged_thread!(learner, big) }
    full_queries = count_queries { list(@admin, cohort: big) }
    assert_equal 25, response.parsed_body["conversations"].size
    assert_equal 26, response.parsed_body["total_count"]
    assert_equal small_queries, full_queries, "no query per row"
    assert_operator full_queries, :<=, 20, "a page is a fixed handful of queries"

    list(@admin, cohort: big, page: 2)
    assert_equal 1, response.parsed_body["conversations"].size
    list(@admin, cohort: big, page: 3)
    assert_empty response.parsed_body["conversations"]
  end

  test "opening a conversation costs the same number of queries whatever its length" do
    short = flagged_thread!(@classmate, @cohort)
    show(@admin, short) # warm the per-process caches first
    short_queries = count_queries { show(@admin, short) }
    long = flagged_thread!(@classmate, @cohort, turns: 12)
    long_queries = count_queries { show(@admin, long) }
    assert_equal 24, response.parsed_body.dig("conversation", "messages").size
    assert_equal short_queries, long_queries, "no query per message"
    assert_operator long_queries, :<=, 20
  end

  private

  def expected_transcript
    <<~TEXT
      Hint helper conversation
      Learner: Ana Cruz
      Exercise: Sum a list (Loops)
      Started: Dec 9, 2026, 12:00 PM ChST

      Ana Cruz, Dec 9, 2026, 12:00 PM ChST:
      My loop prints 0. Can I have a hint?

      Hint helper, Dec 9, 2026, 12:01 PM ChST:
      What does `total` hold after the first pass?

      Ana Cruz, Dec 9, 2026, 12:05 PM ChST:
      Everything is too much today.

      Hint helper, Dec 9, 2026, 12:05 PM ChST:
      #{StudyHelper::WorryingText.text}
    TEXT
  end

  def assert_no_staff_only!(body)
    STAFF_ONLY.each { |text| refute_includes body, text }
  end

  def reads = AiAuditEvent.where(event_type: "conversation_read")

  # Ana's conversation: a completed turn with a blocked reply and its
  # corrective, a worrying turn whose model reply was discarded, and a
  # malformed reply kept for staff. Then a staff-only thread of hers, a
  # flagged conversation of Ben's and one in the other cohort.
  def build_conversations
    now = Time.current
    @thread = thread!(@learner, @cohort, created_at: now, highest_step: 4, answer_request_count: 2)
    first = turn!(@thread, "completed")
    card = { "source" => "handoff", "files" => [ { "path" => "main.py", "content" => CODE } ],
      "run" => { "at" => "2026-12-09T01:59:00Z", "status" => "error", "output" => OUTPUT }, "digest" => "d" * 64,
      "redactions" => [ { "segment_id" => "output", "category" => "email", "start" => 1, "end" => 5 } ] }
    check = { "flags" => { "worrying" => false, "answer_request" => false }, "rules" => [ "inline_code" ] }
    messages = [
      row(first, "student", "student", "student", "My loop prints 0. Can I have a hint?", now, code_card: card, error_turn: true),
      row(first, "assistant", "blocked", "staff_only", STAFF_ONLY[0], now + 1.minute, check_outcome: check),
      row(first, "assistant", "corrective", "student", "What does `total` hold after the first pass?", now + 1.minute, check_outcome: check)
    ]
    second = turn!(@thread, "worrying")
    messages += [
      row(second, "student", "student", "student", "Everything is too much today.", now + 5.minutes, ladder_step: 1),
      row(second, "assistant", "discarded_worrying", "staff_only", STAFF_ONLY[1], now + 5.minutes, ladder_step: 1,
        check_outcome: { "flags" => { "worrying" => true } }),
      row(second, "assistant", "worrying_fixed", "student", StudyHelper::WorryingText.text, now + 5.minutes, ladder_step: 1)
    ]
    third = turn!(@thread, "provider_failed")
    messages += [
      row(third, "student", "student", "staff_only", STAFF_ONLY[4], now + 7.minutes, ladder_step: 1),
      row(third, "assistant", "malformed", "staff_only", STAFF_ONLY[2], now + 7.minutes, ladder_step: 1)
    ]
    saved = StudyHelperMessage.create_quietly!(messages)
    @thread.update!(last_message_at: now + 7.minutes, message_count: 4)
    flag!(@thread, "blocked_reply", first, saved[1], now + 1.minute)
    @worrying = flag!(@thread, "worrying", second, saved[4], now + 5.minutes, alert_state: "failed", alert_attempts: 3, alert_last_error: "email_rejected")
    flag!(@thread, "blocked_reply", third, saved[7], now + 7.minutes)

    @staff_only = thread!(@learner, @cohort, created_at: now + 10.minutes, learner_visible: false)
    hidden = turn!(@staff_only, "unavailable")
    kept = StudyHelperMessage.create_quietly!([
      row(hidden, "student", "student", "staff_only", "STAFF-ONLY-STUDENT still stuck", now + 10.minutes),
      row(hidden, "assistant", "suppressed", "staff_only", STAFF_ONLY[3], now + 10.minutes)
    ])
    flag!(@staff_only, "blocked_reply", hidden, kept.last, now + 10.minutes)

    @classmates = flagged_thread!(@classmate, @cohort, at: now + 8.minutes)
    @elsewhere_thread = flagged_thread!(@elsewhere, @other_cohort, kinds: %w[ask_leon], at: now + 9.minutes)
  end

  # A learner-visible conversation of turns questions and replies, with the
  # given flags.
  def flagged_thread!(learner, cohort, kinds: %w[reached_step_4 repeated_answer_requests many_new_threads], at: Time.current, turns: 1)
    thread = thread!(learner, cohort, created_at: at, highest_step: 4)
    rows = turns.times.flat_map do |index|
      turn = turn!(thread, "completed")
      [ row(turn, "student", "student", "student", "Question #{index}", at), row(turn, "assistant", "reply", "student", "Hint #{index}", at) ]
    end
    saved = StudyHelperMessage.create_quietly!(rows)
    thread.update!(message_count: saved.size)
    kinds.each { |kind| flag!(thread, kind, saved.last.turn, saved.last, at) }
    thread
  end

  def thread!(learner, cohort, created_at:, learner_visible: true, highest_step: 0, answer_request_count: 0)
    StudyHelperThread.create!(school: @school, cohort: cohort, user: learner, curriculum: @curriculum, content_block: @block,
      learner_visible: learner_visible, ladder_step: highest_step, highest_step: highest_step, answer_request_count: answer_request_count,
      last_message_at: created_at, created_at: created_at, metadata_expires_at: created_at + 1.year)
  end

  def turn!(thread, status)
    StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: thread.user, cohort: thread.cohort, thread: thread,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64, status: status,
      deadline_at: Time.current + 1.minute, completed_at: Time.current, metadata_expires_at: Time.current + 1.year
    )
  end

  def row(turn, role, kind, visibility, body, at, ladder_step: 0, code_card: nil, error_turn: false, check_outcome: {})
    { school_id: @school.id, thread_id: turn.thread_id, turn_id: turn.id, role: role, kind: kind, visibility: visibility, body: body,
      code_card: code_card, error_turn: error_turn, check_outcome: check_outcome, ladder_step: ladder_step,
      redactions: [], content_expires_at: at + 90.days, created_at: at, **StudyHelper::VersionSet.current.transform_keys(&:to_sym) }
  end

  def flag!(thread, kind, turn, message, at, alert_state: nil, **alert)
    StudyHelperFlag.create!(school: @school, thread: thread, kind: kind, turn: turn, message: message, created_at: at,
      metadata_expires_at: at + 1.year, alert_state: alert_state || (kind == "worrying" ? "in_app_only" : "none"), **alert)
  end

  def cohort!(name)
    Cohort.create!(name: name, curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)
  end

  def learner!(name, cohort)
    user = User.create!(clerk_id: "shconv_#{name}_#{SecureRandom.hex(3)}", email: "#{name}-#{SecureRandom.hex(3)}@example.test", role: :student,
      first_name: name.capitalize, last_name: "Cruz")
    @school.school_memberships.create!(user: user, role: :student, state: :active)
    Enrollment.create!(user: user, cohort: cohort, status: :active, joined_at: 2.days.ago)
    user
  end

  def member!(role, school)
    user = User.create!(clerk_id: "shconv_#{role}_#{SecureRandom.hex(3)}", email: "#{role}-#{SecureRandom.hex(3)}@example.test", role: role)
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def list(user, school: @school, cohort: @cohort, **params)
    as_user(user, school: school) { get "/api/v1/study_helper/conversations", params: { cohort_id: cohort.id, **params }, headers: @headers }
  end

  def show(user, thread, school: @school)
    as_user(user, school: school) { get "/api/v1/study_helper/conversations/#{thread.is_a?(Integer) ? thread : thread.id}", headers: @headers }
  end

  def transcript(user, thread, school: @school)
    as_user(user, school: school) { get "/api/v1/study_helper/conversations/#{thread.id}/transcript", headers: @headers }
  end

  def alert_show(user, flag, school: @other_school)
    as_user(user, school: school) { get "/api/v1/study_helper/alert_conversations/#{flag.id}", headers: @headers }
  end

  def alert_transcript(user, flag, school: @other_school)
    as_user(user, school: school) { get "/api/v1/study_helper/alert_conversations/#{flag.id}/transcript", headers: @headers }
  end

  # Every query the block makes, cached or not: the test's query cache can
  # answer a repeat, and a query per row is still a query per row.
  def count_queries(&block)
    count = 0
    counter = lambda do |*, payload|
      next if %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(?:BEGIN|COMMIT|SAVEPOINT|RELEASE|ROLLBACK)/i)
      count += 1
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    count
  end

  def as_user(user, school: @school, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
