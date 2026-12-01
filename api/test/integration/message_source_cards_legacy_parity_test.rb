require "test_helper"

# Flag-off parity for DM source cards (lesson, submission, help request and
# follow-up plan): conversation reads, search and per-recipient broadcasts
# compared with goldens captured on origin/main before per-viewer cards (#24).
# Regenerate on the base commit with CAPTURE_SOURCE_CARD_GOLDENS=1.
class MessageSourceCardsLegacyParityTest < ActionDispatch::IntegrationTest
  GOLDENS = Rails.root.join("test/fixtures/message_source_cards_legacy.json")

  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
    @broadcast = UserMessagesChannel.method(:broadcast_to)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
    UserMessagesChannel.define_singleton_method(:broadcast_to, @broadcast)
  end

  %w[no_memberships csg_memberships].each do |scenario|
    test "flag off source cards match base goldens with #{scenario}" do
      actual = capture(scenario)
      if ENV["CAPTURE_SOURCE_CARD_GOLDENS"]
        goldens = GOLDENS.exist? ? JSON.parse(GOLDENS.read) : {}
        GOLDENS.write(JSON.pretty_generate(goldens.merge(scenario => actual)) + "\n")
      else
        expected = JSON.parse(GOLDENS.read).fetch(scenario)
        assert_equal expected.keys, actual.keys
        expected.each { |name, body| assert_equal body, actual.fetch(name), "#{scenario} #{name}" }
      end
    end
  end

  private

  def capture(scenario)
    restart_fixture_sequences
    travel_to Time.utc(2026, 11, 30, 10, 0, 0) do
      admin = person("admin", :admin)
      teacher = person("teacher", :instructor)
      outsider = person("outsider", :instructor)
      student = person("student", :student)
      classmate = person("classmate", :student)

      if scenario == "csg_memberships"
        school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
        [ admin, teacher, outsider, student, classmate ].each { |user| school.school_memberships.create!(user: user, role: user.role, state: :active) }
      end

      curriculum = Curriculum.create!(name: "Cards curriculum")
      mod = CurriculumModule.create!(curriculum: curriculum, name: "Week 1", position: 0)
      lesson = Lesson.create!(curriculum_module: mod, title: "Make decisions", position: 0, release_day: 0)
      later = Lesson.create!(curriculum_module: mod, title: "Loops later", position: 1, release_day: 30)
      block = lesson.content_blocks.create!(block_type: :exercise, title: "Ticket prices", position: 0, submission_type: :text_submission)
      cohort = Cohort.create!(curriculum: curriculum, name: "Cohort 3", start_date: Date.current, status: :active)
      other_cohort = Cohort.create!(curriculum: curriculum, name: "Cohort 4", start_date: Date.current, status: :active)
      cohort.cohort_instructor_assignments.create!(user: teacher)
      other_cohort.cohort_instructor_assignments.create!(user: outsider)
      enrollment = Enrollment.create!(user: student, cohort: cohort, status: :active)
      Enrollment.create!(user: classmate, cohort: cohort, status: :active)
      submission = Submission.create!(user: student, enrollment: enrollment, content_block: block,
        submission_type: :text_submission, text: "Synthetic answer")
      help_request = HelpRequest.create!(student: student, cohort: cohort, category: :concept, context_type: :lesson,
        context_id: lesson.id, context_label: "Make decisions", context_path: "/lessons/#{lesson.id}?cohort_id=#{cohort.id}",
        message: "Synthetic question")
      intervention = Intervention.create!(enrollment: enrollment, owner: teacher, created_by: admin,
        trigger_type: :manual, next_follow_up_at: 1.day.from_now)

      dm = DirectConversation.find_or_create_for!(workspace: cohort.workspace, users: [ admin, teacher, student ])
      group = DirectConversation.find_or_create_for!(workspace: cohort.workspace, users: [ teacher, student, classmate ])
      dm_messages = [ submission, help_request, intervention, lesson, later ].map do |source|
        sourced(dm.messages.create!(author: admin, body: "About #{source.class.name} cardterm"), source)
      end
      # Rows the attach rule would refuse today (another learner, an unreleased
      # lesson) still render; the source is written directly to skip that rule.
      group_message = sourced(group.messages.create!(author: teacher, body: "Group cardterm"), submission)
      group_lesson = sourced(group.messages.create!(author: teacher, body: "Group lesson cardterm"), later)

      out = {}
      [ [ "dm", dm, [ admin, teacher, student ] ], [ "group", group, [ teacher, student, classmate ] ] ].each do |label, conversation, readers|
        readers.each do |reader|
          get "/api/v1/direct_conversations/#{conversation.id}", headers: auth(reader)
          out["show_#{label}_#{reader.last_name}"] = normalized(response)
        end
      end
      [ admin, student, classmate ].each do |reader|
        get "/api/v1/messages/search?q=cardterm", headers: auth(reader)
        out["search_#{reader.last_name}"] = normalized(response)
      end

      deliveries = []
      UserMessagesChannel.define_singleton_method(:broadcast_to) { |user, payload| deliveries << [ user.id, payload ] }
      (dm_messages + [ group_message, group_lesson ]).each do |message|
        deliveries.clear
        MessageBroadcastService.created(message.reload, raise_on_failure: true)
        deliveries.sort_by(&:first).each do |user_id, payload|
          out["broadcast_#{message.id}_#{user_id}"] = JSON.generate(sort_members(payload.as_json))
        end
      end
      out
    end
  end

  def person(name, role)
    User.create!(clerk_id: "cards_#{name}", email: "cards-#{name}@example.test", first_name: "Card", last_name: name.capitalize,
      role: role, community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION)
  end

  def sourced(message, source)
    message.update_columns(source_type: source.class.name, source_id: source.id)
    message
  end

  def auth(user) = { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => "stale-school" }

  def normalized(response)
    JSON.generate({ "status" => response.status, "body" => sort_members(JSON.parse(response.body)) })
  end

  # Unordered member queries may return conversation users in any order.
  def sort_members(json)
    [ json["direct_conversation"], *Array(json["direct_conversations"]) ].compact.each do |conversation|
      conversation["users"]&.sort_by! { |user| user.fetch("id") }
    end
    json
  end

  def restart_fixture_sequences
    connection = ApplicationRecord.connection
    %w[
      users clerk_identities curricula modules lessons content_blocks cohorts cohort_instructor_assignments
      enrollments submissions help_requests interventions workspaces workspace_memberships channels
      direct_conversations direct_conversation_members messages notifications schools school_memberships
    ].each do |table|
      next unless connection.table_exists?(table)

      connection.execute("ALTER SEQUENCE #{connection.quote_table_name("#{table}_id_seq")} RESTART WITH 900001")
    end
  end
end
