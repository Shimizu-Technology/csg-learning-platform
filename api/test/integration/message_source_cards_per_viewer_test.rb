require "test_helper"

# #24: while schools are active a message's source card is decided for each
# reader in their own school, both when they load messages and when a send is
# broadcast to them. Anyone who can't open the record there gets a neutral
# placeholder instead of its title or link.
class MessageSourceCardsPerViewerTest < ActionDispatch::IntegrationTest
  PLACEHOLDER = MessageSource::UNAVAILABLE_TITLE

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @hafa = School.create!(slug: "cards-hafa", name: "Hafa Cards", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,cards-hafa"

    @admin = person("admin", :admin)
    @teacher = person("teacher", :instructor)
    @outsider = person("outsider", :instructor)
    @student = person("student", :student)
    @other_student = person("other-student", :student)
    @classmate = person("classmate", :student)
    @hafa_admin = person("hafa-admin", :admin)
    # Learner in CSG, admin in Hafa.
    @dual = person("dual", :admin)
    @observer = person("observer", :student)
    { @admin => :admin, @teacher => :instructor, @outsider => :instructor, @student => :student, @other_student => :student, @classmate => :student, @dual => :student }
      .each { |user, role| @csg.school_memberships.create!(user: user, role: role, state: :active) }
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @hafa.school_memberships.create!(user: @hafa_admin, role: :admin, state: :active)
    @hafa.school_memberships.create!(user: @dual, role: :admin, state: :active)

    @curriculum = Curriculum.create!(name: "Cards Core", status: :active, school_id: @csg.id)
    mod = @curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = mod.all_lessons.create!(title: "Make decisions", position: 0, release_day: 0, published: true)
    @later = mod.all_lessons.create!(title: "Loops later", position: 1, release_day: 30, published: true)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Ticket prices", submission_type: :text_submission)
    @cohort = Cohort.create!(name: "Cards Cohort", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current - 5, status: :active)
    @other_cohort = Cohort.create!(name: "Cards Cohort B", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current - 5, status: :active)
    @cohort.cohort_instructor_assignments.create!(user: @teacher)
    @other_cohort.cohort_instructor_assignments.create!(user: @outsider)
    @enrollment = @cohort.enrollments.create!(user: @student, status: :active)
    @enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
    [ @classmate, @dual ].each { |user| @cohort.enrollments.create!(user: user, status: :active).module_assignments.create!(curriculum_module: mod, unlocked: true) }

    @submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block, text: "Synthetic answer", grade: "B")
    @other_enrollment = @other_cohort.enrollments.create!(user: @other_student, status: :active)
    @other_submission = Submission.create!(user: @other_student, enrollment: @other_enrollment, content_block: @block, text: "Other answer", grade: "A")
    @help_request = HelpRequest.create!(student: @student, cohort: @cohort, category: :concept, context_type: :lesson,
      context_id: @lesson.id, context_label: "Make decisions", context_path: "/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}",
      message: "Synthetic question")

    @workspace = Workspace.create!(name: "Cards WS", slug: "cards-ws-#{@cohort.id}", workspace_type: :cohort, cohort: @cohort, school_id: @csg.id)
    @channel = @workspace.channels.create!(name: "Class Chat", cohort: @cohort, school_id: @csg.id)
    @csg_context = ->(user) { SchoolContext.resolve(user: user, selector: "csg") }
    @staff_dm = conversation(@admin, @teacher, @student)
    @group = conversation(@teacher, @student, @classmate, @dual)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "staff see a submission or help request card only when they can teach its cohort" do
    submission_message = sourced_message(@staff_dm, @admin, @submission)
    help_message = sourced_message(@staff_dm, @admin, @help_request)
    # A record from a cohort the teacher doesn't teach (written before the attach rule).
    foreign_message = sourced_message(@staff_dm, @admin, @other_submission)

    { @admin => [ true, true ], @teacher => [ true, false ], @student => [ true, false ] }.each do |reader, (own_cohort, other_cohort)|
      cards = shown_cards(@staff_dm, reader)
      [ [ submission_message, own_cohort ], [ help_message, own_cohort ], [ foreign_message, other_cohort ] ].each do |message, visible|
        card = cards.fetch(message.id)
        label = "#{reader.last_name} #{message.source_type} #{message.source_id}"
        if visible
          assert_equal message.source_id, card["id"], label
          assert_equal "Make decisions", card["title"], label
          assert_nil card["unavailable"], label
        else
          assert_placeholder card, message, label
        end
      end
    end
  end

  test "a learner sees only their own submission, in reads and search" do
    message = sourced_message(@group, @teacher, @submission)

    assert_equal @submission.id, shown_cards(@group, @student).fetch(message.id)["id"]
    [ @classmate, @dual ].each do |reader|
      assert_placeholder shown_cards(@group, reader).fetch(message.id), message, reader.last_name

      get "/api/v1/messages/search?q=cardterm", headers: auth(reader, "csg")
      assert_response :success
      assert_placeholder response.parsed_body.fetch("results").find { |item| item["id"] == message.id }.fetch("source"), message
    end
  end

  test "a viewer whose selected school isn't the message's sees a placeholder" do
    message = sourced_message(@staff_dm, @admin, @submission)
    dual_hafa = SchoolContext.resolve(user: @dual, selector: "cards-hafa")
    hafa_admin = SchoolContext.resolve(user: @hafa_admin, selector: "cards-hafa")

    [ [ @dual, dual_hafa ], [ @hafa_admin, hafa_admin ], [ @dual, @csg_context.(@dual) ], [ @dual, nil ] ].each do |viewer, context|
      card = MessageJson.render(message, current_user: viewer, context: context, school_roles: {})[:source]
      assert_placeholder card.as_json, message, "#{viewer.last_name} in #{context&.school_slug.inspect}"
      preloaded = MessageSource.preload([ message ], viewer: viewer, context: context)
      assert_equal card, MessageSource.json(message, viewer: viewer, preloaded: preloaded, context: context)
    end
    # Someone else's context never stands in for the viewer's.
    assert_placeholder MessageSource.json(message, viewer: @outsider, context: @csg_context.(@admin)).as_json, message
    assert_placeholder MessageSource.json(message, viewer: @outsider, context: @csg_context.(@outsider)).as_json, message
    assert_equal @submission.id, MessageSource.json(message, viewer: @admin, context: @csg_context.(@admin))[:id]
    # A preload that didn't cover this record's cohort falls back to a fresh check.
    other = sourced_message(@staff_dm, @admin, @help_request)
    assert_equal @help_request.id, MessageSource.json(other, viewer: @admin, context: @csg_context.(@admin),
      preloaded: MessageSource.preload([ sourced_message(@staff_dm, @admin, @lesson) ], viewer: @admin, context: @csg_context.(@admin)))[:id]
    # Follow-up plans stay invisible rather than becoming a placeholder.
    intervention = SchoolContext::Request.set(context: @csg_context.(@teacher)) do
      Intervention.create!(enrollment: @enrollment, owner: @teacher, created_by: @admin, trigger_type: :manual, next_follow_up_at: 1.day.from_now)
    end
    plan = sourced_message(@staff_dm, @admin, intervention)
    assert_nil MessageSource.json(plan, viewer: @dual, context: dual_hafa)
    assert_nil MessageSource.json(plan, viewer: @student, context: @csg_context.(@student))
    assert_equal intervention.id, MessageSource.json(plan, viewer: @teacher, context: @csg_context.(@teacher))[:id]
  end

  test "a DM broadcast renders each recipient's card in their own school context" do
    @group.direct_conversation_members.create!(user: @admin, school_id: @csg.id)
    submission_message = sourced_message(@group, @teacher, @submission)
    foreign_message = sourced_message(@group, @admin, @other_submission)
    lesson_message = sourced_message(@group, @teacher, @later)

    cards = broadcast_cards(submission_message, sender: @teacher)
    assert_equal [ @teacher, @student, @classmate, @dual, @admin ].map(&:id).sort, cards.keys.sort
    [ @teacher, @admin, @student ].each { |reader| assert_equal @submission.id, cards.fetch(reader.id)["id"], reader.last_name }
    [ @classmate, @dual ].each { |reader| assert_placeholder cards.fetch(reader.id), submission_message, reader.last_name }

    # The sender's view never decides it: only the admin can teach the other cohort.
    cards = broadcast_cards(foreign_message, sender: @admin)
    assert_equal @other_submission.id, cards.fetch(@admin.id)["id"]
    [ @teacher, @student, @classmate, @dual ].each { |reader| assert_placeholder cards.fetch(reader.id), foreign_message, reader.last_name }

    # Staff read the unreleased lesson's title; learners get the untitled lesson,
    # decided for each learner rather than for the sender.
    cards = broadcast_cards(lesson_message, sender: @teacher)
    [ @teacher, @admin ].each { |reader| assert_equal [ "Loops later", @later.id ], cards.fetch(reader.id).values_at("title", "id") }
    [ @student, @classmate, @dual ].each { |reader| assert_equal [ "", nil ], cards.fetch(reader.id).values_at("title", "id") }
    @later.update_columns(release_day: 0)
    cards = broadcast_cards(lesson_message.reload, sender: @teacher)
    [ @student, @classmate, @dual ].each { |reader| assert_equal [ "Loops later", @later.id ], cards.fetch(reader.id).values_at("title", "id") }
  end

  test "a channel broadcast renders each recipient's card" do
    message = @channel.messages.create!(school_id: @csg.id, author: @teacher, body: "Channel cardterm")
    message.update_columns(source_type: "Submission", source_id: @submission.id)

    cards = broadcast_cards(message.reload, sender: @teacher)
    assert_equal @submission.id, cards.fetch(@teacher.id)["id"]
    assert_equal @submission.id, cards.fetch(@admin.id)["id"]
    assert_equal @submission.id, cards.fetch(@student.id)["id"]
    [ @classmate, @dual ].each { |reader| assert_placeholder cards.fetch(reader.id), message, reader.last_name }
  end

  test "a card shows exactly when the record's detail page would open" do
    intervention = SchoolContext::Request.set(context: @csg_context.(@teacher)) do
      Intervention.create!(enrollment: @enrollment, owner: @teacher, created_by: @admin, trigger_type: :manual, next_follow_up_at: 1.day.from_now)
    end
    # Legacy rows without a school, reachable only through a school-owned enrollment or cohort.
    legacy_submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @block, text: "Legacy answer")
    legacy_help = HelpRequest.create!(student: @student, cohort: @cohort, category: :concept, context_type: :lesson,
      context_id: @later.id, context_label: "Legacy question", context_path: "/lessons/#{@later.id}", message: "Legacy")
    legacy_plan = SchoolContext::Request.set(context: @csg_context.(@teacher)) do
      Intervention.create!(enrollment: @other_enrollment, owner: @outsider, created_by: @admin, trigger_type: :manual, next_follow_up_at: 1.day.from_now)
    end
    [ legacy_submission, legacy_help, legacy_plan ].each do |record|
      nulls = record.has_attribute?(:curriculum_id) ? { school_id: nil, curriculum_id: nil } : { school_id: nil }
      record.class.where(id: record.id).update_all(nulls)
      record.reload
    end

    records = {
      @submission => "/api/v1/submissions/#{@submission.id}",
      @other_submission => "/api/v1/submissions/#{@other_submission.id}",
      legacy_submission => "/api/v1/submissions/#{legacy_submission.id}",
      @help_request => "/api/v1/help_requests/#{@help_request.id}",
      legacy_help => "/api/v1/help_requests/#{legacy_help.id}",
      intervention => "/api/v1/interventions/#{intervention.id}",
      legacy_plan => "/api/v1/interventions/#{legacy_plan.id}"
    }
    messages = records.keys.to_h { |record| [ record, sourced_message(@staff_dm, @admin, record) ] }
    readers = [ @admin, @teacher, @outsider, @student, @classmate, @dual, @observer ]
    readers.each do |reader|
      context = @csg_context.(reader)
      preloaded = MessageSource.preload(messages.values, viewer: reader, context: context)
      records.each do |record, path|
        get path, headers: auth(reader, "csg")
        opens = response.status == 200
        label = "#{reader.last_name} #{record.class.name} #{record.id} (#{response.status})"
        [ preloaded, nil ].each do |preload|
          card = MessageSource.json(messages.fetch(record), viewer: reader, context: context, preloaded: preload)
          if opens
            assert_equal record.id, card&.fetch(:id), label
          elsif record.is_a?(Intervention)
            assert_nil card, label
          else
            assert_placeholder card.as_json, messages.fetch(record), label
          end
        end
      end
    end

    # The legacy rows never show, even to their owner and the admin.
    [ legacy_submission, legacy_help ].each do |record|
      [ @student, @admin ].each { |reader| assert_placeholder MessageSource.json(messages.fetch(record), viewer: reader, context: @csg_context.(reader)).as_json, messages.fetch(record) }
    end
    assert_nil MessageSource.json(messages.fetch(legacy_plan), viewer: @admin, context: @csg_context.(@admin))
  end

  test "a help request's owner who is staff in the selected school sees it only in cohorts they teach" do
    message = sourced_message(@staff_dm, @admin, @help_request)
    submission_message = sourced_message(@staff_dm, @admin, @submission)
    @csg.school_memberships.find_by!(user: @student).update!(role: :instructor)
    context = @csg_context.(@student)

    assert_placeholder MessageSource.json(message, viewer: @student, context: context).as_json, message
    get "/api/v1/help_requests/#{@help_request.id}", headers: auth(@student, "csg")
    assert_response :not_found
    # Their own submission still opens, as its page does for its author.
    assert_equal @submission.id, MessageSource.json(submission_message, viewer: @student, context: context)[:id]
    get "/api/v1/submissions/#{@submission.id}", headers: auth(@student, "csg")
    assert_response :success

    @cohort.cohort_instructor_assignments.create!(user: @student)
    assert_equal @help_request.id, MessageSource.json(message, viewer: @student, context: context)[:id]
  end

  test "observers see a submission card only where the observer rule opens the submission" do
    message = sourced_message(@staff_dm, @admin, @submission)
    context = @csg_context.(@observer)
    assert_equal @submission.id, MessageSource.json(message, viewer: @observer, context: context)[:id]

    @lesson.update_columns(published: false)
    assert_placeholder MessageSource.json(message.reload, viewer: @observer, context: context).as_json, message
    get "/api/v1/submissions/#{@submission.id}", headers: auth(@observer, "csg")
    assert_response :not_found
    # A help request isn't theirs, and observers aren't staff.
    help = sourced_message(@staff_dm, @admin, @help_request)
    assert_placeholder MessageSource.json(help, viewer: @observer, context: context).as_json, help
  end

  test "a learner's own help request hides with its cohort's help request switch" do
    message = sourced_message(@staff_dm, @admin, @help_request)
    @cohort.update!(settings: (@cohort.settings || {}).merge("features" => { "help_requests" => false }))
    assert_placeholder MessageSource.json(message.reload, viewer: @student, context: @csg_context.(@student)).as_json, message
    assert_equal @help_request.id, MessageSource.json(message, viewer: @teacher, context: @csg_context.(@teacher))[:id]
    cards = broadcast_cards(message, sender: @admin)
    assert_placeholder cards.fetch(@student.id), message
    assert_equal @help_request.id, cards.fetch(@teacher.id)["id"]
  end

  test "card resolution costs the same however many messages or recipients there are" do
    shown_cards(@staff_dm, @teacher) # first sign-in writes aren't part of the read
    reads = [ 3, 9 ].map do |count|
      conversation = conversation(@teacher, @student)
      count.times { |index| sourced_message(conversation, @teacher, [ @submission, @help_request, @lesson ][index % 3]) }
      count_queries { get "/api/v1/direct_conversations/#{conversation.id}", headers: auth(@teacher, "csg") }
    end
    assert_equal reads.first, reads.last, "conversation read queries by message count"
    puts "QC read #{reads.inspect}" if ENV["QUERY_COUNTS"]

    # A learner's lesson cards spanning more conversation cohorts cost the same.
    third_cohort = Cohort.create!(name: "Cards Cohort C", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current - 5, status: :active)
    [ @other_cohort, third_cohort ].each { |cohort| cohort.enrollments.create!(user: @student, status: :active) }
    lesson_cards = [ @cohort, @other_cohort, third_cohort ].map do |cohort|
      workspace = cohort == @cohort ? @workspace : Workspace.create!(name: "WS #{cohort.id}", slug: "cards-ws-#{cohort.id}", workspace_type: :cohort, cohort: cohort, school_id: @csg.id)
      dm = conversation(@teacher, @student, workspace: workspace)
      [ sourced_message(dm, @teacher, @lesson), sourced_message(dm, @teacher, @later) ]
    end
    spans = [ lesson_cards.first, lesson_cards.flatten ].map do |messages|
      fresh = Message.where(id: messages.map(&:id)).to_a
      context = @csg_context.(@student)
      count_queries { MessageSource.preload(fresh, viewer: @student, context: context) }
    end
    puts "QC learner lesson cohorts #{spans.inspect}" if ENV["QUERY_COUNTS"]
    # The batch decides each lesson and cohort as the one-lesson rule does.
    @other_cohort.enrollments.find_by!(user: @student).module_assignments.create!(curriculum_module: @lesson.curriculum_module, unlocked: true)
    context = @csg_context.(@student)
    batched = MessageSource.preload(Message.where(id: lesson_cards.flatten.map(&:id)).to_a, viewer: @student, context: context).lesson_access
    expected = lesson_cards.flatten.to_h do |message|
      cohort_id = message.direct_conversation.cohort_id
      [ [ message.source_id, cohort_id ], LessonReadAccess.allowed?(@student, message.source, cohort_id: cohort_id, context: context) ]
    end
    assert_equal expected, batched
    assert_equal [ true, true, false ], [ @cohort, @other_cohort, third_cohort ].map { |cohort| batched.fetch([ @lesson.id, cohort.id ]) }
    assert_equal spans.first, spans.last, "learner lesson card queries by conversation cohort count"

    small = [ @teacher, @student ]
    large = small + [ @admin, @classmate, @dual ]
    [ @submission, @help_request, @later ].each do |source|
      costs = [ small, large ].map do |members|
        sourced = sourced_message(conversation(*members), @teacher, source)
        plain = conversation(*members).messages.create!(school_id: @csg.id, author: @teacher, body: "plain")
        [ sourced, plain ].map { |message| count_queries { broadcast_cards(message, sender: @teacher) } }.reduce(:-)
      end
      puts "QC broadcast #{source.class.name} #{costs.inspect}" if ENV["QUERY_COUNTS"]
      assert_equal costs.first, costs.last, "#{source.class.name} card queries by recipient count"
      assert_operator costs.first, :<=, 15
    end
  end

  private

  def person(name, role)
    User.create!(clerk_id: "cards-#{name}", email: "cards-#{name}@example.test", first_name: "Card", last_name: name.split("-").map(&:capitalize).join,
      role: role, community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION)
  end

  def conversation(*users, workspace: @workspace)
    members = users.uniq
    DirectConversation.create!(workspace: workspace, cohort: workspace.cohort, school_id: @csg.id,
      # Several test conversations share members; a unique suffix keeps their keys apart.
      member_key: "#{DirectConversation.member_key_for(members.map(&:id))}:#{SecureRandom.hex(4)}").tap do |dm|
      members.each { |user| dm.direct_conversation_members.create!(user: user, school_id: @csg.id) }
    end
  end

  # Written directly: the attach rule would refuse some of these pairings
  # today, and older rows may still hold them.
  def sourced_message(conversation, author, source)
    conversation.messages.create!(school_id: @csg.id, author: author, body: "About #{source.class.name} cardterm").tap do |message|
      message.update_columns(source_type: source.class.name, source_id: source.id)
    end.reload
  end

  def shown_cards(conversation, reader)
    get "/api/v1/direct_conversations/#{conversation.id}", headers: auth(reader, "csg")
    assert_response :success, reader.last_name
    response.parsed_body.fetch("messages").to_h { |message| [ message.fetch("id"), message["source"] ] }
  end

  def broadcast_cards(message, sender:)
    cards = {}
    original = UserMessagesChannel.method(:broadcast_to_user)
    UserMessagesChannel.define_singleton_method(:broadcast_to_user) do |recipient, payload, school_id:|
      raise "wrong school stream" unless school_id == message.school_id

      cards[recipient.id] = payload.dig(:message, :source)&.as_json
    end
    SchoolContext::Request.set(context: @csg_context.(sender)) { MessageBroadcastService.created(message, raise_on_failure: true) }
    cards
  ensure
    UserMessagesChannel.define_singleton_method(:broadcast_to_user, original)
  end

  def assert_placeholder(card, message, label = nil)
    assert_equal({ "type" => MessageSource.api_type(message.source_type), "id" => nil, "title" => PLACEHOLDER, "lesson_id" => nil,
      "cohort_id" => nil, "learner_path" => nil, "unavailable" => true }, card, label)
  end

  def count_queries(&block)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    count
  end

  def auth(user, slug)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => slug }
  end
end
