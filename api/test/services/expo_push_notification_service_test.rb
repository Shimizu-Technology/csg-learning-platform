require "test_helper"
require_relative "../support/query_counter"

class ExpoPushNotificationServiceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include QueryCounter

  test "follow-up delivery tracks tickets without opportunistic inline receipt draining" do
    user = User.create!(clerk_id: "followup_receipt_contract", email: "followup-receipt@example.test", role: :admin)
    token = user.mobile_push_tokens.create!(token: "ExpoPushToken[followup-receipt]", platform: "ios", last_seen_at: Time.current)
    record = Curriculum.create!(name: "Follow-up receipt contract")
    notification = user.notifications.create!(notifiable: record, notification_type: :intervention, title: "Follow-up due", path: "/admin/interventions/7")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok", id: "follow-up-ticket" } ] }.to_json
    original_drain = ExpoPushReceiptJob.method(:drain_due_inline)
    original_track = ExpoPushReceiptJob.method(:track)
    drained = 0
    tracked = []
    ExpoPushReceiptJob.define_singleton_method(:drain_due_inline) { drained += 1 }
    ExpoPushReceiptJob.define_singleton_method(:track) { |tickets| tracked.concat(tickets) }
    with_http_response(response) do |connection|
      assert ExpoPushNotificationService.intervention_follow_ups([ notification ])
      payload = JSON.parse(connection.request_received.body).first
      assert_equal "/staff/intervention/#{record.id}", payload.dig("data", "path")
    end
    assert_equal 0, drained
    assert_equal [ { "receipt_id" => "follow-up-ticket", "mobile_push_token_id" => token.id } ], tracked
  ensure
    ExpoPushReceiptJob.define_singleton_method(:drain_due_inline, original_drain) if original_drain
    ExpoPushReceiptJob.define_singleton_method(:track, original_track) if original_track
  end

  test "an HTTP error or an unfinished request counts one push failure per school for the attempt" do
    schools = %w[expo-signal-a expo-signal-b].map { |slug| School.create!(slug: slug, name: slug, time_zone: "UTC") }
    record = Curriculum.create!(name: "Expo failure signal")
    notifications = schools.flat_map do |school|
      2.times.map do |index|
        user = User.create!(clerk_id: "#{school.slug}-#{index}", email: "#{school.slug}-#{index}@example.test", role: :student)
        user.mobile_push_tokens.create!(token: "ExpoPushToken[#{school.slug}-#{index}]", platform: "ios", last_seen_at: Time.current)
        school.school_memberships.create!(user: user, role: :student, state: :active)
        user.notifications.create!(notifiable: record, notification_type: :system, title: "Added", path: "/", school_id: school.id)
      end
    end
    unavailable = Net::HTTPServiceUnavailable.new("1.1", "503", "Service Unavailable")
    unavailable.instance_variable_set(:@read, true)
    unavailable.body = ""

    with_http_response(unavailable) do
      assert ExpoPushNotificationService.system_notice(record, notifications), "an error response is not retried"
    end
    assert_equal [ 1, 1 ], schools.map { |school| DeliverySignals.current(school.id).fetch("push") }

    with_http_response(nil) do |connection|
      connection.define_singleton_method(:request) { |_request| raise Net::ReadTimeout, "slow" }
      assert_nothing_raised { ExpoPushNotificationService.system_notice(record, notifications.first(2)) }
    end
    assert_equal [ 2, 1 ], schools.map { |school| DeliverySignals.current(school.id).fetch("push") }

    ok = Net::HTTPOK.new("1.1", "200", "OK")
    ok.instance_variable_set(:@read, true)
    ok.body = { data: notifications.map { { status: "ok" } } }.to_json
    with_http_response(ok) { ExpoPushNotificationService.system_notice(record, notifications) }
    assert_equal [ 2, 1 ], schools.map { |school| DeliverySignals.current(school.id).fetch("push") }, "a successful attempt counts nothing"
  end

  test "only schools with a request in a failed batch are counted, once per attempt" do
    schools = %w[expo-batch-a expo-batch-b expo-batch-c].map { |slug| School.create!(slug: slug, name: slug, time_zone: "UTC") }
    record = Curriculum.create!(name: "Expo batch attribution")
    notices = schools.flat_map { |school| [ expo_notice(school, record, "one"), expo_notice(school, record, "two") ] }
    # School C's second recipient has no device, so it is never in a batch.
    notices.last.user.mobile_push_tokens.delete_all
    responses = [ expo_response(Net::HTTPOK, notices.first(2)), expo_response(Net::HTTPServiceUnavailable), expo_response(Net::HTTPOK, notices.first(1)) ]

    with_expo_batch_size(2) do
      with_http_response(nil) do |connection|
        connection.define_singleton_method(:request) { |_request| responses.shift }
        assert ExpoPushNotificationService.system_notice(record, notices)
      end
    end

    # Batches: [A1 A2] ok, [B1 B2] 503, [C1] ok.
    assert_equal [ 0, 1, 0 ], schools.map { |school| DeliverySignals.current(school.id).fetch("push") }
  end

  test "a timeout followed by a batch that never started counts the attempt once" do
    school = School.create!(slug: "expo-timeout-once", name: "Expo timeout once", time_zone: "UTC")
    curriculum = Curriculum.create!(name: "Expo timeout once", school_id: school.id)
    cohort = Cohort.create!(curriculum: curriculum, name: "Expo timeout once", start_date: Date.current, status: :active, school_id: school.id)
    learner = User.create!(clerk_id: "expo-timeout-learner", email: "expo-timeout-learner@example.test", role: :student)
    school.school_memberships.create!(user: learner, role: :student, state: :active)
    enrollment = cohort.enrollments.create!(user: learner, school_id: school.id, curriculum_id: curriculum.id, status: :active)
    notices = %w[one two].map { |name| expo_notice(school, enrollment, name) }
    original_web = WebPushNotificationService.method(:system_notice)
    WebPushNotificationService.define_singleton_method(:system_notice) { |*| true }

    with_expo_batch_size(1) do
      with_http_response(nil) do |connection|
        connection.define_singleton_method(:request) { |_request| raise Net::ReadTimeout, "slow" }
        PushNotificationJob.perform_now("Enrollment", enrollment.id, notices.map(&:id))
      end
    end

    assert_equal 1, DeliverySignals.current(school.id).fetch("push"), "the service counted it; the job did not count the not-started batch again"
  ensure
    WebPushNotificationService.define_singleton_method(:system_notice, original_web) if original_web
  end

  test "a network failure counts only schools with a request to send" do
    sending = School.create!(slug: "expo-net-sending", name: "Expo net sending", time_zone: "UTC")
    idle = School.create!(slug: "expo-net-idle", name: "Expo net idle", time_zone: "UTC")
    record = Curriculum.create!(name: "Expo network attribution")
    notices = [ expo_notice(sending, record, "one"), expo_notice(idle, record, "one") ]
    notices.last.user.mobile_push_tokens.delete_all

    with_http_response(nil) do |connection|
      connection.define_singleton_method(:start) { raise SocketError, "unreachable" }
      assert ExpoPushNotificationService.system_notice(record, notices)
    end
    assert_equal [ 1, 0 ], [ sending, idle ].map { |school| DeliverySignals.current(school.id).fetch("push") }
  end

  test "a connection reset after a completed batch counts only the schools whose requests did not complete" do
    schools = %w[expo-reset-a expo-reset-b expo-reset-c].map { |slug| School.create!(slug: slug, name: slug, time_zone: "UTC") }
    record = Curriculum.create!(name: "Expo connection reset attribution")
    notices = schools.map { |school| expo_notice(school, record, "one") }
    responses = [ -> { expo_response(Net::HTTPOK, notices.first(1)) }, -> { raise Errno::ECONNRESET } ]

    with_expo_batch_size(1) do
      with_http_response(nil) do |connection|
        connection.define_singleton_method(:request) { |_request| responses.shift.call }
        assert ExpoPushNotificationService.system_notice(record, notices)
      end
    end

    # Batches: [A] completed, [B] reset mid-request, [C] never started.
    assert_equal [ 0, 1, 1 ], schools.map { |school| DeliverySignals.current(school.id).fetch("push") }
  end

  test "recordings without an id never emit an empty recording route" do
    assert_equal "/recordings?cohort_id=2", ExpoPushNotificationService.mobile_learning_path("/recordings?cohort_id=2")
  end

  test "system notice payload uses the exact meeting context and existing push preferences" do
    user = User.create!(clerk_id: "meeting_push", email: "meeting-push@example.com", role: :student)
    user.mobile_push_tokens.create!(token: "ExpoPushToken[meeting]", platform: "ios", last_seen_at: Time.current)
    record = Curriculum.create!(name: "Push contract")
    notification = user.notifications.create!(notifiable: record, notification_type: :system, title: "Meeting moved", body: "Monday at 3 PM", path: "/meetings?cohort_id=2&booking_id=7&week=3")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" } ] }.to_json
    with_http_response(response) do |connection|
      ExpoPushNotificationService.system_notice(record, [ notification ])
      payload = JSON.parse(connection.request_received.body).first
      assert_equal "/meetings?cohort_id=2&booking_id=7&week=3", payload.dig("data", "destination_path")
      assert_equal "meeting", payload.dig("data", "destination", "kind")
      assert_equal user.id, payload.dig("data", "recipient_user_id")
    end
  end

  test "real system notice delivery has flat queries for one versus twenty recipients" do
    record = Curriculum.create!(name: "Real push query contract")
    ids = 20.times.map do |index|
      user = User.create!(clerk_id: "batch_push_#{index}", email: "batch-push-#{index}@example.com", role: :student)
      user.mobile_push_tokens.create!(token: "ExpoPushToken[batch-#{index}]", platform: "ios", last_seen_at: 1.day.ago)
      user.notifications.create!(notifiable: record, notification_type: :system, title: "Added", path: "/cohorts/2").id
    end
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: Array.new(20) { { status: "ok" } } }.to_json
    with_http_response(response) do |connection|
      one = count_queries { ExpoPushNotificationService.system_notice(record, Notification.where(id: ids.first)) }
      assert_equal 1, JSON.parse(connection.request_received.body).size
      many = count_queries { ExpoPushNotificationService.system_notice(record, Notification.where(id: ids)) }
      assert_equal 20, JSON.parse(connection.request_received.body).size
      assert_equal one, many, "all SQL, including token writes, must stay flat inside an Expo batch"
    end
    assert_equal 20, MobilePushToken.where("last_seen_at > ?", 1.hour.ago).where(token: 20.times.map { |i| "ExpoPushToken[batch-#{i}]" }).count
  end

  test "announcement pushes identify the author and include the announcement details" do
    author = User.create!(clerk_id: "expo_announcement_author", email: "expo-announcement-author@example.com", first_name: "Maya", last_name: "Santos", role: :instructor)
    author.mobile_push_tokens.create!(token: "ExpoPushToken[announcement]", platform: "ios", last_seen_at: Time.current)
    announcement = Announcement.create!(title: "Office hours moved", body: "Meet in the main classroom at 5:30 PM.", author: author, audience: :global, status: :published)
    notification = author.notifications.create!(notifiable: announcement, notification_type: :announcement, title: announcement.title, body: announcement.body, path: "/updates")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" } ] }.to_json

    with_http_response(response) do |connection|
      ExpoPushNotificationService.announcement_published(announcement, [ notification ])
      payload = JSON.parse(connection.request_received.body).first
      assert_equal "Office hours moved", payload.fetch("title")
      assert_equal "Maya Santos · Meet in the main classroom at 5:30 PM.", payload.fetch("body")
      assert_equal "/updates", payload.dig("data", "path")
      assert_equal "/updates?announcement_id=#{announcement.id}", payload.dig("data", "destination_path")
      assert_equal "announcement", payload.dig("data", "destination", "kind")
      assert_equal "announcements", payload.fetch("channelId")
    end
  end

  test "sends one personalized payload for each active device" do
    user = User.create!(clerk_id: "expo_recipient", email: "expo-recipient@example.com", role: :student)
    token = user.mobile_push_tokens.create!(token: "ExpoPushToken[device-1]", platform: "ios", last_seen_at: 1.day.ago)
    announcement = Announcement.create!(title: "Test announcement", body: "Test", author: user, audience: :global, status: :published)
    notification = user.notifications.create!(notifiable: announcement, notification_type: :message, title: "New message", body: "Can you review this?", path: "/messages/1")
    request_payload = nil
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok", id: "receipt-1" } ] }.to_json

    assert_difference("ExpoPushReceipt.count", 1) do
      assert_enqueued_with(job: ExpoPushReceiptJob, args: [ [ "receipt-1" ] ], at: ->(time) { time.between?(14.minutes.from_now, 16.minutes.from_now) }) do
        with_http_response(response) do |connection|
          delivered = ExpoPushNotificationService.new.deliver_notifications([ notification ]) do |item|
            { title: item.title, body: item.body, data: { path: item.path } }
          end
          assert delivered
          request_payload = JSON.parse(connection.request_received.body)
          assert connection.use_ssl
          assert_equal ExpoPushNotificationService::OPEN_TIMEOUT, connection.open_timeout
          assert_equal ExpoPushNotificationService::READ_TIMEOUT, connection.read_timeout
          assert_equal ExpoPushNotificationService::WRITE_TIMEOUT, connection.write_timeout
        end
      end
    end

    assert_equal "ExpoPushToken[device-1]", request_payload.first.fetch("to")
    assert_equal "Can you review this?", request_payload.first.fetch("body")
    assert_equal user.id, request_payload.first.dig("data", "recipient_user_id")
    assert_equal "/messages/1", request_payload.first.dig("data", "path")
    assert user.mobile_push_tokens.first.last_seen_at > 1.hour.ago
    assert_equal "receipt-1", ExpoPushReceipt.last.receipt_id
    assert_equal token.id, ExpoPushReceipt.last.mobile_push_token_id
  end

  test "message push opens the exact channel message" do
    curriculum = Curriculum.create!(name: "Push messaging")
    cohort = Cohort.create!(curriculum: curriculum, name: "Push cohort", start_date: Date.current, status: :active)
    channel = cohort.channels.find_by!(name: "Class Chat")
    author = User.create!(clerk_id: "expo_message_author", email: "expo-message-author@example.com", role: :admin)
    recipient = User.create!(clerk_id: "expo_message_recipient", email: "expo-message-recipient@example.com", role: :student)
    Enrollment.create!(user: recipient, cohort: cohort, status: :active)
    recipient.mobile_push_tokens.create!(token: "ExpoPushToken[message]", platform: "ios", last_seen_at: Time.current)
    message = Message.create!(channel: channel, author: author, body: "Open **`this`** message")
    notification = NotificationDeliveryService.message_created(message).find { |item| item.user_id == recipient.id }
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" } ] }.to_json

    with_http_response(response) do |connection|
      ExpoPushNotificationService.message_created(message, [ notification ])
      payload = JSON.parse(connection.request_received.body).first
      assert_equal "Open this message", payload.fetch("body")
      assert_equal "/conversation/channel/#{channel.id}", payload.dig("data", "path")
      assert_equal message.id, payload.dig("data", "message_id")
      assert_equal "/conversation/channel/#{channel.id}?messageId=#{message.id}", payload.dig("data", "destination_path")
    end
  end

  test "direct message pushes retain the legacy route and exact destination" do
    author = User.create!(clerk_id: "expo_dm_author", email: "expo-dm-author@example.test", role: :admin)
    recipient = User.create!(clerk_id: "expo_dm_recipient", email: "expo-dm-recipient@example.test", role: :admin)
    recipient.mobile_push_tokens.create!(token: "ExpoPushToken[dm]", platform: "ios", last_seen_at: Time.current)
    workspace = Workspace.create!(name: "Push direct messages", slug: "push-direct-messages", workspace_type: :community)
    conversation = DirectConversation.find_or_create_for!(workspace: workspace, users: [ author, recipient ])
    message = Message.create!(direct_conversation: conversation, author: author, body: "Exact direct message")
    notification = recipient.notifications.create!(notifiable: message, notification_type: :message, title: "Message", body: message.body, path: "/messages/dm/#{conversation.id}")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" } ] }.to_json

    with_http_response(response) do |connection|
      ExpoPushNotificationService.message_created(message, [ notification ])
      payload = JSON.parse(connection.request_received.body).first.fetch("data")
      assert_equal "/conversation/dm/#{conversation.id}", payload.fetch("path")
      assert_equal "/conversation/dm/#{conversation.id}?messageId=#{message.id}", payload.fetch("destination_path")
      assert_equal message.id, payload.fetch("message_id")
      assert_equal({ "path" => "/conversation/dm/#{conversation.id}", "destination_path" => "/conversation/dm/#{conversation.id}?messageId=#{message.id}", "message_id" => message.id }, payload.except("destination", "recipient_user_id"), "installed builds depend on this complete legacy wire shape")
      assert_equal recipient.id, payload.fetch("recipient_user_id")
      assert_equal "dm", payload.dig("destination", "kind")
      assert_equal message.id, payload.dig("destination", "anchor", "message_id")
    end
  end

  test "marks an unregistered device as failed" do
    user = User.create!(clerk_id: "expo_failed", email: "expo-failed@example.com", role: :student)
    token = user.mobile_push_tokens.create!(token: "ExpoPushToken[failed-device]", platform: "ios", last_seen_at: Time.current)
    announcement = Announcement.create!(title: "Failed token test", body: "Test", author: user, audience: :global, status: :published)
    notification = user.notifications.create!(notifiable: announcement, notification_type: :message, title: "New message", body: "Hello", path: "/messages/1")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "error", details: { error: "DeviceNotRegistered" } } ] }.to_json

    with_http_response(response) do |_connection|
      ExpoPushNotificationService.new.deliver_notifications([ notification ]) { { title: "Test", body: "Test" } }
    end

    assert token.reload.failed_at.present?
  end

  test "reuses one HTTPS connection across push batches" do
    user = User.create!(clerk_id: "expo_batches", email: "expo-batches@example.com", role: :student)
    101.times do |index|
      user.mobile_push_tokens.create!(token: "ExpoPushToken[batch-#{index}]", platform: "ios", last_seen_at: Time.current)
    end
    announcement = Announcement.create!(title: "Batch test", body: "Test", author: user, audience: :global, status: :published)
    notification = user.notifications.create!(notifiable: announcement, notification_type: :announcement, title: "Batch", body: "Test", path: "/updates")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: Array.new(100) { { status: "ok" } } }.to_json

    with_http_response(response) do |connection|
      ExpoPushNotificationService.new.deliver_notifications([ notification ]) { { title: "Test", body: "Test" } }
      assert_equal 1, connection.start_count
      assert_equal 2, connection.request_count
    end
  end

  test "preloads active device tokens without querying once per notification" do
    author = User.create!(clerk_id: "expo_author", email: "expo-author@example.com", role: :instructor)
    announcement = Announcement.create!(title: "Cohort update", body: "Test", author: author, audience: :global, status: :published)
    notifications = 3.times.map do |index|
      user = User.create!(clerk_id: "expo_recipient_#{index}", email: "expo-recipient-#{index}@example.com", role: :student)
      user.mobile_push_tokens.create!(token: "ExpoPushToken[recipient-#{index}]", platform: "ios", last_seen_at: Time.current)
      user.notifications.create!(notifiable: announcement, notification_type: :announcement, title: "Update", body: "Test", path: "/updates")
    end
    notifications.first.user.mobile_push_tokens.create!(token: "ExpoPushToken[failed-recipient]", platform: "ios", last_seen_at: Time.current, failed_at: Time.current)
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: Array.new(3) { { status: "ok" } } }.to_json
    token_selects = 0
    count_token_selects = lambda do |_name, _started, _finished, _unique_id, payload|
      token_selects += 1 if payload[:sql].start_with?('SELECT "mobile_push_tokens".*')
    end

    with_http_response(response) do |connection|
      ActiveSupport::Notifications.subscribed(count_token_selects, "sql.active_record") do
        ExpoPushNotificationService.new.deliver_notifications(Notification.where(id: notifications.map(&:id))) { { title: "Test", body: "Test" } }
      end

      assert_equal 3, JSON.parse(connection.request_received.body).length
    end
    assert_equal 1, token_selects
  end

  test "message email preference does not suppress unrelated mobile push" do
    user = User.create!(clerk_id: "expo_opted_out", email: "expo-opted-out@example.com", role: :student, message_email_notifications_enabled: false)
    user.mobile_push_tokens.create!(token: "ExpoPushToken[opted-out]", platform: "ios", last_seen_at: Time.current)
    announcement = Announcement.create!(title: "Opt out", body: "Test", author: user, audience: :global, status: :published)
    notification = user.notifications.create!(notifiable: announcement, notification_type: :announcement, title: "Update", body: "Test", path: "/updates")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" } ] }.to_json

    with_http_response(response) do |connection|
      delivered = ExpoPushNotificationService.new.deliver_notifications([ notification ]) { { title: "Test", body: "Test" } }

      assert delivered
      assert_equal "ExpoPushToken[opted-out]", JSON.parse(connection.request_received.body).first.fetch("to")
    end
  end

  test "mobile push preference suppresses delivery without disabling message email" do
    user = User.create!(clerk_id: "expo_mobile_opted_out", email: "expo-mobile-opted-out@example.com", role: :student, mobile_push_notifications_enabled: false, message_email_notifications_enabled: true)
    user.mobile_push_tokens.create!(token: "ExpoPushToken[mobile-opted-out]", platform: "ios", last_seen_at: Time.current)
    notification = Notification.create!(user: user, notification_type: :announcement, title: "Test", body: "Test", path: "/updates", notifiable: user)
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [] }.to_json

    with_http_response(response) do |connection|
      delivered = ExpoPushNotificationService.new.deliver_notifications([ notification ]) { { title: "Test", body: "Test" } }
      assert_equal false, delivered
      assert_nil connection.request_received
    end
  end

  test "inline delivery sends the current push before draining due receipts" do
    user = User.create!(clerk_id: "expo_inline_receipt", email: "expo-inline-receipt@example.com", role: :student)
    token = user.mobile_push_tokens.create!(token: "ExpoPushToken[inline-receipt]", platform: "ios", last_seen_at: Time.current)
    ExpoPushReceipt.create!(mobile_push_token: token, receipt_id: "receipt-inline-failed", available_at: 1.minute.ago)
    notification = Notification.create!(user: user, notification_type: :announcement, title: "Test", body: "Test", path: "/updates", notifiable: user)
    send_response = Net::HTTPOK.new("1.1", "200", "OK")
    send_response.instance_variable_set(:@read, true)
    send_response.body = { data: [ { status: "ok" } ] }.to_json
    receipt_response = Net::HTTPOK.new("1.1", "200", "OK")
    receipt_response.instance_variable_set(:@read, true)
    receipt_response.body = { data: { "receipt-inline-failed" => { status: "error", details: { error: "DeviceNotRegistered" } } } }.to_json
    original_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :inline

    with_http_response(send_response) do |connection|
      request_paths = []
      connection.define_singleton_method(:request) do |request|
        self.request_received = request
        self.request_count = request_count.to_i + 1
        request_paths << request.path
        request.path == ExpoPushReceiptService::ENDPOINT.request_uri ? receipt_response : send_response
      end
      delivered = ExpoPushNotificationService.new.deliver_notifications([ notification ]) { { title: "Test", body: "Test" } }
      assert delivered
      assert_equal [ ExpoPushNotificationService::ENDPOINT.request_uri, ExpoPushReceiptService::ENDPOINT.request_uri ], request_paths
    end

    assert token.reload.failed_at.present?
    assert_not ExpoPushReceipt.exists?(receipt_id: "receipt-inline-failed")
  ensure
    ActiveJob::Base.queue_adapter = original_adapter if original_adapter
  end

  test "submission pushes use native staff and student destinations" do
    student = User.create!(clerk_id: "expo_submission_student", email: "expo-submission-student@example.com", role: :student)
    staff = User.create!(clerk_id: "expo_submission_staff", email: "expo-submission-staff@example.com", role: :instructor)
    student.mobile_push_tokens.create!(token: "ExpoPushToken[submission-student]", platform: "ios", last_seen_at: Time.current)
    staff.mobile_push_tokens.create!(token: "ExpoPushToken[submission-staff]", platform: "ios", last_seen_at: Time.current)
    curriculum = Curriculum.create!(name: "Expo submission curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Expo submission cohort", start_date: Date.current, status: :active)
    enrollment = Enrollment.create!(user: student, cohort: cohort, status: :active)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Module", position: 0, day_offset: 0, schedule_days: "weekdays")
    lesson = Lesson.create!(curriculum_module: mod, title: "Lesson", position: 0, release_day: 0)
    block = ContentBlock.create!(lesson: lesson, block_type: :exercise, position: 0, title: "Exercise")
    submission = Submission.create!(user: student, enrollment: enrollment, content_block: block, text: "Ready")
    notifications = [
      student.notifications.create!(notifiable: submission, notification_type: :submission, title: "Graded", body: "Done", path: "/lessons/#{lesson.id}"),
      staff.notifications.create!(notifiable: submission, notification_type: :submission, title: "Review", body: "Ready", path: "/admin/submissions/#{submission.id}?cohort_id=#{cohort.id}&student_id=#{student.id}")
    ]
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" }, { status: "ok" } ] }.to_json

    with_http_response(response) do |connection|
      ExpoPushNotificationService.submission_changed(submission, Notification.where(id: notifications.map(&:id)))
      paths = JSON.parse(connection.request_received.body).map { |payload| payload.dig("data", "path") }
      assert_includes paths, "/lesson/#{lesson.id}"
      assert_includes JSON.parse(connection.request_received.body).map { |payload| payload.dig("data", "destination_path") }, "/lesson/#{lesson.id}?cohort_id=#{cohort.id}&block_id=#{block.id}"
      assert_includes paths, "/staff/submission/#{submission.id}?cohort_id=#{cohort.id}&student_id=#{student.id}"
      assert JSON.parse(connection.request_received.body).all? { |payload| payload.fetch("channelId") == "learning" }
    end
  end

  test "submission push rejects foreign and non-query notification path suffixes" do
    submission = Struct.new(:id).new(31)

    foreign = Struct.new(:path).new("/admin/submissions/99?cohort_id=4&student_id=18")
    assert_equal "/staff/submission/31", ExpoPushNotificationService.mobile_staff_submission_path(submission, foreign)

    non_query = Struct.new(:path).new("/admin/submissions/31/history")
    assert_equal "/staff/submission/31", ExpoPushNotificationService.mobile_staff_submission_path(submission, non_query)
  end

  test "help request pushes open the exact native staff record" do
    student = User.create!(clerk_id: "expo_help_student", email: "expo-help-student@example.com", role: :student)
    staff = User.create!(clerk_id: "expo_help_staff", email: "expo-help-staff@example.com", role: :instructor)
    student.mobile_push_tokens.create!(token: "ExpoPushToken[help-student]", platform: "ios", last_seen_at: Time.current)
    staff.mobile_push_tokens.create!(token: "ExpoPushToken[help-staff]", platform: "ios", last_seen_at: Time.current)
    curriculum = Curriculum.create!(name: "Expo help curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Expo help cohort", start_date: Date.current, status: :active)
    Enrollment.create!(user: student, cohort: cohort, status: :active)
    help_request = HelpRequest.create!(student: student, cohort: cohort, context_type: :lesson, context_source: :primary, context_id: 42, context_label: "Connected records", context_path: "/lessons/42", category: :concept, urgency: :normal, message: "Where should I look next?")
    notifications = [
      student.notifications.create!(notifiable: help_request, notification_type: :help_request, title: "Response", body: "Open your lesson", path: "/lessons/42"),
      staff.notifications.create!(notifiable: help_request, notification_type: :help_request, title: "Student asked for help", body: "Connected records", path: "/admin/support")
    ]
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" }, { status: "ok" } ] }.to_json

    with_http_response(response) do |connection|
      ExpoPushNotificationService.help_request_changed(help_request, Notification.where(id: notifications.map(&:id)))
      paths = JSON.parse(connection.request_received.body).map { |payload| payload.dig("data", "path") }
      assert_includes paths, "/lesson/42"
      assert_includes JSON.parse(connection.request_received.body).map { |payload| payload.dig("data", "destination_path") }, "/lesson/42?cohort_id=#{cohort.id}&help_request=#{help_request.id}"
      assert_includes paths, "/staff/support/#{help_request.id}"
      assert JSON.parse(connection.request_received.body).all? { |payload| payload.fetch("channelId") == "learning" }
    end
  end

  test "recording help pushes retain the installed library path and add exact recording context" do
    student = User.create!(clerk_id: "expo_recording_student", email: "expo-recording@example.test", role: :student)
    student.mobile_push_tokens.create!(token: "ExpoPushToken[recording]", platform: "ios", last_seen_at: Time.current)
    curriculum = Curriculum.create!(name: "Recording push")
    cohort = Cohort.create!(curriculum: curriculum, name: "Recording cohort", start_date: Date.current, status: :active)
    Enrollment.create!(user: student, cohort: cohort, status: :active)
    request = HelpRequest.create!(student: student, cohort: cohort, context_type: :recording, context_source: :primary, context_id: 9, context_label: "Recording", context_path: "/recordings", category: :concept, urgency: :normal, message: "Please explain")
    notification = student.notifications.create!(notifiable: request, notification_type: :help_request, title: "Response", path: LearningDestination.help_request(request))
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" } ] }.to_json
    with_http_response(response) do |connection|
      ExpoPushNotificationService.help_request_changed(request, [ notification ])
      payload = JSON.parse(connection.request_received.body).first.fetch("data")
      assert_equal "/recordings", payload.fetch("path")
      assert_equal "/recording/9?cohort_id=#{cohort.id}", payload.fetch("destination_path")
    end
  end

  test "intervention pushes use the learning channel" do
    user = User.create!(clerk_id: "expo_intervention_staff", email: "expo-intervention-staff@example.com", role: :instructor)
    user.mobile_push_tokens.create!(token: "ExpoPushToken[intervention-staff]", platform: "ios", last_seen_at: Time.current)
    intervention = Struct.new(:id).new(42)
    notification = user.notifications.create!(notifiable: user, notification_type: :intervention, title: "Follow-up due", body: "Student needs support", path: "/admin/interventions/42")
    response = Net::HTTPOK.new("1.1", "200", "OK")
    response.instance_variable_set(:@read, true)
    response.body = { data: [ { status: "ok" } ] }.to_json

    with_http_response(response) do |connection|
      ExpoPushNotificationService.intervention_changed(intervention, [ notification ])
      payload = JSON.parse(connection.request_received.body).first
      assert_equal "learning", payload.fetch("channelId")
      assert_equal "/staff/intervention/42", payload.dig("data", "path")
      assert_equal "/staff/intervention/42", payload.dig("data", "destination_path")
    end
  end

  test "a stalled Expo response is cut off at the delivery deadline" do
    user = User.create!(clerk_id: "expo_stalled", email: "expo-stalled@example.com", role: :student)
    token = user.mobile_push_tokens.create!(token: "ExpoPushToken[stalled]", platform: "ios", last_seen_at: 1.day.ago)
    notification = Notification.create!(user: user, notification_type: :announcement, title: "Test", body: "Test", path: "/updates", notifiable: user)
    original_deadline = ExpoPushNotificationService::DELIVERY_DEADLINE
    ExpoPushNotificationService.send(:remove_const, :DELIVERY_DEADLINE)
    ExpoPushNotificationService.const_set(:DELIVERY_DEADLINE, 0.2)

    with_http_response(nil) do |connection|
      # Bytes trickling in forever: Net::HTTP's read_timeout never fires.
      connection.define_singleton_method(:request) { |_request| sleep 30 }
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      delivered = ExpoPushNotificationService.new.deliver_notifications([ notification ]) { { title: "Test", body: "Test" } }

      assert delivered
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1
    end

    assert_nil token.reload.failed_at
    assert_operator token.last_seen_at, :<, 1.hour.ago
  ensure
    if original_deadline
      ExpoPushNotificationService.send(:remove_const, :DELIVERY_DEADLINE)
      ExpoPushNotificationService.const_set(:DELIVERY_DEADLINE, original_deadline)
    end
  end

  private

  def expo_notice(school, record, name)
    user = User.create!(clerk_id: "#{school.slug}-#{name}", email: "#{school.slug}-#{name}@example.test", role: :student)
    user.mobile_push_tokens.create!(token: "ExpoPushToken[#{school.slug}-#{name}]", platform: "ios", last_seen_at: Time.current)
    school.school_memberships.find_or_create_by!(user: user) { |membership| membership.assign_attributes(role: :student, state: :active) }
    user.notifications.create!(notifiable: record, notification_type: :system, title: "Added", path: "/", school_id: school.id)
  end

  def expo_response(klass, notices = [])
    code = klass == Net::HTTPOK ? "200" : "503"
    response = klass.new("1.1", code, "")
    response.instance_variable_set(:@read, true)
    response.body = klass == Net::HTTPOK ? { data: notices.map { { status: "ok" } } }.to_json : ""
    response
  end

  def with_expo_batch_size(size)
    original = ExpoPushNotificationService::BATCH_SIZE
    ExpoPushNotificationService.send(:remove_const, :BATCH_SIZE)
    ExpoPushNotificationService.const_set(:BATCH_SIZE, size)
    yield
  ensure
    ExpoPushNotificationService.send(:remove_const, :BATCH_SIZE)
    ExpoPushNotificationService.const_set(:BATCH_SIZE, original)
  end

  def with_http_response(response)
    connection = Struct.new(:use_ssl, :open_timeout, :read_timeout, :write_timeout) do
      attr_accessor :request_received, :request_count, :response, :start_count

      def request(request)
        self.request_received = request
        self.request_count = request_count.to_i + 1
        response
      end

      def start
        self.start_count = start_count.to_i + 1
        yield self
      end
    end.new
    connection.response = response

    original_new = Net::HTTP.method(:new)
    Net::HTTP.define_singleton_method(:new) { |*| connection }
    yield connection
  ensure
    Net::HTTP.define_singleton_method(:new, original_new) if original_new
  end
end
