require "test_helper"
require "minitest/mock"

# Still stuck? Ask Leon for cohorts with the Support queue (p1.23; spec
# "Hand-off", design note section 12 and G6).
#
# The invariants these tests hold:
# - Who can link: only the conversation's own learner, and only to their own
#   request on the same exercise and cohort. Other learners, staff, observers
#   and other schools are refused, and nothing is written.
# - Who can open: staff open a linked conversation only under the
#   conversation read rules, and every open is logged. Anyone else gets a 404
#   and no content, and nothing is logged.
# - Follow-up, not duplicate: an open or acknowledged request on the exercise
#   gets the learner's follow-up, never a second request. A retried send
#   returns what the first saved and notifies nobody again. (Concurrent sends:
#   study_helper_ask_leon_races_test.rb.)
# - The Ask Leon flag: raised exactly once per conversation and request.
# - Expiry: an expired or purged conversation reads "expired" on the request,
#   with no content and no error.
class StudyHelperAskLeonTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS].freeze
  PREFILL = "I'm still stuck on Sum a list after the hints.".freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-ask-#{SecureRandom.hex(3)}", name: "Ask School", time_zone: School.csg.time_zone)
    @other_school = School.create!(slug: "sh-ask-b-#{SecureRandom.hex(3)}", name: "Ask School B", time_zone: School.csg.time_zone)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@other_school.slug}"

    @curriculum = Curriculum.create!(name: "Synthetic Python Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up `items` into `total`.", solution: "total = sum(items)")
    @other_block = @lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Count items", body: "Count them.")
    @reading = @lesson.content_blocks.create!(block_type: :text, position: 2, title: "About loops", body: "Loops repeat.")
    @cohort = cohort!("Guided Cohort")
    @other_cohort = cohort!("Other Cohort")

    @learner = learner!("ana", @cohort)
    @classmate = learner!("ben", @cohort)
    @admin = member!(:admin, @school)
    @instructor = member!(:instructor, @school)
    @other_instructor = member!(:instructor, @school)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @school.id)
    CohortInstructorAssignment.create!(user: @other_instructor, cohort: @other_cohort, school_id: @school.id)
    @cohort.update!(support_instructor: @instructor)
    @observer = User.create!(clerk_id: "shask_obs_#{SecureRandom.hex(3)}", email: "obs-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @other_admin = member!(:admin, @other_school)

    @thread = thread!(@learner, @cohort)
    @second_thread = thread!(@learner, @cohort)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  # Creating and following up.

  test "the learner's Ask Leon creates a help request on the exercise, links the conversation, flags it and tells staff" do
    ask(@learner, thread: @thread)
    assert_response :created
    OpenapiContract.validate_request!(request)
    body = response.parsed_body
    assert_equal "created", body["outcome"]
    assert_equal false, body["replayed"]

    request = HelpRequest.find(body.dig("help_request", "id"))
    assert_equal [ @learner.id, @cohort.id, @school.id ], [ request.student_id, request.cohort_id, request.school_id ]
    assert_equal [ "exercise", "primary", @block.id, "Sum a list" ], [ request.context_type, request.context_source, request.context_id, request.context_label ]
    assert_equal [ PREFILL, "open", "concept", "normal" ], [ request.message, request.status, request.category, request.urgency ]
    assert_equal [ [ @thread.id, nil ] ], links(request).map { |link| [ link.thread_id, link.help_request_reply_id ] }
    assert_equal [ [ @thread.id, request.id ] ], ask_flags.map { |flag| [ flag.thread_id, flag.help_request_id ] }
    assert Notification.exists?(user: @instructor, notifiable: request), "the cohort's staff are told, as for any request"
    refute body["help_request"].key?("conversation_links"), "the learner's copy carries no link list"
  end

  test "a second Ask Leon from another conversation follows up the open request and links that conversation too" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))

    ask(@learner, thread: @second_thread, message: "Still stuck after more hints.")
    assert_response :created
    assert_equal [ "followed_up", request.id ], [ response.parsed_body["outcome"], response.parsed_body.dig("help_request", "id") ]
    assert_equal 1, HelpRequest.where(student: @learner).count, "never a second request"
    reply = request.replies.reload.sole
    assert_equal [ @learner.id, "Still stuck after more hints." ], [ reply.author_id, reply.body ]
    assert_equal [ [ @thread.id, nil ], [ @second_thread.id, reply.id ] ], links(request).map { |link| [ link.thread_id, link.help_request_reply_id ] }
    assert_equal [ @thread.id, @second_thread.id ].sort, ask_flags.map(&:thread_id).sort
    assert Notification.exists?(user: @instructor, notifiable: request)
  end

  test "an acknowledged request is followed up too" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    assert request.acknowledge!(@instructor)

    ask(@learner, thread: @second_thread)
    assert_equal "followed_up", response.parsed_body["outcome"]
    assert_equal [ request.id ], HelpRequest.where(student: @learner).pluck(:id)
    assert_equal "acknowledged", request.reload.status, "a follow-up changes no status"
  end

  test "asking again from the same conversation adds a follow-up but no second link or flag" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    ask(@learner, thread: @thread, message: "Tried that too.")

    assert_equal "followed_up", response.parsed_body["outcome"]
    assert_equal [ "Tried that too." ], request.replies.reload.map(&:body)
    assert_equal 1, links(request).size
    assert_equal 1, ask_flags.size, "the flag is raised once per conversation and request"
  end

  test "a request the page's Ask for help made is followed up, and gets the link and flag" do
    request = HelpRequest.create!(student: @learner, cohort: @cohort, context_type: :exercise, context_source: :primary, context_id: @block.id,
      context_label: "Sum a list", context_path: "/lessons/#{@lesson.id}", category: :technical, message: "My loop prints 0.")
    ask(@learner, thread: @thread)

    assert_equal [ "followed_up", request.id ], [ response.parsed_body["outcome"], response.parsed_body.dig("help_request", "id") ]
    assert_equal [ @thread.id ], links(request).map(&:thread_id)
    assert_equal [ request.id ], ask_flags.map(&:help_request_id)
  end

  test "a request another path creates first, after the lookup, is followed up instead of duplicated" do
    other = nil
    looked = 0
    real = StudyHelper::AskLeon.method(:active_request)
    lookup = lambda do |*args|
      looked += 1
      next real.call(*args) unless looked == 1

      # Not visible yet when looked up; committed by the time this send creates.
      other = HelpRequest.create!(student: @learner, cohort: @cohort, context_type: :exercise, context_source: :primary, context_id: @block.id,
        context_label: "Sum a list", context_path: "/lessons/#{@lesson.id}", category: :concept, message: "From the page.")
      nil
    end
    StudyHelper::AskLeon.stub(:active_request, lookup) { ask(@learner, thread: @thread) }

    assert_response :created
    assert_equal [ "followed_up", other.id ], [ response.parsed_body["outcome"], response.parsed_body.dig("help_request", "id") ]
    assert_equal [ other.id ], HelpRequest.where(student: @learner).pluck(:id)
    assert_equal [ @thread.id ], links(other).map(&:thread_id)
  end

  test "when the request that won the race closes before this send finds it, the create runs again instead of failing" do
    other = nil
    looked = 0
    real = StudyHelper::AskLeon.method(:active_request)
    lookup = lambda do |*args|
      looked += 1
      case looked
      when 1
        other = HelpRequest.create!(student: @learner, cohort: @cohort, context_type: :exercise, context_source: :primary, context_id: @block.id,
          context_label: "Sum a list", context_path: "/lessons/#{@lesson.id}", category: :concept, message: "From the page.")
        nil
      when 2
        other.cancel!
        real.call(*args)
      else real.call(*args)
      end
    end
    StudyHelper::AskLeon.stub(:active_request, lookup) { ask(@learner, thread: @thread) }

    assert_response :created
    assert_equal "created", response.parsed_body["outcome"]
    created = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    refute_equal other.id, created.id
    assert_equal [ "canceled", "open" ], [ other.reload.status, created.status ]
    assert_equal [ @thread.id ], links(created).map(&:thread_id)
  end

  test "after the request is resolved or canceled, Ask Leon opens a new one" do
    ask(@learner, thread: @thread)
    first = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    first.resolve!(@instructor, response: "Try printing total each pass.")

    ask(@learner, thread: @thread)
    assert_equal "created", response.parsed_body["outcome"]
    second = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    refute_equal first.id, second.id
    assert_equal [ first.id, second.id ].sort, ask_flags.map(&:help_request_id).sort, "one flag per request"
  end

  test "without a conversation Ask Leon still creates the request, with no link or flag" do
    ask(@learner, thread: nil)
    assert_response :created
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    assert_empty links(request)
    assert_empty ask_flags
  end

  test "a retried send returns what the first saved and notifies nobody again" do
    { "created" => [ @thread, "ask-create-#{SecureRandom.hex(6)}" ], "followed_up" => [ @second_thread, "ask-follow-#{SecureRandom.hex(6)}" ] }.each do |outcome, (thread, id)|
      ask(@learner, thread: thread, client_request_id: id)
      assert_equal [ outcome, false ], response.parsed_body.values_at("outcome", "replayed")
      counts = [ HelpRequest.count, HelpRequestReply.count, StudyHelperHelpRequestLink.count, StudyHelperFlag.count, Notification.count ]

      ask(@learner, thread: thread, client_request_id: id)
      assert_response :created
      assert_equal [ outcome, true ], response.parsed_body.values_at("outcome", "replayed")
      assert_equal counts, [ HelpRequest.count, HelpRequestReply.count, StudyHelperHelpRequestLink.count, StudyHelperFlag.count, Notification.count ]
    end
  end

  # Who can link.

  test "only the conversation's own learner links it: anyone else is refused and nothing is written" do
    denied = {
      "another learner, naming the conversation" => [ @classmate, @school, @thread, 404 ],
      "the cohort's instructor" => [ @instructor, @school, @thread, 403 ],
      "a school admin" => [ @admin, @school, @thread, 403 ],
      "an observer" => [ @observer, @school, @thread, 403 ],
      "another school's admin, at their own school" => [ @other_admin, @other_school, @thread, 403 ],
      "another school's admin, naming this school" => [ @other_admin, @school, @thread, 403 ]
    }
    denied.each do |name, (user, school, thread, status)|
      ask(user, thread: thread, school: school)
      assert_equal status, response.status, name
    end
    assert_nothing_written
  end

  test "the learner can't link a conversation from another exercise, cohort or school, or one they never saw" do
    elsewhere = { "another exercise" => thread!(@learner, @cohort, block: @other_block),
                  "a staff-only conversation" => thread!(@learner, @cohort, learner_visible: false),
                  "an expired conversation" => thread!(@learner, @cohort, expires_at: 1.minute.ago),
                  "a conversation that doesn't exist" => StudyHelperThread.maximum(:id) + 1000 }
    enrolled_elsewhere = Enrollment.create!(user: @learner, cohort: @other_cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: enrolled_elsewhere, curriculum_module: @module, unlocked: true)
    elsewhere["the learner's own conversation in another cohort"] = thread!(@learner, @other_cohort)
    other_school_learner = learner!("cy", cohort!("School B Cohort", school: @other_school), school: @other_school)
    elsewhere["another school's conversation"] = thread!(other_school_learner, other_school_learner.enrollments.first.cohort, school: @other_school)

    elsewhere.each do |name, thread|
      ask(@learner, thread: thread)
      assert_response :not_found, name
      assert_equal "thread_not_found", response.parsed_body["code"], name
    end
    assert_nothing_written
  end

  test "Ask Leon follows the course's support: no request without guided help, the help requests switch or an exercise" do
    enrollment = @learner.enrollments.find_by(cohort: @cohort)
    refusals = {
      "a self-paced cohort" => [ -> { @cohort.update!(course_delivery: :self_paced) }, -> { @cohort.update!(course_delivery: :guided) } ],
      "guided help that has ended" => [ -> { enrollment.update!(support_expires_at: 1.day.ago) }, -> { enrollment.update!(support_expires_at: nil) } ],
      "help requests switched off" => [ -> { @cohort.update!(settings: @cohort.settings.deep_merge("features" => { "help_requests" => false })) },
        -> { @cohort.update!(settings: @cohort.settings.deep_merge("features" => { "help_requests" => true })) } ]
    }
    refusals.each do |name, (change, undo)|
      change.call
      ask(@learner, thread: @thread)
      assert_response :forbidden, name
      undo.call
    end
    ask(@learner, thread: nil, block: @reading)
    assert_response :forbidden, "a reading block isn't an exercise"
    assert_nothing_written
  end

  test "a message is required and holds to the Support queue's 2,000 characters" do
    ask(@learner, thread: @thread, message: "   ")
    assert_response :unprocessable_entity
    ask(@learner, thread: @thread, message: "x" * 2_001)
    assert_response :unprocessable_entity
    assert_equal "message_too_long", response.parsed_body["code"]
    ask(@learner, thread: @thread, client_request_id: "short")
    assert_response :unprocessable_entity
    assert_nothing_written
  end

  # The panel names the exercise only where the learner could ask about it.

  test "the panel gives Ask Leon the exercise's name and the open request, for the learner's own readable exercise" do
    panel(@learner, @block)
    assert_response :success
    assert_equal({
      "exercise_label" => "Sum a list",
      "exercise_path" => "/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}#block-#{@block.id}",
      "open_help_request_id" => nil,
      "support_instructor_id" => nil
    }, response.parsed_body["ask_leon"])
    ask(@learner, thread: @thread)
    panel(@learner, @block)
    assert_equal response.parsed_body.dig("ask_leon", "open_help_request_id"), HelpRequest.where(student: @learner).sole.id
  end

  test "the panel gives no title for another course's block, an unpublished or locked one, or another cohort" do
    other_curriculum = Curriculum.create!(name: "Other Course", school_id: @school.id)
    other_lesson = Lesson.create!(curriculum_module: CurriculumModule.create!(curriculum: other_curriculum, name: "Elsewhere", position: 0,
      day_offset: 0, schedule_days: "daily"), title: "Other lesson", position: 0, release_day: 0)
    unpublished = Lesson.create!(curriculum_module: @module, title: "Draft lesson", position: 1, release_day: 0, published: false)
    locked_module = CurriculumModule.create!(curriculum: @curriculum, name: "Week ten", position: 1, day_offset: 70, schedule_days: "daily")
    locked = Lesson.create!(curriculum_module: locked_module, title: "Later lesson", position: 0, release_day: 0)
    ModuleAssignment.create!(enrollment: @learner.enrollments.find_by(cohort: @cohort), curriculum_module: locked_module, unlocked: false)
    blocks = {
      "another course's block" => other_lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "SECRET-OTHER-COURSE", body: "x"),
      "an unpublished lesson's block" => unpublished.content_blocks.create!(block_type: :exercise, position: 0, title: "SECRET-DRAFT", body: "x"),
      "a locked lesson's block" => locked.content_blocks.create!(block_type: :exercise, position: 0, title: "SECRET-LOCKED", body: "x")
    }
    blocks.each do |name, block|
      panel(@learner, block)
      assert_response :success, name
      assert_nil response.parsed_body["ask_leon"], name
      refute_includes response.body, "SECRET", name
    end

    panel(@learner, @block, cohort: @other_cohort)
    assert_response :forbidden, "a cohort the learner isn't in reads as missing"
    refute_includes response.body, "Sum a list"
  end

  test "a help request's links list nothing for a learner, an observer or another cohort's instructor, whoever asks" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    context = ->(user) { SchoolContext.from_membership(@school.school_memberships.find_by!(user: user)) }
    { "the learner" => @learner, "an observer" => @observer, "another cohort's instructor" => @other_instructor }.each do |name, viewer|
      assert_empty StudyHelper::ConversationAccess.help_request_links(viewer, context.call(viewer), request), name
    end
    assert_empty StudyHelper::ConversationAccess.help_request_links(@other_admin, SchoolContext.from_membership(@other_school.school_memberships.find_by!(user: @other_admin)), request),
      "another school's admin"
    assert_equal [ "available" ], StudyHelper::ConversationAccess.help_request_links(@instructor, context.call(@instructor), request).map { |link| link[:state] }
  end

  # Who can open.

  test "staff assigned to the cohort and school admins see the links and open the conversation, each open logged" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    ask(@learner, thread: @second_thread)
    first, second = links(request)

    [ @instructor, @admin ].each do |staff|
      show_request(staff, request)
      assert_response :success
      rows = response.parsed_body.dig("help_request", "conversation_links")
      assert_equal [ [ first.id, false, "available" ], [ second.id, true, "available" ] ], rows.map { |row| row.values_at("id", "from_follow_up", "state") }

      open_link(staff, first)
      assert_response :success
      assert_equal @thread.id, response.parsed_body.dig("conversation", "id")
      event = reads.order(:id).last
      assert_equal [ staff.id, @learner.id, @cohort.id ], [ event.actor_user_id, event.subject_user_id, event.cohort_id ]
      assert_equal({ "conversation_id" => @thread.id, "lesson_id" => @lesson.id, "content_block_id" => @block.id, "access_path" => "help_request_link" },
        event.payload_meta)

      open_link(staff, second, transcript: true)
      assert_response :success
      assert_includes response.parsed_body["transcript"], "Hint helper conversation"
      assert_equal "transcript_copy", reads.order(:id).last.payload_meta["access_path"]
    end
    assert_equal 4, reads.count
  end

  test "anyone without read rights gets a 404 or 403 and no content, the same as for a link that doesn't exist, and nothing is logged" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    link = links(request).sole

    denied = {
      "an instructor of another cohort" => [ @other_instructor, @school, 404 ],
      "the learner who asked" => [ @learner, @school, 403 ],
      "another learner" => [ @classmate, @school, 403 ],
      "an observer" => [ @observer, @school, 403 ],
      "another school's admin, at their own school" => [ @other_admin, @other_school, 404 ],
      "another school's admin, naming this school" => [ @other_admin, @school, 403 ]
    }
    denied.each do |name, (user, school, status)|
      [ false, true ].each do |transcript|
        open_link(user, link, school: school, transcript: transcript)
        assert_equal status, response.status, name
        refute_includes response.body, "Hint helper conversation", name
        refute_includes response.body, "My loop prints 0", name
      end
    end

    open_link(@other_instructor, link)
    found = [ response.status, response.parsed_body ]
    open_link(@other_instructor, StudyHelperHelpRequestLink.maximum(:id) + 1000)
    assert_equal found, [ response.status, response.parsed_body ], "ids can't be probed"
    assert_empty reads
  end

  test "the learner's own copy of the request and the other cohort's view list no links" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    show_request(@learner, request)
    assert_response :success
    refute response.parsed_body["help_request"].key?("conversation_links")
    show_request(@other_instructor, request)
    assert_response :not_found
  end

  test "in maintenance, opening a linked conversation or copying its transcript is refused, since its log can't be written" do
    ask(@learner, thread: @thread)
    link = links(HelpRequest.find(response.parsed_body.dig("help_request", "id"))).sole
    # Signed in before maintenance, so authentication isn't what refuses them.
    show_request(@admin, HelpRequest.find(link.help_request_id))
    assert_response :success
    MaintenanceMode.reset_cache!
    MaintenanceMode.enable!(reason: "test", updated_by: "test")
    [ false, true ].each do |transcript|
      open_link(@admin, link, transcript: transcript)
      assert_response :service_unavailable
      refute_includes response.body, "My loop prints 0"
    end
    assert_empty reads
  ensure
    MaintenanceMode.disable!(updated_by: "test")
    MaintenanceMode.reset_cache!
  end

  # Expiry.

  test "an expired or purged conversation reads as expired, with no content, and opening it is a 404" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    ask(@learner, thread: @second_thread)
    first, second = links(request)

    @thread.update_columns(metadata_expires_at: 1.minute.ago)
    StudyHelperThread.where(id: @second_thread.id).delete_all
    assert_nil second.reload.thread_id, "a purged thread leaves the link with no conversation"
    assert_nil StudyHelperFlag.find_by(thread_id: @second_thread.id), "the purged conversation's flag goes with it"

    show_request(@instructor, request)
    assert_response :success
    assert_equal [ [ first.id, "expired" ], [ second.id, "expired" ] ], response.parsed_body.dig("help_request", "conversation_links").map { |row| row.values_at("id", "state") }
    [ first, second ].each do |link|
      open_link(@instructor, link)
      assert_response :not_found
      refute_includes response.body, "My loop"
    end
    assert_empty reads
  end

  test "deleting the request deletes its links and keeps the conversation's flag with no request" do
    ask(@learner, thread: @thread)
    request = HelpRequest.find(response.parsed_body.dig("help_request", "id"))
    ask(@learner, thread: @second_thread)
    request.destroy!

    assert_empty StudyHelperHelpRequestLink.where(help_request_id: request.id)
    assert_equal [ nil, nil ], ask_flags.map(&:help_request_id)
    assert StudyHelperThread.exists?(@thread.id)
  end

  test "the cohort's deletion removes its requests, links, conversations and flags" do
    ask(@learner, thread: @thread)
    ask(@learner, thread: @second_thread)
    @cohort.destroy!

    assert_empty StudyHelperHelpRequestLink.all
    assert_empty StudyHelperFlag.all
    assert_empty StudyHelperThread.where(cohort_id: @cohort.id)
  end

  private

  def links(request) = StudyHelperHelpRequestLink.where(help_request_id: request.id).order(:created_at, :id).to_a
  def ask_flags = StudyHelperFlag.where(kind: "ask_leon").order(:id).to_a
  def reads = AiAuditEvent.where(event_type: "conversation_read")

  def assert_nothing_written
    assert_empty HelpRequest.where(cohort_id: [ @cohort.id, @other_cohort.id ])
    assert_empty StudyHelperHelpRequestLink.all
    assert_empty ask_flags
  end

  def thread!(learner, cohort, block: @block, learner_visible: true, expires_at: 1.year.from_now, school: @school)
    block = school_block(school) unless school == @school
    thread = StudyHelperThread.create!(school: school, cohort: cohort, user: learner, curriculum: block.lesson.curriculum_module.curriculum,
      content_block: block, learner_visible: learner_visible, ladder_step: 4, highest_step: 4, last_message_at: Time.current,
      metadata_expires_at: expires_at)
    StudyHelperMessage.create_quietly!([ message_row(thread, "student", "My loop prints 0. Can I have a hint?"), message_row(thread, "assistant", "What does total hold?") ])
    thread
  end

  def school_block(school)
    @school_blocks ||= {}
    @school_blocks[school.id] ||= begin
      curriculum = Curriculum.find_by!(school_id: school.id)
      lesson = Lesson.create!(curriculum_module: CurriculumModule.create!(curriculum: curriculum, name: "B", position: 0, day_offset: 0, schedule_days: "daily"),
        title: "B loops", position: 0, release_day: 0)
      lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "B sum", body: "Add.")
    end
  end

  def message_row(thread, role, body)
    { school_id: thread.school_id, thread_id: thread.id, turn_id: nil, role: role, kind: role == "student" ? "student" : "reply", visibility: "student", body: body,
      code_card: nil, error_turn: false, check_outcome: {}, ladder_step: 4, redactions: [], content_expires_at: 90.days.from_now, created_at: Time.current,
      **StudyHelper::VersionSet.current.transform_keys(&:to_sym) }
  end

  def cohort!(name, school: @school)
    curriculum = school == @school ? @curriculum : (Curriculum.find_by(school_id: school.id) || Curriculum.create!(name: "B Lab", school_id: school.id))
    Cohort.create!(name: name, curriculum: curriculum, school_id: school.id, start_date: Date.current - 7, status: :active, course_delivery: :guided)
  end

  def learner!(name, cohort, school: @school)
    user = User.create!(clerk_id: "shask_#{name}_#{SecureRandom.hex(3)}", email: "#{name}-#{SecureRandom.hex(3)}@example.test", role: :student,
      first_name: name.capitalize, last_name: "Cruz")
    school.school_memberships.create!(user: user, role: :student, state: :active)
    enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: @module, unlocked: true) if school == @school
    user
  end

  def member!(role, school)
    user = User.create!(clerk_id: "shask_#{role}_#{SecureRandom.hex(3)}", email: "#{role}-#{SecureRandom.hex(3)}@example.test", role: role)
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def ask(user, thread:, school: @school, block: @block, message: PREFILL, client_request_id: "ask-#{SecureRandom.hex(8)}")
    params = { cohort_id: @cohort.id, content_block_id: block.id, message: message, client_request_id: client_request_id }
    params[:thread_id] = thread.is_a?(Integer) ? thread : thread.id if thread
    as_user(user, school: school) { post "/api/v1/study_helper/ask_leon", params: params, headers: @headers, as: :json }
  end

  def panel(user, block, cohort: @cohort)
    as_user(user) { get "/api/v1/study_helper/panel", params: { cohort_id: cohort.id, content_block_id: block.id }, headers: @headers }
  end

  def show_request(user, request, school: @school)
    as_user(user, school: school) { get "/api/v1/help_requests/#{request.id}", headers: @headers }
  end

  def open_link(user, link, school: @school, transcript: false)
    id = link.is_a?(Integer) ? link : link.id
    as_user(user, school: school) { get "/api/v1/study_helper/help_request_links/#{id}#{'/transcript' if transcript}", headers: @headers }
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
