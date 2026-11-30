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

  test "presence stays isolated while the same student is connected to both schools" do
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

    student_other_conn, student_other_socket = open_connection_with_token(CableToken.issue_for(@dual_student, context: student_other_ctx))
    subscribe(student_other_conn, student_other_socket, "UserMessagesChannel")

    refute student_csg_socket.closed?
    refute student_other_socket.closed?
    assert_equal [ "school:#{@csg.id}:user_messages:#{@dual_student.id}" ], streams_for(student_csg_conn, UserMessagesChannel)
    assert_equal [ "school:#{@other.id}:user_messages:#{@dual_student.id}" ], streams_for(student_other_conn, UserMessagesChannel)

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

  test "presence recheck stops the denied stream while leaving authorized messages connected" do
    admin_ctx = SchoolContext.resolve(user: @csg_admin, selector: "csg")
    teacher_ctx = SchoolContext.resolve(user: @csg_teacher, selector: "csg")
    student_ctx = SchoolContext.resolve(user: @dual_student, selector: "csg")

    admin_conn, admin_socket = open_connection_with_token(CableToken.issue_for(@csg_admin, context: admin_ctx))
    subscribe(admin_conn, admin_socket, "PresenceChannel")
    teacher_conn, teacher_socket = open_connection_with_token(CableToken.issue_for(@csg_teacher, context: teacher_ctx))
    subscribe(teacher_conn, teacher_socket, "PresenceChannel")
    subscribe(teacher_conn, teacher_socket, "UserMessagesChannel")

    now = Time.current.change(usec: 0)
    travel_to now
    @dual_student.last_seen_at = Time.current
    PresenceBroadcastService.user_seen(@dual_student, context: student_ctx)
    wait_until { presence_frames(admin_socket).any? }
    wait_until { presence_frames(teacher_socket).any? }

    # Bypass the normal disconnect callbacks to exercise the fallback.
    SchoolMembership.where(school_id: @csg.id, user_id: @csg_admin.id).update_all(state: "revoked")
    CohortInstructorAssignment.where(cohort_id: @csg_cohort.id, user_id: @csg_teacher.id).delete_all

    travel_to now + 29.seconds
    PresenceBroadcastService.user_seen(@dual_student, context: student_ctx)
    wait_until { presence_frames(admin_socket).any? }
    wait_until { presence_frames(teacher_socket).any? }

    travel_to now + 30.seconds
    PresenceBroadcastService.user_seen(@dual_student, context: student_ctx)
    wait_until { admin_socket.closed? }
    assert_empty presence_frames(admin_socket)
    teacher_frames = []
    wait_until { teacher_frames.concat(teacher_socket.drain).any? { |frame| frame.dig("message", "event") == "presence.access_revoked" } }
    assert_equal [ { "identifier" => { channel: "PresenceChannel" }.to_json, "message" => { "event" => "presence.access_revoked" } } ], teacher_frames.reject { |frame| frame["type"] == "ping" }
    assert_not teacher_socket.closed?
    assert_empty streams_for(teacher_conn, PresenceChannel)

    command(teacher_conn, "unsubscribe", "PresenceChannel")
    message = { event: "created", channel_id: @csg_channel.id }
    UserMessagesChannel.broadcast_to_user(@csg_teacher, message, school_id: @csg.id)
    wait_until do
      teacher_socket.drain.any? do |frame|
        frame["identifier"] == { channel: "UserMessagesChannel" }.to_json &&
          frame["message"] == message.stringify_keys
      end
    end
    assert_not teacher_socket.closed?
  end

  test "overlapping tokens survive either handshake order and membership revocation resets both connections" do
    csg_ctx = SchoolContext.resolve(user: @dual_student, selector: "csg")
    other_ctx = SchoolContext.resolve(user: @dual_student, selector: "rt-other")

    [ [ csg_ctx, other_ctx ], [ other_ctx, csg_ctx ] ].each do |first_context, second_context|
      first_token = CableToken.issue_for(@dual_student, context: first_context)
      second_token = CableToken.issue_for(@dual_student, context: second_context)

      second_conn, second_socket = open_connection_with_token(second_token)
      first_conn, first_socket = open_connection_with_token(first_token)
      assert_equal first_context.school_id, first_conn.current_school_id
      assert_equal second_context.school_id, second_conn.current_school_id
      refute first_socket.closed?
      refute second_socket.closed?
      close(first_conn)
      close(second_conn)
    end

    csg_conn, csg_socket = open_connection_with_token(CableToken.issue_for(@dual_student, context: csg_ctx))
    other_conn, other_socket = open_connection_with_token(CableToken.issue_for(@dual_student, context: other_ctx))
    @csg.school_memberships.find_by!(user: @dual_student).update!(state: :revoked)
    wait_until { csg_socket.closed? && other_socket.closed? }
    [ csg_socket, other_socket ].each do |socket|
      assert_equal [ { "type" => "disconnect", "reason" => "remote", "reconnect" => true } ],
        socket.drain.select { |frame| frame["type"] == "disconnect" }
    end
    close(csg_conn)
    close(other_conn)

    assert_raises(SchoolContext::Denied) { SchoolContext.resolve(user: @dual_student, selector: "csg") }
    _, reconnected_socket = open_connection_with_token(CableToken.issue_for(@dual_student, context: other_ctx))
    refute reconnected_socket.closed?
  end

  test "a pending non-CSG token cannot connect to legacy CSG after rollback" do
    context = SchoolContext.resolve(user: @dual_student, selector: "rt-other")
    token = CableToken.issue_for(@dual_student, context: context)

    ENV.delete("ACTIVE_SCHOOL_SLUGS")

    _, socket = open_connection_with_token(token)
    assert socket.closed?
  end

  test "active token issuance prunes expired nonces and preserves other users' valid tokens" do
    csg_context = SchoolContext.resolve(user: @csg_admin, selector: "csg")
    other_context = SchoolContext.resolve(user: @other_admin, selector: "rt-other")
    other_token = CableToken.issue_for(@other_admin, context: other_context)
    own_expired = CableTokenNonce.create!(user: @csg_admin, school: @csg, nonce: SecureRandom.hex(16), expires_at: 1.minute.ago)
    other_expired = CableTokenNonce.create!(user: @other_admin, school: @other, nonce: SecureRandom.hex(16), expires_at: 1.minute.ago)

    CableToken.issue_for(@csg_admin, context: csg_context)

    refute CableTokenNonce.exists?(own_expired.id)
    refute CableTokenNonce.exists?(other_expired.id)
    _, socket = open_connection_with_token(other_token)
    refute socket.closed?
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
