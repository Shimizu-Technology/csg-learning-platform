require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"
require_relative "../support/locked_delivery_counters"

# W5-SIGNALS (#37) and W5-SEND-BUDGET (#38) across the send paths: the staff
# endpoint, announcements, new DMs, push, email, message fan-out and the tick.
class SchoolSendingTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper
  include QueryCounter
  include LockedDeliveryCounters

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS SCHOOL_SEND_BUDGETS RESEND_API_KEY RESEND_FROM_EMAIL PUBLIC_FRONTEND_URL OPS_ALERT_EMAILS].freeze

  setup do
    @env = ENV.to_h.slice(*ENV_KEYS)
    ENV_KEYS.each { |key| ENV.delete(key) }
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      { "sub" => token, "email" => User.find_by!(clerk_id: token).email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "UTC")
    @school_a = School.create!(slug: "send-a", name: "Send Academy", time_zone: "America/Chicago")
    @school_b = School.create!(slug: "send-b", name: "Budget Bay", time_zone: "America/Chicago")
    @admin_a = account("send-admin-a", :admin, @school_a)
    @teacher_a = account("send-teacher-a", :instructor, @school_a)
    @student_a = account("send-student-a", :student, @school_a)
    @admin_b = account("send-admin-b", :admin, @school_b)
    activate
  end

  teardown do
    ENV_KEYS.each { |key| @env.key?(key) ? ENV[key] = @env[key] : ENV.delete(key) }
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "staff read the sending state, only admins release it, and another school never sees or releases it" do
    hold = SchoolSendHold.trip!(@school_a.id, "push_budget", { "count" => 50_001, "limit" => 50_000 })
    DeliverySignals.failure!(@school_a.id, :email)
    SendBudget.consume(@school_a.id, :email, by: 0)

    get "/api/v1/school_sending", headers: auth(@teacher_a, @school_a)
    assert_response :ok
    sending = response.parsed_body.fetch("school_sending")
    assert sending.fetch("enforced")
    assert_equal [ hold.id, "push_budget" ], sending.fetch("hold").values_at("id", "reason")
    assert_includes sending.dig("hold", "message"), "daily push notification limit"
    assert_equal({ "channel" => "email", "used" => 0, "limit" => 5_000 }, sending.fetch("budgets").first)
    assert_equal({ "channel" => "email", "count" => 1, "threshold" => 10 }, sending.fetch("failures").first)

    get "/api/v1/school_sending", headers: auth(@student_a, @school_a)
    assert_response :forbidden
    post "/api/v1/school_sending/release", params: { hold_id: hold.id, note: "Not mine" }, headers: auth(@teacher_a, @school_a), as: :json
    assert_response :forbidden

    get "/api/v1/school_sending", headers: auth(@admin_b, @school_b)
    assert_response :ok
    assert_nil response.parsed_body.dig("school_sending", "hold")
    assert_empty response.parsed_body.dig("school_sending", "recent_holds")
    post "/api/v1/school_sending/release", params: { hold_id: hold.id }, headers: auth(@admin_b, @school_b), as: :json
    assert_response :conflict
    assert_nil response.parsed_body.dig("school_sending", "hold"), "school B sees only its own state"
    assert SchoolSendHold.active_for(@school_a.id)

    post "/api/v1/school_sending/release", params: { hold_id: hold.id, note: "x" * 501 }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :unprocessable_entity
    post "/api/v1/school_sending/release", params: { note: "No hold named" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :unprocessable_entity
    post "/api/v1/school_sending/release", params: { hold_id: hold.id, note: "Expected launch-week volume" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :ok
    released = response.parsed_body.fetch("school_sending")
    assert_nil released.fetch("hold")
    assert_equal [ "send-admin-a Admin", "Expected launch-week volume" ], released.dig("recent_holds", 0).values_at("released_by_name", "release_note")
  end

  test "a stale tab cannot release a newer pause: 409 with the current hold" do
    old_hold = SchoolSendHold.trip!(@school_a.id, "push_budget", { "count" => 50_001 })
    old_hold.release!(user: @admin_a)
    current = SchoolSendHold.trip!(@school_a.id, "complaint_rate", { "count" => 4 })

    post "/api/v1/school_sending/release", params: { hold_id: old_hold.id }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :conflict
    body = response.parsed_body
    assert_includes body.fetch("error"), "changed since you opened it"
    assert_equal current.id, body.dig("school_sending", "hold", "id")
    assert SchoolSendHold.active_for(@school_a.id), "the newer pause stays in place"

    current.release!(user: @admin_b)
    post "/api/v1/school_sending/release", params: { hold_id: current.id }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :conflict
    assert_nil response.parsed_body.dig("school_sending", "hold")
  end

  test "flag off: a counter table that cannot be written never stops CSG from posting or publishing an update" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    legacy_admin = User.create!(clerk_id: "send-locked-admin", email: "send-locked-admin@example.test", first_name: "Locked", last_name: "Admin", role: :admin,
      community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    draft = Announcement.create!(title: "Draft", body: "Later", audience: :global, status: :draft, author: legacy_admin)
    scheduled = Announcement.create!(title: "Scheduled", body: "Hi", audience: :global, status: :draft, author: legacy_admin)
    scheduled.update_columns(scheduled_for: 1.minute.ago, scheduled_by_id: legacy_admin.id)

    with_locked_delivery_counters do
      post "/api/v1/announcements", params: { title: "Locked counters", body: "Hello", audience: "global", status: "published" }, headers: auth(legacy_admin), as: :json
      assert_response :created
      patch "/api/v1/announcements/#{draft.id}", params: { status: "published" }, headers: auth(legacy_admin), as: :json
      assert_response :ok
      ScheduledAnnouncementPublisher.new.call(now: Time.current)
      # The business transaction is still usable after the failed counter write.
      assert User.create!(clerk_id: "send-after-lock", email: "send-after-lock@example.test", role: :student)
    end

    assert Announcement.find_by!(title: "Locked counters").published?
    assert draft.reload.published?
    assert scheduled.reload.published?
    assert_equal 0, SendBudget.usage(@csg.id).fetch("announcements")
  end

  test "flag off: a lock on school_send_holds never stops CSG from posting an update" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    legacy_admin = User.create!(clerk_id: "send-hold-lock-admin", email: "send-hold-lock-admin@example.test", first_name: "Hold", last_name: "Lock", role: :admin,
      community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    with_locked_delivery_counters(table: "school_send_holds") do
      post "/api/v1/announcements", params: { title: "Holds locked", body: "Hello", audience: "global", status: "published" }, headers: auth(legacy_admin), as: :json
      assert_response :created
      assert User.create!(clerk_id: "send-after-hold-lock", email: "send-after-hold-lock@example.test", role: :student)
    end
    assert Announcement.find_by!(title: "Holds locked").published?
  end

  test "every counted path fails open on a real counter failure inside an open transaction" do
    configure_mail
    workspace, classmate, = community(@school_a, @student_a)
    message = direct_message(@school_a, @admin_a, @teacher_a)
    enrollment_id, notice_ids = enrollment_notices(@school_a, 2)
    sent = []
    original = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) { |params, *_args, **_options| sent << params; { id: "locked-#{sent.size}" } }

    deliveries = capture_push(:system_notice) do
      with_locked_delivery_counters do
        ActiveRecord::Base.transaction do
          assert NotificationEmailService.send_message_mention(user: @teacher_a, message: message)
          PushNotificationJob.perform_now("Enrollment", enrollment_id, notice_ids)
          assert_nil NewDirectConversationLimit.check(school_id: @school_a.id, user: @student_a, staff: false)
          DeliverySignals.failure!(@school_a.id, :email)
          assert SendBudget.consume(@school_a.id, :announcements).allowed?
          assert User.create!(clerk_id: "send-locked-tx", email: "send-locked-tx@example.test", role: :student)
        end
        post "/api/v1/direct_conversations", params: { workspace_id: workspace.id, user_ids: [ classmate.id ] }, headers: auth(@student_a, @school_a), as: :json
        assert_response :created
      end
    end
    assert_equal 1, sent.size
    assert_equal 2, deliveries.size
  ensure
    Resend::Emails.define_singleton_method(:send, original) if original
  end

  test "an invalid update is refused before it is charged to the budget" do
    post "/api/v1/announcements", params: { title: "", body: "Hello", audience: "global", status: "published" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :unprocessable_entity
    assert_equal 0, SendBudget.usage(@school_a.id).fetch("announcements")

    post "/api/v1/announcements", params: { title: "Draft", body: "Later", audience: "global", status: "draft" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :created
    draft_id = response.parsed_body.dig("announcement", "id")
    patch "/api/v1/announcements/#{draft_id}", params: { status: "published", title: "" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :unprocessable_entity
    assert_equal 0, SendBudget.usage(@school_a.id).fetch("announcements")
  end

  test "a paused school cannot post an update and staff see why; drafts save and school B still posts" do
    SchoolSendHold.trip!(@school_a.id, "complaint_rate", { "count" => 4 })

    post "/api/v1/announcements", params: { title: "Paused", body: "Hello", audience: "global", status: "published" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch("errors").first, "too many recipients marked the school's email as spam"
    assert_equal 0, Announcement.where(school_id: @school_a.id).count

    post "/api/v1/announcements", params: { title: "Draft", body: "Later", audience: "global", status: "draft" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :created
    draft_id = response.parsed_body.dig("announcement", "id")
    patch "/api/v1/announcements/#{draft_id}", params: { status: "published" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :unprocessable_entity
    assert Announcement.find(draft_id).draft?

    post "/api/v1/announcements", params: { title: "B", body: "Hello", audience: "global", status: "published" }, headers: auth(@admin_b, @school_b), as: :json
    assert_response :created
  end

  test "the update that goes over the daily announcement budget trips the hold" do
    ENV["SCHOOL_SEND_BUDGETS"] = { "send-a" => { "announcements" => 1 } }.to_json
    post "/api/v1/announcements", params: { title: "One", body: "Hello", audience: "global", status: "published" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :created
    post "/api/v1/announcements", params: { title: "Two", body: "Hello", audience: "global", status: "published" }, headers: auth(@admin_a, @school_a), as: :json
    assert_response :unprocessable_entity
    assert_equal "announcement_budget", SchoolSendHold.active_for(@school_a.id).reason
    assert_nil SchoolSendHold.active_for(@school_b.id)
  end

  test "a scheduled update in a paused school returns to its author's drafts with the reason" do
    announcement = Announcement.create!(title: "Scheduled", body: "Hi", audience: :global, status: :draft, author: @admin_a, school_id: @school_a.id)
    announcement.update_columns(scheduled_for: 1.minute.ago, scheduled_by_id: @admin_a.id)
    SchoolSendHold.trip!(@school_a.id, "email_budget", { "count" => 5_001 })

    ScheduledAnnouncementPublisher.new.call(now: Time.current)

    announcement.reload
    assert announcement.draft?
    assert_equal "Not sent: sending is paused for this school.", announcement.schedule_failure
    assert_equal "Not sent: sending is paused for this school.", @admin_a.notifications.find_by!(notifiable: announcement).title
  end

  test "flag off: CSG updates are counted but never refused, however far over the budget" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    ENV["SCHOOL_SEND_BUDGETS"] = { "csg" => { "announcements" => 1 } }.to_json
    legacy_admin = User.create!(clerk_id: "send-legacy-admin", email: "send-legacy-admin@example.test", first_name: "Legacy", last_name: "Admin", role: :admin,
      community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    3.times do |index|
      post "/api/v1/announcements", params: { title: "CSG #{index}", body: "Hello", audience: "global", status: "published" }, headers: auth(legacy_admin), as: :json
      assert_response :created
    end
    assert_equal 3, SendBudget.usage(@csg.id).fetch("announcements")
    assert_equal 0, SchoolSendHold.count
  end

  test "new DMs are limited per sender in an active school; reopening is free and other senders are unaffected" do
    workspace, classmate, other = community(@school_a, @student_a)
    prime_new_dm_count(@school_a, @student_a, 20)

    post "/api/v1/direct_conversations", params: { workspace_id: workspace.id, user_ids: [ classmate.id ] }, headers: auth(@student_a, @school_a), as: :json
    assert_response :too_many_requests
    assert_includes response.parsed_body.fetch("error"), "started a lot of new conversations"
    assert_operator response.headers["Retry-After"].to_i, :>, 0

    existing = DirectConversation.find_or_create_for!(workspace: workspace, users: [ @student_a, other ], context: SchoolContext.resolve(user: @student_a, selector: @school_a.slug))
    post "/api/v1/direct_conversations", params: { workspace_id: workspace.id, user_ids: [ other.id ] }, headers: auth(@student_a, @school_a), as: :json
    assert_response :created
    assert_equal existing.id, response.parsed_body.dig("direct_conversation", "id")

    post "/api/v1/direct_conversations", params: { workspace_id: workspace.id, user_ids: [ classmate.id ] }, headers: auth(other, @school_a), as: :json
    assert_response :created
  end

  test "flag off: the new-DM limit only logs" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    sender = User.create!(clerk_id: "send-legacy-dm", email: "send-legacy-dm@example.test", first_name: "Legacy", last_name: "Sender", role: :student,
      community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    workspace = Workspace.create!(name: "Legacy community", slug: "send-legacy-community", workspace_type: :community)
    peer = User.create!(clerk_id: "send-legacy-peer", email: "send-legacy-peer@example.test", first_name: "Legacy", last_name: "Peer", role: :student)
    [ sender, peer ].each { |user| workspace.workspace_memberships.create!(user: user, role: :member) }
    prime_new_dm_count(@csg, sender, 50)

    post "/api/v1/direct_conversations", params: { workspace_id: workspace.id, user_ids: [ peer.id ] }, headers: auth(sender), as: :json
    assert_response :created
  end

  test "a paused school's pushes are dropped while another school's still go out" do
    deliveries = capture_push(:system_notice) do
      SchoolSendHold.trip!(@school_a.id, "push_budget", { "count" => 1 })
      PushNotificationJob.perform_now("Enrollment", *enrollment_notices(@school_a, 2))
      PushNotificationJob.perform_now("Enrollment", *enrollment_notices(@school_b, 2))
    end
    assert_equal [ @school_b.id ], deliveries.flatten.map(&:school_id).uniq
    assert_equal 2, deliveries.size, "web and Expo each push school B once"
    assert_equal 2, SendBudget.usage(@school_b.id).fetch("push"), "each notification counts once, not once per provider"
    assert_equal 0, SendBudget.usage(@school_a.id).fetch("push")
  end

  test "the push budget adds the same queries for two recipients as for eight" do
    capture_push(:system_notice) do
      small_job = enrollment_notices(@school_a, 2)
      large_job = enrollment_notices(@school_b, 8)
      small = capture_queries { PushNotificationJob.perform_now("Enrollment", *small_job) }
      large = capture_queries { PushNotificationJob.perform_now("Enrollment", *large_job) }
      gate = ->(queries) { queries.count { |query| query.include?("delivery_counters") || query.include?("school_send_holds") } }
      assert_equal 2, gate.call(small), "one budget read and one increment for the school"
      assert_equal gate.call(small), gate.call(large)
      assert_equal small.size, large.size, "1 school, 2 vs 8 recipients\n#{large.join("\n")}"
    end
  end

  test "flag off: CSG pushes go out even far over the push budget" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    ENV["SCHOOL_SEND_BUDGETS"] = { "csg" => { "push" => 1 } }.to_json
    curriculum = Curriculum.create!(name: "Legacy push")
    cohort = Cohort.create!(curriculum: curriculum, name: "Legacy push", start_date: Date.current, status: :active)
    learner = User.create!(clerk_id: "send-legacy-push", email: "send-legacy-push@example.test", role: :student)
    enrollment = Enrollment.create!(user: learner, cohort: cohort)
    notices = 3.times.map { |index| User.create!(clerk_id: "send-legacy-push-#{index}", email: "send-legacy-push-#{index}@example.test", role: :admin) }
      .map { |user| user.notifications.create!(notifiable: enrollment, notification_type: :system, title: "Enrolled", path: "/") }

    deliveries = capture_push(:system_notice) { PushNotificationJob.perform_now("Enrollment", enrollment.id, notices.map(&:id)) }
    assert_equal [ notices.map(&:id).sort ] * 2, deliveries.map { |items| items.map(&:id).sort }
    assert_equal 3, SendBudget.usage(@csg.id).fetch("push")
  end

  test "a provider failure counts toward that school's push signal" do
    original = WebPushNotificationService.method(:system_notice)
    WebPushNotificationService.define_singleton_method(:system_notice) { |*| raise "provider down" }
    capture_push(:system_notice, services: [ ExpoPushNotificationService ]) do
      PushNotificationJob.perform_now("Enrollment", *enrollment_notices(@school_a, 1))
    end
    assert_equal 1, DeliverySignals.current(@school_a.id).fetch("push")
    assert_equal 0, DeliverySignals.current(@school_b.id).fetch("push")
  ensure
    WebPushNotificationService.define_singleton_method(:system_notice, original)
  end

  test "a paused school's email is skipped like a suppressed recipient, and a Resend failure counts toward its email signal" do
    configure_mail
    message = direct_message(@school_a, @admin_a, @teacher_a)
    notice = @teacher_a.notifications.create!(notifiable: message, notification_type: :direct_message, school_id: @school_a.id, title: "New message", path: "/messages")
    sent = []
    original = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) { |params, *_args, **_options| sent << params; { id: "sent-#{sent.size}" } }

    SchoolSendHold.trip!(@school_a.id, "email_budget", { "count" => 5_001 })
    assert_equal false, NotificationEmailService.send_message_notification(user: @teacher_a, message: message, notification: notice)
    assert_equal false, NotificationEmailService.send_message_mention(user: @teacher_a, message: message)
    assert_empty sent

    SchoolSendHold.active_for(@school_a.id).release!(user: @admin_a)
    assert NotificationEmailService.send_message_mention(user: @teacher_a, message: message)
    assert_equal 1, sent.size
    assert_equal 1, SendBudget.usage(@school_a.id).fetch("email")

    SchoolSendHold.trip!(@school_a.id, "email_budget", { "count" => 5_001 })
    assert_equal :suppressed, NotificationEmailService.send_learner_nudge(user: @teacher_a, cohort: nudge_cohort(@school_a),
      title: "Reminder", body: "Keep going", path: "/", essential: false), "reminders are discretionary"
    assert_equal 1, sent.size
    SchoolSendHold.active_for(@school_a.id).release!(user: @admin_a)

    Resend::Emails.define_singleton_method(:send) { |*_args, **_options| raise Resend::Error, "unavailable" }
    assert_equal false, NotificationEmailService.send_message_mention(user: @teacher_a, message: message)
    assert_equal 1, DeliverySignals.current(@school_a.id).fetch("email")
    assert_equal 0, DeliverySignals.current(@school_b.id).fetch("email")
  ensure
    Resend::Emails.define_singleton_method(:send, original) if original
  end

  test "an email whose sender or payload fails preflight never uses the school's budget" do
    configure_mail
    ENV["RESEND_FROM_EMAIL"] = "CSG Learn <notifications@codeschoolofguam.com>"
    message = direct_message(@school_a, @admin_a, @teacher_a)
    sent = []
    original = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) { |params, *_args, **_options| sent << params; { id: "unexpected" } }

    assert_equal false, NotificationEmailService.send_message_mention(user: @teacher_a, message: message), "no safe school sender"
    assert_equal false, NotificationEmailService.send_learner_nudge(user: @teacher_a, cohort: nudge_cohort(@school_a),
      title: "Reminder", body: "Keep going", path: "/", essential: false)
    assert_empty sent
    assert_equal 0, SendBudget.usage(@school_a.id).fetch("email")
  ensure
    Resend::Emails.define_singleton_method(:send, original) if original
  end

  test "a failed message fan-out is counted for its school even though its delivery transaction rolls back" do
    message = direct_message(@school_a, @admin_a, @teacher_a)
    NotificationDeliveryService.stub(:message_created, ->(*, **) { raise "fan-out failed" }) do
      assert_raises(RuntimeError) { MessageDeliveryService.created(message) }
    end
    assert_equal 1, DeliverySignals.current(@school_a.id).fetch("message_fanout")
    assert_equal 0, DeliverySignals.current(@school_b.id).fetch("message_fanout")
  end

  test "failed tick tasks count for their school, or for the platform" do
    failing = ->(*) { raise "task failed" }
    school_task = ScheduledTick::Task.new(name: "learner_nudges", daily_hour: nil, call: failing)
    platform_task = ScheduledTick::Task.new(name: "github_reconciliation", daily_hour: nil, hold_lock: false, call: failing)

    perform_enqueued_jobs { assert_not ScheduledTick.new(tasks: [ school_task, platform_task ]).call }

    [ @csg, @school_a, @school_b ].each { |school| assert_equal 1, DeliverySignals.current(school.id).fetch("scheduled_task") }
    assert_equal 1, DeliverySignals.current(nil).fetch("scheduled_task")
    assert_equal [ nil, @csg.id, @school_a.id, @school_b.id ].sort_by(&:to_i), SchoolDeliveryAlert.order(:school_id).pluck(:school_id).sort_by(&:to_i)
    assert_equal 1, @admin_a.notifications.where(notifiable_type: "SchoolDeliveryAlert").count
  end

  test "flag off: a failed CSG school task counts for CSG" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    task = ScheduledTick::Task.new(name: "daily_unlocks", daily_hour: nil, call: ->(*) { raise "task failed" })
    assert_not ScheduledTick.new(tasks: [ task ]).call
    assert_equal 1, DeliverySignals.current(@csg.id).fetch("scheduled_task")
    assert_equal 0, DeliverySignals.current(nil).fetch("scheduled_task")
  end

  test "a failed GitHub issue delivery counts for its school (CSG while the flag is off)" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    GithubIssueDeliveryDrain.new.send(:signal_failure, -1, :failed)
    assert_equal 1, DeliverySignals.current(@csg.id).fetch("github")
  end

  private

  def activate
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,send-a,send-b"
  end

  def configure_mail
    ENV.update("RESEND_API_KEY" => "re_test", "RESEND_FROM_EMAIL" => SchoolBranding::SCHOOL_FROM_MAILBOX, "PUBLIC_FRONTEND_URL" => "https://learn.example.test")
  end

  def account(name, role, school)
    user = User.create!(clerk_id: name, email: "#{name}@example.test", first_name: name, last_name: role.to_s.capitalize, role: role,
      community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    user.clerk_identities.create!(issuer: "https://test.clerk.invalid", clerk_user_id: name, last_seen_at: Time.current)
    school.school_memberships.create!(user: user, role: role, state: :active)
    CommunityPolicyAcceptance.find_or_create_by!(school_id: school.id, user_id: user.id, version: CommunityPolicy::VERSION) { |row| row.accepted_at = Time.current }
    user
  end

  def auth(user, school = nil)
    { "Authorization" => "Bearer #{user.clerk_id}" }.tap { |headers| headers["X-School-Slug"] = school.slug if school }
  end

  def community(school, sender)
    workspace = Workspace.create!(name: "#{school.name} community", slug: "#{school.slug}-send-community", workspace_type: :community, school_id: school.id)
    classmate = account("#{school.slug}-classmate", :student, school)
    other = account("#{school.slug}-other", :student, school)
    [ sender, classmate, other ].each { |user| workspace.workspace_memberships.create!(user: user, role: :member, school_id: school.id) }
    [ workspace, classmate, other ]
  end

  def prime_new_dm_count(school, user, count)
    DeliveryCounter.increment!("dm_new:s#{school.id}:u#{user.id}", window: NewDirectConversationLimit::WINDOW, by: count)
  end

  def direct_message(school, author, recipient)
    workspace = Workspace.create!(name: school.name, slug: "#{school.slug}-send-dm", school_id: school.id, workspace_type: :community)
    [ author, recipient ].each { |user| workspace.workspace_memberships.create!(user: user, role: :manager, school_id: school.id) }
    dm = DirectConversation.find_or_create_for!(workspace: workspace, users: [ author, recipient ],
      context: SchoolContext.resolve(user: author, selector: school.slug))
    dm.messages.create!(author: author, body: "Hello", school_id: school.id)
  end

  def nudge_cohort(school)
    curriculum = Curriculum.create!(name: "#{school.slug} nudge", school_id: school.id)
    Cohort.create!(curriculum: curriculum, name: "#{school.slug} nudge", start_date: Date.current, status: :active, school_id: school.id)
  end

  # An enrollment in the school and `count` system notices to its members.
  def enrollment_notices(school, count)
    curriculum = Curriculum.create!(name: "#{school.slug} push #{count}", school_id: school.id)
    cohort = Cohort.create!(curriculum: curriculum, name: "#{school.slug} push #{count}", start_date: Date.current, status: :active, school_id: school.id)
    learner = account("#{school.slug}-push-learner-#{count}", :student, school)
    enrollment = cohort.enrollments.create!(user: learner, school_id: school.id, curriculum_id: curriculum.id, status: :active)
    recipients = count.times.map { |index| account("#{school.slug}-push-#{count}-#{index}", :student, school) }
    notices = recipients.map do |user|
      user.notifications.create!(notifiable: enrollment, notification_type: :system, school_id: school.id, title: "Enrolled", path: "/")
    end
    [ enrollment.id, notices.map(&:id) ]
  end

  def capture_push(method, services: [ WebPushNotificationService, ExpoPushNotificationService ])
    deliveries = []
    originals = services.to_h { |service| [ service, service.method(method) ] }
    services.each do |service|
      service.define_singleton_method(method) { |_record, notifications| deliveries << notifications.to_a }
    end
    yield
    deliveries
  ensure
    originals&.each { |service, original| service.define_singleton_method(method, original) }
  end
end
