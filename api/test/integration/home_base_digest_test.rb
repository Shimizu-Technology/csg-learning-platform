require "test_helper"

class HomeBaseDigestTest < ActionDispatch::IntegrationTest
  def setup
    @admin = user("owner", :admin)
    @student = user("student", :student)
    @other_admin = user("other", :admin)
    @curriculum = Curriculum.create!(name: "Digest curriculum")
    @cohort = Cohort.create!(curriculum: @curriculum, name: "Digest cohort", start_date: LearningCalendar.today, status: :active)
    @enrollment = Enrollment.create!(user: @student, cohort: @cohort)
    @channel = @cohort.channels.find_by!(name: "Class Chat")
    @conversation = DirectConversation.find_or_create_for!(workspace: @cohort.workspace, users: [ @admin, @student ])
    @record, @token = HomeBaseToken.issue!(user: @admin)
  end

  test "valid token reads only the digest and records use without marking anything read" do
    @conversation.messages.create!(author: @student, body: "Please help")
    cursor = @conversation.direct_conversation_members.find_by!(user: @admin)
    get_digest
    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "false", response.headers["X-Maintenance-Mode"]
    assert_includes response.headers["Vary"].split(", "), "Authorization"
    assert @record.reload.last_used_at
    assert_nil cursor.reload.last_read_at
    assert_equal 1, data.fetch("unread_direct_messages").first.fetch("unread_count")
    refute_includes @record.attributes.values, @token
    with_singleton(ClerkAuth, :verify, ->(*) { flunk "Integration tokens must not reach Clerk" }) do
      get "/api/v1/profile", headers: headers
      assert_response :unauthorized
      patch "/api/v1/profile", params: { first_name: "Changed" }, headers: headers
      assert_response :unauthorized
    end
    assert_equal "Owner", @admin.reload.first_name
  end

  test "missing malformed bad revoked and Clerk tokens receive the same unauthorized response" do
    [ nil, "Bearer invalid", "Basic #{@token}", "Bearer #{@token} extra", "Bearer clerk.jwt.token" ].each do |authorization|
      get "/api/v1/home_base/digest", headers: { "Authorization" => authorization }
      assert_response :unauthorized
      assert_equal({ "error" => "Unauthorized" }, data)
    end
    assert_nil @record.reload.last_used_at
    @record.revoke!
    get_digest
    assert_response :unauthorized
    assert_equal({ "error" => "Unauthorized" }, data)
    assert_nil @record.reload.last_used_at
  end

  test "flag-on non-admin or unmembered token is denied without recording use and works once flag turns off" do
    with_activation("csg,actualize", owner_id: @admin.id) do
      csg = ensure_csg_school
      actualize = School.create!(name: "Actualize", slug: "actualize", time_zone: "America/Chicago")
      inactive_school = School.create!(name: "Dormant", slug: "dormant", time_zone: "UTC")

      # No membership at all (even when global role is admin and PLATFORM_OWNER_USER_ID matches).
      get_digest
      assert_response :unauthorized
      assert_equal({ "error" => "Unauthorized" }, data)
      assert_equal "no-store", response.headers["Cache-Control"]
      assert_nil @record.reload.last_used_at

      # Non-admin memberships (student, instructor, observer) are all denied.
      membership = csg.school_memberships.create!(user: @admin, role: :student, state: :active)
      %i[student instructor observer].each do |role|
        membership.update!(role: role, state: :active)
        get_digest
        assert_response :unauthorized, "expected 401 for #{role} membership"
        assert_equal({ "error" => "Unauthorized" }, data)
        assert_nil @record.reload.last_used_at
      end

      # Non-active admin memberships (paused, revoked, pending) are all denied.
      %i[paused revoked pending].each do |state|
        membership.update!(role: :admin, state: state)
        get_digest
        assert_response :unauthorized, "expected 401 for #{state} admin membership"
        assert_equal({ "error" => "Unauthorized" }, data)
        assert_nil @record.reload.last_used_at
      end

      # Active admin only in an inactive school (not in ACTIVE_SCHOOL_SLUGS) is denied.
      membership.destroy!
      inactive_school.school_memberships.create!(user: @admin, role: :admin, state: :active)
      actualize.school_memberships.create!(user: @admin, role: :observer, state: :active)
      get_digest
      assert_response :unauthorized
      assert_equal({ "error" => "Unauthorized" }, data)
      assert_nil @record.reload.last_used_at
    end

    # Turning the flag off restores legacy CSG digest behavior.
    SchoolMembership.where(user: @admin).delete_all
    get_digest
    assert_response :success
    assert data.key?("unread_direct_messages")
    assert @record.reload.last_used_at
  end

  # Fixed UTC instants covering behind-UTC date skew (America/Chicago and
  # America/Los_Angeles are on the previous calendar day at 00:30 and 05:30 UTC)
  # plus a normal hour (where CSG's school clock is ahead of UTC).
  DIGEST_TIMEZONE_INSTANTS = {
    "00:30 UTC" => Time.utc(2026, 12, 2, 0, 30),
    "05:30 UTC" => Time.utc(2026, 12, 2, 5, 30),
    "15:00 UTC" => Time.utc(2026, 12, 2, 15, 0)
  }.freeze

  DIGEST_TIMEZONE_INSTANTS.each do |clock_label, now|
    test "flag-on owner reads scoped CSG digest, multi-school digest, and explicit school selector without leakage at #{clock_label}" do
      travel_to now do
        csg = ensure_csg_school
        actualize = School.create!(name: "Actualize", slug: "actualize", time_zone: "America/Chicago")
        third = School.create!(name: "Third School", slug: "third-school", time_zone: "UTC")

        # Pre-activation unowned legacy records (school_id: nil) must stay excluded under activation.
        @conversation.messages.create!(author: @student, body: "Legacy unowned DM")
        help_request(context_id: 99)

        with_activation("csg,actualize,third-school", owner_id: @admin.id) do
          csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
          actualize_membership = actualize.school_memberships.create!(user: @admin, role: :admin, state: :active)
          third.school_memberships.create!(user: @admin, role: :instructor, state: :active)

          csg_records = seed_school_digest_records(school: csg, admin: @admin, prefix: "csg", now: now, meeting_offset: 2.hours)
          actualize_records = seed_school_digest_records(school: actualize, admin: @admin, prefix: "act", now: now, meeting_offset: 4.hours)
          third_records = seed_school_digest_records(school: third, admin: @admin, prefix: "third", now: now, meeting_offset: 6.hours)
          actualize_membership.update!(role: :observer)

          # 1. Owner is active admin in CSG only (observer in Actualize, instructor in Third):
          #    gets backward-compatible 8-key CSG-only payload with zero cross-school or unowned leakage.
          get_digest
          assert_response :success
          assert_equal "no-store", response.headers["Cache-Control"]
          assert_includes response.headers["Vary"].split(", "), "Authorization"
          assert_includes response.headers["Vary"].split(", "), SchoolContext::SELECTOR_HEADER
          assert @record.reload.last_used_at
          refute data.key?("schools"), "single active admin school keeps top-level-only contract"
          assert_digest_matches_school(data, csg_records, forbidden: [ actualize_records, third_records ])
          assert_private_fields_absent

          # 2. Promoting owner to active admin in Actualize too (still instructor in Third):
          #    top level stays CSG for existing consumers, optional `schools` lists CSG + Actualize only.
          actualize_membership.update!(role: :admin, state: :active)
          get_digest
          assert_response :success
          assert_digest_matches_school(data, csg_records, forbidden: [ actualize_records, third_records ])
          schools = data.fetch("schools")
          assert_equal %w[csg actualize], schools.map { |entry| entry.dig("school", "slug") }
          assert_equal csg.id, schools[0].dig("school", "id")
          assert_equal actualize.id, schools[1].dig("school", "id")
          assert_equal "Actualize", schools[1].dig("school", "name")
          assert_digest_matches_school(schools[0], csg_records, forbidden: [ actualize_records, third_records ])
          assert_digest_matches_school(schools[1], actualize_records, forbidden: [ csg_records, third_records ])
          assert_private_fields_absent

          # 3. Explicit X-School-Slug returns only that single school (no `schools` key).
          get "/api/v1/home_base/digest", headers: headers.merge(SchoolContext::SELECTOR_HEADER => "actualize")
          assert_response :success
          refute data.key?("schools")
          assert_digest_matches_school(data, actualize_records, forbidden: [ csg_records, third_records ])

          # 4. Explicit X-School-Slug for a school where owner is not an active admin is denied.
          previous_used_at = now - 5.minutes
          @record.update_column(:last_used_at, previous_used_at)
          get "/api/v1/home_base/digest", headers: headers.merge(SchoolContext::SELECTOR_HEADER => "third-school")
          assert_response :forbidden
          assert_equal "school_access_required", data.fetch("code")
          assert_equal previous_used_at, @record.reload.last_used_at
        end
      end
    end

    test "flag-on school B admin token never sees school A and cross-school selector is denied at #{clock_label}" do
      travel_to now do
        csg = ensure_csg_school
        school_b = School.create!(name: "School B", slug: "school-b", time_zone: "America/Los_Angeles")
        school_b_admin = user("schoolb_admin", :student)

        with_activation("csg,school-b") do
          csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
          csg.school_memberships.create!(user: school_b_admin, role: :student, state: :active)
          school_b.school_memberships.create!(user: school_b_admin, role: :admin, state: :active)

          csg_records = seed_school_digest_records(school: csg, admin: @admin, prefix: "csg", now: now)
          school_b_records = seed_school_digest_records(school: school_b, admin: school_b_admin, prefix: "schoolb", now: now)

          record_b, token_b = HomeBaseToken.issue!(user: school_b_admin)
          headers_b = { "Authorization" => "Bearer #{token_b}" }

          # Cross-school request naming School A (CSG) is forbidden and never records use.
          [ "csg", "", "unknown-school" ].each do |selector|
            get "/api/v1/home_base/digest", headers: headers_b.merge(SchoolContext::SELECTOR_HEADER => selector)
            assert_response :forbidden, "expected 403 for selector #{selector.inspect}"
            assert_equal "school_access_required", data.fetch("code")
            assert_equal "no-store", response.headers["Cache-Control"]
            assert_nil record_b.reload.last_used_at
          end

          # Default request without selector resolves only School B; zero School A leakage.
          get "/api/v1/home_base/digest", headers: headers_b
          assert_response :success
          assert record_b.reload.last_used_at
          refute data.key?("schools")
          assert_digest_matches_school(data, school_b_records, forbidden: [ csg_records ])
          refute_includes response.body, "Csg"
          assert_private_fields_absent
        end
      end
    end

    test "flag-on DM titles ignore unowned membership rows in top-level and multi-school entries with flat queries at #{clock_label}" do
      travel_to now do
        csg = ensure_csg_school
        actualize = School.create!(name: "Actualize", slug: "actualize", time_zone: "America/Chicago")
        ghost_csg = User.create!(clerk_id: "digest_ghost_csg", email: "ghost-csg@example.test", first_name: "Ghost", last_name: "Unowned", role: :student)
        ghost_act = User.create!(clerk_id: "digest_ghost_act", email: "ghost-act@example.test", first_name: "Phantom", last_name: "Outsider", role: :student)
        second_csg_student = User.create!(clerk_id: "digest_csg_two", email: "csg-two@example.test", first_name: "Second", last_name: "Learner", role: :student)

        with_activation("csg,actualize", owner_id: @admin.id) do
          csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
          actualize.school_memberships.create!(user: @admin, role: :admin, state: :active)
          csg.school_memberships.create!(user: second_csg_student, role: :student, state: :active)

          csg_records = seed_school_digest_records(school: csg, admin: @admin, prefix: "csg", now: now, meeting_offset: 2.hours)
          actualize_records = seed_school_digest_records(school: actualize, admin: @admin, prefix: "act", now: now, meeting_offset: 4.hours)

          # Attach leftover school_id = NULL membership rows to both CSG and Actualize conversations.
          csg_dm = DirectConversation.find(csg_records[:conversation_id])
          csg_dm.direct_conversation_members.create!(user: ghost_csg, school_id: nil)

          act_dm = DirectConversation.find(actualize_records[:conversation_id])
          act_dm.direct_conversation_members.create!(user: ghost_act, school_id: nil)

          # Add a second CSG DM whose only non-admin member row is unowned (school_id = NULL).
          second_dm = DirectConversation.find_or_create_for!(workspace: csg_dm.workspace, users: [ @admin, second_csg_student ])
          second_dm.messages.create!(author: second_csg_student, body: "Second CSG DM", school_id: csg.id)
          second_dm.direct_conversation_members.where(user: second_csg_student).update_all(school_id: nil)

          member_queries = []
          listener = lambda do |*args|
            sql = args.last[:sql]
            member_queries << sql if sql.start_with?("SELECT \"direct_conversation_members\".*")
          end

          ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { get_digest }
          assert_response :success

          # Top-level (CSG) titles only include school-owned members and never expose Ghost Unowned or Second Learner's unowned row.
          top_dms = data.fetch("unread_direct_messages").index_by { |row| row.fetch("conversation_id") }
          assert_equal "Csg_student", top_dms.fetch(csg_dm.id).fetch("conversation")
          assert_equal "", top_dms.fetch(second_dm.id).fetch("conversation")

          # Multi-school `schools: [...]` entries enforce the same scoped title rule for every school.
          schools = data.fetch("schools").index_by { |entry| entry.dig("school", "slug") }
          csg_school_dms = schools.fetch("csg").fetch("unread_direct_messages").index_by { |row| row.fetch("conversation_id") }
          assert_equal "Csg_student", csg_school_dms.fetch(csg_dm.id).fetch("conversation")
          assert_equal "", csg_school_dms.fetch(second_dm.id).fetch("conversation")

          act_school_dms = schools.fetch("actualize").fetch("unread_direct_messages").index_by { |row| row.fetch("conversation_id") }
          assert_equal "Act_student", act_school_dms.fetch(act_dm.id).fetch("conversation")

          refute_includes response.body, "Ghost"
          refute_includes response.body, "Unowned"
          refute_includes response.body, "Phantom"
          refute_includes response.body, "Outsider"
          assert_equal 2, member_queries.size, "expected one flat title-member query per school, got #{member_queries.size}"
          member_queries.each do |sql|
            assert_includes sql, "\"direct_conversation_members\".\"school_id\"", "title query must scope by school_id: #{sql}"
          end
        end
      end
    end
  end

  test "credential owner must remain an accepted active admin" do
    assert_raises(ActiveRecord::RecordInvalid) { HomeBaseToken.issue!(user: @student) }
    @admin.update!(role: :instructor)
    get_digest
    assert_response :unauthorized
    @admin.update!(role: :admin, archived_at: Time.current)
    get_digest
    assert_response :unauthorized
    @admin.update_columns(archived_at: nil, clerk_id: "pending_owner")
    get_digest
    assert_response :unauthorized
  end

  test "unknown and revoked tokens still use fixed length constant time digest comparison" do
    original = ActiveSupport::SecurityUtils.method(:secure_compare)
    calls = []
    comparator = ->(left, right) { calls << [ left.length, right.length ]; original.call(left, right) }
    with_singleton(ActiveSupport::SecurityUtils, :secure_compare, comparator) do
      assert_nil HomeBaseToken.authenticate("wrong")
      @record.revoke!
      assert_nil HomeBaseToken.authenticate(@token)
    end
    assert_equal [ [ 64, 64 ], [ 64, 64 ] ], calls
  end

  test "DM unread state matches web including deleted self same timestamp and legacy cursors" do
    at = 2.hours.ago.change(usec: 0)
    read = @conversation.messages.create!(author: @student, body: "Read", created_at: at)
    unread = @conversation.messages.create!(author: @student, body: "Unread", created_at: at)
    @conversation.messages.create!(author: @admin, body: "Mine", created_at: at + 1)
    @conversation.messages.create!(author: @student, body: "Deleted", deleted_at: Time.current, created_at: at + 1)
    cursor = @conversation.direct_conversation_members.find_by!(user: @admin)
    cursor.update!(last_read_at: at, last_read_message: read)
    assert_web_unread_count(1)
    get_digest
    row = data.fetch("unread_direct_messages").sole
    assert_equal 1, row.fetch("unread_count")
    assert_equal unread.body, row.fetch("snippet")
    assert_equal "Student", row.fetch("sender_name")
    cursor.update!(last_read_message: nil)
    assert_web_unread_count(0)
    get_digest
    assert_empty data.fetch("unread_direct_messages")
    cursor.update!(last_read_at: nil)
    assert_web_unread_count(2)
    get_digest
    assert_equal 2, data.fetch("unread_direct_messages").sole.fetch("unread_count")
    @conversation.archived!
    get_digest
    assert_empty data.fetch("unread_direct_messages")
  end

  { "ID query" => "MAX(messages.created_at)", "count query" => "COUNT(*)" }.each do |window, query_marker|
    test "reading a DM after the #{window} does not fail the digest" do
      @conversation.messages.create!(author: @student, body: "Unread before the app opens")
      advanced = false
      listener = lambda do |*args|
        sql = args.last[:sql]
        if !advanced && sql.include?(query_marker) && sql.include?("GROUP BY \"messages\".\"direct_conversation_id\"")
          advanced = true
          @conversation.direct_conversation_members.find_by!(user: @admin).update!(last_read_at: Time.current)
        end
      end
      ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { get_digest }
      assert advanced, "the app must advance the real cursor after the #{window}"
      assert_response :success
      assert_empty data.fetch("unread_direct_messages")
    end
  end

  test "contact details revealed by markdown normalization are redacted before truncation" do
    [ "**555**-**123**-**4567**", "555&nbsp;123&nbsp;4567", "private**@**example.com" ].each do |body|
      @conversation.messages.delete_all
      @conversation.messages.create!(author: @student, body: body)
      get_digest
      snippet = data.fetch("unread_direct_messages").sole.fetch("snippet")
      assert_includes snippet, "redacted"
      refute_match(/555|123|4567|example\.com/, snippet)
    end
  end

  test "mentions reuse delivery matching and channel cursor without leaking inaccessible or blocked messages" do
    at = 2.hours.ago.change(usec: 0)
    read = @channel.messages.create!(author: @student, body: "@Owner read", mention_user_ids: [ @admin.id ], created_at: at)
    explicit = @channel.messages.create!(author: @student, body: "Hello", mention_user_ids: [ @admin.id ], created_at: at)
    legacy = @channel.messages.create!(author: @student, body: "@Owner please look", created_at: at + 1)
    everyone = @channel.messages.create!(author: @student, body: "@everyone help", created_at: at + 2)
    @channel.messages.create!(author: @student, body: "@Owner for someone else", mention_user_ids: [ @other_admin.id ])
    @channel.messages.create!(author: @student, body: "@Owner deleted", deleted_at: Time.current)
    @channel.messages.create!(author: @admin, body: "@Owner self", mention_user_ids: [ @admin.id ])
    hidden = Workspace.create!(name: "Hidden", slug: "hidden-digest", workspace_type: :community, status: :archived)
    hidden.channels.create!(name: "Hidden").messages.create!(author: @student, body: "@Owner hidden")
    @admin.channel_read_states.create!(channel: @channel, last_read_at: at, last_read_message: read)
    get_digest
    assert_equal [ everyone.id, legacy.id, explicit.id ], data.fetch("unread_mentions").map { |row| row.fetch("message_id") }
    UserBlock.create!(blocker: @admin, blocked_user: @student)
    get_digest
    assert_empty data.fetch("unread_mentions")
  end

  test "staff queues include unresolved help latest ungraded attempts own due cases and next two days meetings" do
    now = Time.current.change(usec: 0)
    travel_to now do
      request = help_request(created_at: 2.days.ago)
      acknowledged = help_request(context_id: 2)
      acknowledged.acknowledge!(@other_admin)
      resolved = help_request(context_id: 3)
      resolved.resolve!(@admin, response: "Private response")
      pending = block("Pending", 0)
      superseded = block("Superseded", 1)
      submission(pending, created_at: 3.days.ago)
      submission(superseded, created_at: 5.days.ago)
      submission(superseded, grade: :A, text: "Secret submitted work", feedback: "Private feedback")
      intervention = Intervention.create!(enrollment: @enrollment, owner: @admin, created_by: @admin, trigger_type: :manual, next_follow_up_at: 1.day.ago)
      Intervention.create!(enrollment: @enrollment, owner: @other_admin, created_by: @admin, trigger_type: :redo, next_follow_up_at: 1.day.ago)
      plan = RecoveryPlan.create!(enrollment: @enrollment, owner: @admin, created_by: @admin, source: :manual, target_pace: "Private pace", required_scope: "Private scope", check_in_cadence: "Weekly", next_check_in_at: 2.days.ago)
      meeting = meeting_at(now + 1.hour)
      later_student = user("later", :student)
      later_enrollment = Enrollment.create!(user: later_student, cohort: @cohort)
      meeting_at(now + 3.days, student: later_student, enrollment: later_enrollment)
      get_digest
      assert_equal [ request.id, acknowledged.id ].sort, data.fetch("help_requests").map { |row| row.fetch("id") }.sort
      assert_equal 2.days.to_i, data.fetch("help_requests").first.fetch("age_seconds")
      assert_equal 1, data.fetch("grading").sole.fetch("count")
      assert_equal 3.days.to_i, data.fetch("grading").sole.fetch("oldest_waiting_age_seconds")
      assert_equal [ intervention.id ], data.fetch("due_interventions").map { |row| row.fetch("id") }
      assert_equal [ plan.id ], data.fetch("due_recovery_plans").map { |row| row.fetch("id") }
      assert_equal [ meeting.id ], data.fetch("upcoming_private_meetings").map { |row| row.fetch("id") }
      assert_private_fields_absent
    end
  end

  test "every list is capped and message snippets redact contact details and stay under 200 characters" do
    21.times do |i|
      student = user("cap#{i}", :student)
      enrollment = Enrollment.create!(user: student, cohort: @cohort)
      conversation = DirectConversation.find_or_create_for!(workspace: @cohort.workspace, users: [ @admin, student ])
      conversation.messages.create!(author: student, body: "Email private@example.com or +1 (671) 555-0101 " + "x" * 300)
      @channel.messages.create!(author: student, body: "@Owner please look", mention_user_ids: [ @admin.id ])
      help_request(student: student, context_id: i)
      mod = CurriculumModule.create!(curriculum: @curriculum, name: "Module #{i}", position: i, day_offset: 0, schedule_days: "daily")
      lesson = Lesson.create!(curriculum_module: mod, title: "Lesson", position: 0, release_day: 0)
      content = lesson.content_blocks.create!(block_type: :exercise, position: 0)
      Submission.create!(user: student, enrollment: enrollment, content_block: content)
      Intervention.create!(enrollment: enrollment, owner: @admin, created_by: @admin, trigger_type: :manual, next_follow_up_at: 1.day.ago)
      RecoveryPlan.create!(enrollment: enrollment, owner: @admin, created_by: @admin, source: :manual, target_pace: "One", required_scope: "One", check_in_cadence: "Weekly", next_check_in_at: 1.day.ago)
      meeting_at(Time.current.change(usec: 0) + (i + 1).hours, student: student, enrollment: enrollment)
    end
    get_digest
    data.except("generated_at").each { |key, rows| assert_equal 20, rows.size, key }
    data.fetch("unread_direct_messages").each do |row|
      assert_operator row.fetch("snippet").length, :<=, 200
      assert_includes row.fetch("snippet"), "[email redacted]"
      assert_includes row.fetch("snippet"), "[phone redacted]"
    end
    assert_private_fields_absent
  end

  private

  def user(name, role)
    User.create!(clerk_id: "digest_#{name}", email: "#{name}@example.com", first_name: name.capitalize, role: role)
  end

  def headers
    { "Authorization" => "Bearer #{@token}" }
  end

  def get_digest
    get "/api/v1/home_base/digest", headers: headers
  end

  def data
    JSON.parse(response.body)
  end

  def assert_web_unread_count(expected)
    get "/api/v1/direct_conversations", headers: { "Authorization" => "Bearer test_token_#{@admin.id}" }
    assert_response :success
    assert_equal expected, data.fetch("direct_conversations").sole.fetch("unread_count")
  end

  def with_singleton(target, name, replacement)
    original = target.method(name)
    target.define_singleton_method(name, replacement)
    yield
  ensure
    target.define_singleton_method(name, original)
  end

  def help_request(**attributes)
    HelpRequest.create!({ student: @student, cohort: @cohort, context_type: :lesson, context_source: :primary,
      context_id: 1, context_label: "Private context", context_path: "/lessons/1", category: :technical,
      message: "Private help message" }.merge(attributes))
  end

  def block(title, position)
    mod = @curriculum.modules.first || @curriculum.modules.create!(name: "Basics", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = mod.lessons.first || mod.lessons.create!(title: "Lesson", position: 0, release_day: 0)
    lesson.content_blocks.create!(block_type: :exercise, position: position, title: title)
  end

  def submission(content, **attributes)
    Submission.create!({ user: @student, enrollment: @enrollment, content_block: content }.merge(attributes))
  end

  def meeting_at(time, student: @student, enrollment: @enrollment)
    config = @cohort.private_meeting_config || @cohort.create_private_meeting_config!(instructor: @admin, duration_minutes: 30)
    slot = config.private_meeting_slots.create!(instructor: @admin, starts_at: time, ends_at: time + config.duration_minutes.minutes)
    PrivateMeetingBooking.create!(private_meeting_slot: slot, enrollment: enrollment, cohort: @cohort,
      instructor: @admin, student: student, starts_at: slot.starts_at, ends_at: slot.ends_at, week_number: config.week_for(time))
  end

  def ensure_csg_school
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    School.csg
  end

  def with_activation(slugs, owner_id: nil)
    previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    previous_owner = ENV["PLATFORM_OWNER_USER_ID"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = slugs
    if owner_id
      ENV["PLATFORM_OWNER_USER_ID"] = owner_id.to_s
    else
      ENV.delete("PLATFORM_OWNER_USER_ID")
    end
    yield
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
    ENV["PLATFORM_OWNER_USER_ID"] = previous_owner
  end

  def seed_school_digest_records(school:, admin:, prefix:, now:, meeting_offset: 2.hours)
    student = user("#{prefix}_student", :student)
    school.school_memberships.find_or_create_by!(user: student) { |m| m.role = :student; m.state = :active }

    curriculum = Curriculum.create!(name: "#{prefix.capitalize} Curriculum", school_id: school.id)
    cohort = Cohort.create!(
      curriculum: curriculum, name: "#{prefix.capitalize} Cohort",
      start_date: now.in_time_zone(school.time_zone).to_date, status: :active, school_id: school.id
    )
    CohortInstructorAssignment.create!(cohort: cohort, user: admin, school_id: school.id) if school.school_memberships.active.instructor.exists?(user_id: admin.id)
    workspace = Workspace.find_or_create_for_cohort!(cohort)
    enrollment = Enrollment.create!(user: student, cohort: cohort, school_id: school.id)
    channel = workspace.channels.find_by!(name: "Class Chat")
    conversation = DirectConversation.find_or_create_for!(workspace: workspace, users: [ admin, student ])
    conversation.messages.create!(author: student, body: "#{prefix} DM message", school_id: school.id)
    mention = channel.messages.create!(author: student, body: "@everyone #{prefix} mention", school_id: school.id)

    help = HelpRequest.create!(
      student: student, cohort: cohort, school_id: school.id,
      context_type: :lesson, context_source: :primary, context_id: 1,
      context_label: "#{prefix} Lesson", context_path: "/lessons/1",
      category: :technical, message: "Private help message"
    )
    mod = CurriculumModule.create!(curriculum: curriculum, name: "#{prefix.capitalize} Module", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "#{prefix.capitalize} Lesson", position: 0, release_day: 0)
    exercise = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "#{prefix.capitalize} Exercise")
    Submission.create!(user: student, enrollment: enrollment, content_block: exercise, school_id: school.id, created_at: now - 1.day)

    config = cohort.create_private_meeting_config!(instructor: admin, duration_minutes: 30, school_id: school.id)
    slot = config.private_meeting_slots.create!(instructor: admin, starts_at: now + meeting_offset, ends_at: now + meeting_offset + 30.minutes, school_id: school.id)
    meeting = PrivateMeetingBooking.create!(
      private_meeting_slot: slot, enrollment: enrollment, cohort: cohort, school_id: school.id,
      instructor: admin, student: student, starts_at: slot.starts_at, ends_at: slot.ends_at, week_number: config.week_for(slot.starts_at)
    )
    intervention = Intervention.create!(
      enrollment: enrollment, owner: admin, created_by: admin, school_id: school.id,
      trigger_type: :manual, next_follow_up_at: now - 1.day
    )
    plan = RecoveryPlan.create!(
      enrollment: enrollment, owner: admin, created_by: admin, school_id: school.id,
      source: :manual, target_pace: "Private pace", required_scope: "Private scope",
      check_in_cadence: "Weekly", next_check_in_at: now - 1.day
    )

    {
      conversation_id: conversation.id,
      mention_id: mention.id,
      help_id: help.id,
      cohort_id: cohort.id,
      meeting_id: meeting.id,
      intervention_id: intervention.id,
      plan_id: plan.id
    }
  end

  def assert_digest_matches_school(payload, expected, forbidden: [])
    assert_equal [ expected[:conversation_id] ], payload.fetch("unread_direct_messages").map { |row| row.fetch("conversation_id") }
    assert_equal [ expected[:mention_id] ], payload.fetch("unread_mentions").map { |row| row.fetch("message_id") }
    assert_equal [ expected[:help_id] ], payload.fetch("help_requests").map { |row| row.fetch("id") }
    assert_equal [ expected[:cohort_id] ], payload.fetch("grading").map { |row| row.fetch("cohort_id") }
    assert_equal [ expected[:meeting_id] ], payload.fetch("upcoming_private_meetings").map { |row| row.fetch("id") }
    assert_equal [ expected[:intervention_id] ], payload.fetch("due_interventions").map { |row| row.fetch("id") }
    assert_equal [ expected[:plan_id] ], payload.fetch("due_recovery_plans").map { |row| row.fetch("id") }

    forbidden.each do |other|
      refute_includes payload.fetch("unread_direct_messages").map { |row| row.fetch("conversation_id") }, other[:conversation_id]
      refute_includes payload.fetch("unread_mentions").map { |row| row.fetch("message_id") }, other[:mention_id]
      refute_includes payload.fetch("help_requests").map { |row| row.fetch("id") }, other[:help_id]
      refute_includes payload.fetch("grading").map { |row| row.fetch("cohort_id") }, other[:cohort_id]
      refute_includes payload.fetch("upcoming_private_meetings").map { |row| row.fetch("id") }, other[:meeting_id]
      refute_includes payload.fetch("due_interventions").map { |row| row.fetch("id") }, other[:intervention_id]
      refute_includes payload.fetch("due_recovery_plans").map { |row| row.fetch("id") }, other[:plan_id]
    end
  end

  def assert_private_fields_absent
    forbidden = %w[email phone grade feedback text repo_url live_url message staff_response evidence_snapshot zoom_url token_digest]
    check = lambda do |value|
      case value
      when Hash
        assert_empty(value.keys & forbidden)
        value.each_value { |item| check.call(item) }
      when Array then value.each { |item| check.call(item) }
      end
    end
    check.call(data)
    %w[private@example.com Secret\ submitted\ work Private\ feedback Private\ help\ message Private\ response Private\ scope].each do |secret|
      refute_includes response.body, secret
    end
  end
end
