require "test_helper"

class SchoolRealtimeIsolationTest < ActiveSupport::TestCase
  include ActionCable::TestHelper

  class RecordingSocket
    attr_reader :frames

    def initialize
      @frames = Queue.new
      @closed = false
    end

    def protocol = "actioncable-v1-json"
    def possible? = true
    def alive? = !@closed
    def closed? = @closed
    def transmit(data) = (@frames << JSON.parse(data))
    def close(*) = (@closed = true)

    def drain
      list = []
      list << @frames.pop until @frames.empty?
      list
    end
  end

  setup do
    @connections = []
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,rt-other"
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "rt-other", name: "Other Realtime School", time_zone: "UTC")

    @csg_admin = make_user("csg-admin", :admin)
    @csg_teacher = make_user("csg-teacher", :instructor)
    @other_admin = make_user("other-admin", :admin)
    @dual_student = make_user("dual-student", :student)

    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_teacher, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @dual_student, role: :student, state: :active)

    @other.school_memberships.create!(user: @other_admin, role: :admin, state: :active)
    @other.school_memberships.create!(user: @dual_student, role: :student, state: :active)

    @csg_curriculum = Curriculum.create!(name: "RT CSG Cur", school_id: @csg.id)
    @other_curriculum = Curriculum.create!(name: "RT Other Cur", school_id: @other.id)
    @csg_cohort = Cohort.create!(name: "RT CSG Cohort", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    @other_cohort = Cohort.create!(name: "RT Other Cohort", curriculum: @other_curriculum, school_id: @other.id, start_date: Date.current, status: :active)
    @csg_cohort.cohort_instructor_assignments.create!(user: @csg_teacher, school_id: @csg.id)
    @csg_cohort.enrollments.create!(user: @dual_student, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :active)
    @other_cohort.enrollments.create!(user: @dual_student, school_id: @other.id, curriculum_id: @other_curriculum.id, status: :active)

    @csg_ws = Workspace.create!(name: "RT CSG WS", slug: "rt-csg-ws", workspace_type: :cohort, cohort: @csg_cohort, school_id: @csg.id)
    @other_ws = Workspace.create!(name: "RT Other WS", slug: "rt-other-ws", workspace_type: :cohort, cohort: @other_cohort, school_id: @other.id)
    @csg_channel = @csg_ws.channels.create!(name: "CSG Chat", cohort: @csg_cohort, school_id: @csg.id)
    @other_channel = @other_ws.channels.create!(name: "Other Chat", cohort: @other_cohort, school_id: @other.id)
    @csg_dm = DirectConversation.create!(workspace: @csg_ws, cohort: @csg_cohort, member_key: DirectConversation.member_key_for([ @csg_admin.id, @dual_student.id ]), school_id: @csg.id)
    @csg_dm.direct_conversation_members.create!(user: @csg_admin, school_id: @csg.id)
    @csg_dm.direct_conversation_members.create!(user: @dual_student, school_id: @csg.id)
  end

  teardown do
    @connections.each { |connection| connection.send(:handle_close) unless connection.instance_variable_get(:@closed_in_test) }
    pubsub.clear
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
  end

  test "flag-off preserves exact legacy Cable stream names and untagged token nonces" do
    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    assert_equal "presence:admins", PresenceChannel::ADMIN_STREAM
    assert_equal "presence:admins", PresenceChannel.admin_stream(@csg.id)
    assert_equal "presence:cohort:#{@csg_cohort.id}", PresenceChannel.cohort_stream(@csg_cohort.id, school_id: @csg.id)
    assert_equal ChannelMessagesChannel.broadcasting_for(@csg_channel), ChannelMessagesChannel.stream_name(@csg_channel)
    assert_equal DirectMessagesChannel.broadcasting_for(@csg_dm), DirectMessagesChannel.stream_name(@csg_dm)
    assert_equal UserMessagesChannel.broadcasting_for(@dual_student), UserMessagesChannel.stream_name(@dual_student)

    token = CableToken.issue_for(@csg_admin)
    assert_nil CableTokenNonce.order(:id).last.school_id

    conn, socket = open_connection_with_token(token)
    subscribe(conn, socket, "PresenceChannel")
    assert_equal [ "presence:admins" ], streams_for(conn, PresenceChannel)
    subscribe(conn, socket, "UserMessagesChannel")
    assert_equal [ UserMessagesChannel.broadcasting_for(@csg_admin) ], streams_for(conn, UserMessagesChannel)
    subscribe(conn, socket, "ChannelMessagesChannel", channel_id: @csg_channel.id)
    assert_equal [ ChannelMessagesChannel.broadcasting_for(@csg_channel) ], streams_for(conn, ChannelMessagesChannel)
    subscribe(conn, socket, "DirectMessagesChannel", direct_conversation_id: @csg_dm.id)
    assert_equal [ DirectMessagesChannel.broadcasting_for(@csg_dm) ], streams_for(conn, DirectMessagesChannel)
  end

  test "flag-on enforces school-bound tokens, prefixed streams, and rejects cross-school subscriptions" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,rt-other"
    csg_ctx = SchoolContext.resolve(user: @csg_admin, selector: "csg")
    other_ctx = SchoolContext.resolve(user: @other_admin, selector: "rt-other")

    # Untagged token created before activation is rejected when flag is on
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    legacy_token = CableToken.issue_for(@csg_admin)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,rt-other"
    _, legacy_socket = open_connection_with_token(legacy_token)
    assert legacy_socket.closed?
    assert_equal [ { "type" => "disconnect", "reason" => "unauthorized", "reconnect" => false } ], legacy_socket.drain

    # School-bound token connects and subscribes to school-prefixed streams only
    csg_token = CableToken.issue_for(@csg_admin, context: csg_ctx)
    assert_equal @csg.id, CableTokenNonce.order(:id).last.school_id

    conn, socket = open_connection_with_token(csg_token)
    # Single-use token cannot be replayed
    _, replay_socket = open_connection_with_token(csg_token)
    assert replay_socket.closed?

    subscribe(conn, socket, "PresenceChannel")
    assert_equal [ "school:#{@csg.id}:presence:admins" ], streams_for(conn, PresenceChannel)
    subscribe(conn, socket, "UserMessagesChannel")
    assert_equal [ "school:#{@csg.id}:user_messages:#{@csg_admin.id}" ], streams_for(conn, UserMessagesChannel)
    subscribe(conn, socket, "ChannelMessagesChannel", channel_id: @csg_channel.id)
    assert_equal [ "school:#{@csg.id}:channel_messages:#{@csg_channel.id}" ], streams_for(conn, ChannelMessagesChannel)
    subscribe(conn, socket, "DirectMessagesChannel", direct_conversation_id: @csg_dm.id)
    assert_equal [ "school:#{@csg.id}:direct_messages:#{@csg_dm.id}" ], streams_for(conn, DirectMessagesChannel)

    # Foreign channel subscribe is rejected
    command(conn, "subscribe", "ChannelMessagesChannel", channel_id: @other_channel.id)
    wait_for_frame(socket) { |frame| frame["type"] == "reject_subscription" }

    # Other school admin cannot subscribe to CSG channel or DM
    other_token = CableToken.issue_for(@other_admin, context: other_ctx)
    other_conn, other_socket = open_connection_with_token(other_token)
    command(other_conn, "subscribe", "ChannelMessagesChannel", channel_id: @csg_channel.id)
    wait_for_frame(other_socket) { |frame| frame["type"] == "reject_subscription" }
    command(other_conn, "subscribe", "DirectMessagesChannel", direct_conversation_id: @csg_dm.id)
    wait_for_frame(other_socket) { |frame| frame["type"] == "reject_subscription" }
  end

  test "presence stays isolated per school and switching schools disconnects old school connection" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,rt-other"
    csg_admin_ctx = SchoolContext.resolve(user: @csg_admin, selector: "csg")
    other_admin_ctx = SchoolContext.resolve(user: @other_admin, selector: "rt-other")
    student_csg_ctx = SchoolContext.resolve(user: @dual_student, selector: "csg")
    student_other_ctx = SchoolContext.resolve(user: @dual_student, selector: "rt-other")

    csg_admin_conn, csg_admin_socket = open_connection_with_token(CableToken.issue_for(@csg_admin, context: csg_admin_ctx))
    subscribe(csg_admin_conn, csg_admin_socket, "PresenceChannel")

    other_admin_conn, other_admin_socket = open_connection_with_token(CableToken.issue_for(@other_admin, context: other_admin_ctx))
    subscribe(other_admin_conn, other_admin_socket, "PresenceChannel")

    # Student connects on CSG
    student_csg_conn, student_csg_socket = open_connection_with_token(CableToken.issue_for(@dual_student, context: student_csg_ctx))
    subscribe(student_csg_conn, student_csg_socket, "UserMessagesChannel")

    # Student heartbeat in CSG reaches CSG admin only, never Other admin
    @dual_student.last_seen_at = Time.current
    PresenceBroadcastService.user_seen(@dual_student, context: student_csg_ctx)
    wait_until { presence_frames(csg_admin_socket).any? }
    wait_for_event_loop
    sleep 0.05
    assert_empty presence_frames(other_admin_socket), "CSG presence must not leak to Other school admin"

    # Student switches to Other school -> old CSG connection disconnects cleanly with reconnect: false
    student_other_conn, student_other_socket = open_connection_with_token(CableToken.issue_for(@dual_student, context: student_other_ctx))
    subscribe(student_other_conn, student_other_socket, "UserMessagesChannel")

    wait_until { student_csg_socket.closed? }
    disconnects = student_csg_socket.drain.select { |frame| frame["type"] == "disconnect" }
    assert_equal [ { "type" => "disconnect", "reason" => "remote", "reconnect" => false } ], disconnects
    close(student_csg_conn)
    refute student_other_socket.closed?, "new school connection must stay open"

    # Student heartbeat in Other school reaches Other admin only, never CSG admin
    @dual_student.last_seen_at = Time.current
    PresenceBroadcastService.user_seen(@dual_student, context: student_other_ctx)
    wait_until { presence_frames(other_admin_socket).any? }
    wait_for_event_loop
    sleep 0.05
    assert_empty presence_frames(csg_admin_socket), "Other school presence must not leak to CSG admin"
  end

  test "stale Cable subscription reauthorizes subscribe and typing, and disconnects revoked client" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,rt-other"
    student_ctx = SchoolContext.resolve(user: @dual_student, selector: "csg")
    admin_ctx = SchoolContext.resolve(user: @csg_admin, selector: "csg")

    admin_conn, admin_socket = open_connection_with_token(CableToken.issue_for(@csg_admin, context: admin_ctx))
    subscribe(admin_conn, admin_socket, "UserMessagesChannel")

    student_conn, student_socket = open_connection_with_token(CableToken.issue_for(@dual_student, context: student_ctx))
    subscribe(student_conn, student_socket, "UserMessagesChannel")

    # Revoke CSG membership directly (bypassing callbacks so the socket stays open -> stale connection)
    SchoolMembership.where(school_id: @csg.id, user_id: @dual_student.id).update_all(state: "revoked")

    # Inbound typing action re-verifies membership, refuses broadcast, and closes stale socket
    perform(student_conn, "UserMessagesChannel", "typing", target_type: "channel", target_id: @csg_channel.id, active: true)
    wait_until { student_socket.closed? }
    wait_for_event_loop
    sleep 0.05
    assert_empty admin_socket.drain.select { |f| f.dig("message", "event") == "typing" }

    # Cannot open a new CSG connection after revocation
    assert_raises(SchoolContext::Denied) { SchoolContext.resolve(user: @dual_student, selector: "csg") }
  end

  test "committed membership revocation disconnects connection and safe reconnect works after role change" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,rt-other"
    teacher_ctx = SchoolContext.resolve(user: @csg_teacher, selector: "csg")
    conn, socket = open_connection_with_token(CableToken.issue_for(@csg_teacher, context: teacher_ctx))
    subscribe(conn, socket, "PresenceChannel")
    assert_equal [ "school:#{@csg.id}:presence:cohort:#{@csg_cohort.id}" ], streams_for(conn, PresenceChannel)

    # Role promotion disconnects with reconnect: true, and fresh token gets admin stream
    @csg.school_memberships.find_by!(user: @csg_teacher).update!(role: :admin)
    wait_until { socket.closed? }
    disconnects = socket.drain.select { |frame| frame["type"] == "disconnect" }
    assert_equal [ { "type" => "disconnect", "reason" => "remote", "reconnect" => true } ], disconnects
    close(conn)

    promoted_ctx = SchoolContext.resolve(user: @csg_teacher, selector: "csg")
    reconnected, fresh_socket = open_connection_with_token(CableToken.issue_for(@csg_teacher, context: promoted_ctx))
    subscribe(reconnected, fresh_socket, "PresenceChannel")
    assert_equal [ "school:#{@csg.id}:presence:admins" ], streams_for(reconnected, PresenceChannel)

    # Revoking sole active membership disconnects with reconnect: false
    @csg.school_memberships.find_by!(user: @csg_teacher).update!(state: :revoked)
    wait_until { fresh_socket.closed? }
    revoked_disconnects = fresh_socket.drain.select { |frame| frame["type"] == "disconnect" }
    assert_equal [ { "type" => "disconnect", "reason" => "remote", "reconnect" => false } ], revoked_disconnects
    close(reconnected)
  end

  test "idle revoked PresenceChannel subscriber receives zero events and is closed on next broadcast" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,rt-other"
    admin_ctx = SchoolContext.resolve(user: @csg_admin, selector: "csg")
    teacher_ctx = SchoolContext.resolve(user: @csg_teacher, selector: "csg")
    student_ctx = SchoolContext.resolve(user: @dual_student, selector: "csg")

    admin_conn, admin_socket = open_connection_with_token(CableToken.issue_for(@csg_admin, context: admin_ctx))
    subscribe(admin_conn, admin_socket, "PresenceChannel")

    teacher_conn, teacher_socket = open_connection_with_token(CableToken.issue_for(@csg_teacher, context: teacher_ctx))
    subscribe(teacher_conn, teacher_socket, "PresenceChannel")

    # Revoke admin membership and drop teacher cohort assignment directly in DB (bypassing disconnect callbacks)
    SchoolMembership.where(school_id: @csg.id, user_id: @csg_admin.id).update_all(state: "revoked")
    CohortInstructorAssignment.where(cohort_id: @csg_cohort.id, user_id: @csg_teacher.id).delete_all

    # Next student heartbeat must NOT be delivered to either stale idle subscriber, and closes both sockets.
    @dual_student.last_seen_at = Time.current
    PresenceBroadcastService.user_seen(@dual_student, context: student_ctx)
    wait_until { admin_socket.closed? && teacher_socket.closed? }
    wait_for_event_loop

    assert_empty presence_frames(admin_socket), "revoked idle admin must receive no presence events"
    assert_empty presence_frames(teacher_socket), "unassigned idle instructor must receive no presence events"
  end

  test "overlapping connects across a school switch cannot let an older token outrace the new school" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,rt-other"
    csg_ctx = SchoolContext.resolve(user: @dual_student, selector: "csg")
    other_ctx = SchoolContext.resolve(user: @dual_student, selector: "rt-other")

    # 1. Issue token A for CSG, then switch to rt-other and issue token B.
    #    Token B connects first; delayed in-flight token A must be rejected without closing B.
    token_a = CableToken.issue_for(@dual_student, context: csg_ctx)
    token_b = CableToken.issue_for(@dual_student, context: other_ctx)

    conn_b, socket_b = open_connection_with_token(token_b)
    assert_equal @other.id, conn_b.current_school_id
    subscribe(conn_b, socket_b, "UserMessagesChannel")

    stale_conn_a, stale_socket_a = open_connection_with_token(token_a)
    assert stale_socket_a.closed?, "stale in-flight token from older school must be rejected"
    assert_nil stale_conn_a.current_school_id
    wait_for_event_loop
    refute socket_b.closed?, "rejected older token must not disconnect the newer school connection"
    close(conn_b)

    # 2. Reversed arrival order: token C for CSG issued, token D for rt-other issued,
    #    stale token C arrives BEFORE token D connects -> C rejected, D still connects cleanly.
    token_c = CableToken.issue_for(@dual_student, context: csg_ctx)
    token_d = CableToken.issue_for(@dual_student, context: other_ctx)

    stale_conn_c, stale_socket_c = open_connection_with_token(token_c)
    assert stale_socket_c.closed?
    assert_nil stale_conn_c.current_school_id

    conn_d, socket_d = open_connection_with_token(token_d)
    assert_equal @other.id, conn_d.current_school_id
    refute socket_d.closed?
    close(conn_d)

    # 3. Mismatched explicit school selector on connect is rejected.
    token_e = CableToken.issue_for(@dual_student, context: csg_ctx)
    env = Rack::MockRequest.env_for("/cable", params: { token: token_e, school: "rt-other" })
    mismatched_conn = ApplicationCable::Connection.new(ActionCable.server, env)
    mismatched_socket = RecordingSocket.new
    mismatched_conn.instance_variable_set(:@websocket, mismatched_socket)
    mismatched_conn.send(:handle_open)
    @connections << mismatched_conn
    wait_for_event_loop
    assert mismatched_socket.closed?
    assert_nil mismatched_conn.current_school_id
  end

  private

  def make_user(name, role)
    User.create!(clerk_id: "rt-#{name}", email: "rt-#{name}@example.test", first_name: name, last_name: "User", role: role)
  end

  def pubsub = ActionCable.server.pubsub

  def open_connection_with_token(token)
    env = Rack::MockRequest.env_for("/cable", params: { token: token })
    connection = ApplicationCable::Connection.new(ActionCable.server, env)
    socket = RecordingSocket.new
    connection.instance_variable_set(:@websocket, socket)
    connection.send(:handle_open)
    @connections << connection
    wait_for_event_loop
    [ connection, socket ]
  end

  def subscribe(connection, socket, channel, **extra)
    command(connection, "subscribe", channel, **extra)
    wait_for_frame(socket) { |frame| frame["type"] == "confirm_subscription" }
  end

  def command(connection, name, channel, **extra)
    identifier = { channel: channel }.merge(extra).to_json
    connection.send(:handle_channel_command, { "command" => name, "identifier" => identifier })
  end

  def perform(connection, channel, action, **data)
    identifier = { channel: channel }.to_json
    connection.send(:handle_channel_command, {
      "command" => "message",
      "identifier" => identifier,
      "data" => data.merge(action: action).to_json
    })
  end

  def streams_for(connection, klass)
    subscription = connection.subscriptions.send(:subscriptions).values.find { |sub| sub.is_a?(klass) }
    subscription.send(:streams).keys
  end

  def wait_for_event_loop
    2.times do
      latch = Queue.new
      ActionCable.server.event_loop.post { latch << true }
      Timeout.timeout(2) { latch.pop }
    end
  end

  def wait_until(timeout: 2)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      flunk "timed out waiting" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      Thread.pass
    end
  end

  def wait_for_frame(socket)
    seen = []
    wait_until { seen.concat(socket.drain).any? { |frame| yield(frame) } }
  end

  def close(connection)
    connection.send(:handle_close)
    connection.instance_variable_set(:@closed_in_test, true)
    wait_for_event_loop
  end

  def presence_frames(socket)
    socket.drain.select { |frame| frame.dig("message", "event") == "presence.updated" }
  end
end
