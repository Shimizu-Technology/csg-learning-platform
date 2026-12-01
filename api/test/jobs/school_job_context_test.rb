require "test_helper"

# Activation blocker #4: work that runs outside a request takes its school
# from the record it processes. Each job family runs here with no request
# context for a CSG record and an Actualize record. A helper reached without a
# school raises SchoolContext::MissingContext in test, so these runs also
# prove no contextless lookup remains on the path.
#
# Two-school coverage for the other families lives in
# school_communications_boundary_test.rb (push, message and mention email,
# announcement fan-out, scheduled announcements, daily unlocks),
# school_grading_and_support_test.rb (submission and grade notifications),
# learner_work_exports_test.rb (exports and nudges) and
# github_webhooks_test.rb (GitHub deliveries).
class SchoolJobContextTest < ActiveJob::TestCase
  setup do
    @original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    @worlds = { csg: world(@csg), actualize: world(@actualize) }
    assert_nil SchoolContext.current
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @original_slugs
  end

  test "intervention follow-ups notify each school's owner in that school" do
    interventions = @worlds.transform_values do |w|
      Intervention.create!(enrollment: w[:enrollment], owner: w[:instructor], created_by: w[:admin],
        trigger_type: :manual, status: :open, next_follow_up_at: 1.day.from_now)
    end
    # 23:00 UTC is past the 08:00 run hour in both Guam and Chicago.
    now = Time.current.utc.change(hour: 23)
    Intervention.where(id: interventions.values.map(&:id)).update_all(next_follow_up_at: now - 1.hour)

    task = ScheduledTick::TASKS.find { |candidate| candidate.name == "intervention_follow_ups" }
    assert ScheduledTick.new(now: now, dry_run: false, tasks: [ task ]).call

    interventions.each do |key, intervention|
      w = @worlds.fetch(key)
      assert_equal [ [ w[:school].id, w[:instructor].id ] ],
        Notification.where(notifiable: intervention).pluck(:school_id, :user_id), key
    end
  end

  test "admin alerts for a purchase go to the cohort's school admins" do
    @worlds.each do |key, w|
      purchase = CoursePurchase.create!(user: w[:student], cohort: w[:cohort], stripe_price_id: "price_#{key}",
        price_cents: 14_900, stripe_session_id: "cs_#{key}")
      purchase.update_columns(status: "paid")
      AdminAlertJob.perform_now("CoursePurchase", purchase.id)

      assert_equal [ [ w[:school].id, w[:admin].id ] ],
        Notification.where(notifiable: purchase).pluck(:school_id, :user_id), key
    end
  end

  test "admin pushes for purchases and reports reach the record's school admins" do
    pushed = []
    capture = ->(_record, notifications) { pushed.concat(notifications.map { |notice| [ notice.notifiable_type, notice.school_id, notice.user_id ] }) }
    originals = [ WebPushNotificationService, ExpoPushNotificationService ].to_h { |service| [ service, service.method(:admin_alert) ] }
    originals.each_key { |service| service.define_singleton_method(:admin_alert, &capture) }

    expected = []
    @worlds.each do |key, w|
      purchase = CoursePurchase.create!(user: w[:student], cohort: w[:cohort], stripe_price_id: "price_push_#{key}",
        price_cents: 14_900, stripe_session_id: "cs_push_#{key}")
      purchase.update_columns(status: "paid", school_id: (w[:school].id unless key == :actualize))
      conversation = DirectConversation.find_or_create_for!(workspace: w[:workspace], users: [ w[:instructor], w[:student] ])
      message = conversation.messages.create!(author: w[:instructor], body: "Reported", school_id: w[:school].id)
      report = ContentReport.create!(reporter: w[:student], reported_user: w[:instructor], message: message, reason: :other)
      perform_enqueued_jobs(only: PushNotificationJob) do
        [ purchase, report ].each { |record| NotificationDeliveryService.admin_alert(record) }
      end
      expected.push([ "CoursePurchase", w[:school].id, w[:admin].id ], [ "ContentReport", w[:school].id, w[:admin].id ])
    end

    # Each provider pushes each alert once.
    assert_equal (expected * 2).sort, pushed.sort
  ensure
    originals&.each { |service, original| service.define_singleton_method(:admin_alert, original) }
  end

  test "a deletion request alerts only the platform owner with no school" do
    w = @worlds.fetch(:actualize)
    owner = @worlds.fetch(:csg).fetch(:student)
    original_owner = ENV["PLATFORM_OWNER_USER_ID"]
    ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s
    request = DataDeletionRequest.create!(user: w[:student])
    pushed = []
    capture = ->(_record, notifications) { pushed.concat(notifications.pluck(:user_id, :school_id)) }
    originals = [ WebPushNotificationService, ExpoPushNotificationService ].to_h { |service| [ service, service.method(:admin_alert) ] }
    originals.each_key { |service| service.define_singleton_method(:admin_alert, &capture) }

    perform_enqueued_jobs(only: PushNotificationJob) do
      NotificationDeliveryService.admin_alert(request)
    end

    assert_equal [ [ owner.id, nil ] ], Notification.where(notifiable: request).pluck(:user_id, :school_id)
    assert_equal [ [ owner.id, nil ], [ owner.id, nil ] ], pushed
  ensure
    ENV["PLATFORM_OWNER_USER_ID"] = original_owner
    originals&.each { |service, original| service.define_singleton_method(:admin_alert, original) }
  end

  test "a report on a user alone has no school until content reports are school-owned" do
    w = @worlds.fetch(:actualize)
    report = ContentReport.create!(reporter: w[:student], reported_user: w[:instructor], reason: :other)
    assert_raises(SchoolContext::MissingContext) { AdminAlertJob.perform_now("ContentReport", report.id) }
    assert_empty Notification.where(notifiable: report)
  end

  test "message delivery recovery delivers each school's message in that school" do
    messages = @worlds.transform_values do |w|
      conversation = DirectConversation.find_or_create_for!(workspace: w[:workspace], users: [ w[:instructor], w[:student] ])
      conversation.messages.create!(author: w[:instructor], body: "Checking in", school_id: w[:school].id)
    end
    Message.where(id: messages.values.map(&:id)).update_all(delivery_tracking_requested: true,
      notifications_delivered_at: nil, notifications_delivery_started_at: nil, broadcasts_delivered_at: nil, broadcast_delivery_started_at: nil)
    Notification.where(notifiable: messages.values).delete_all

    MessageDeliveryRecoveryJob.perform_now

    messages.each do |key, message|
      w = @worlds.fetch(key)
      assert message.reload.notifications_delivered_at, key
      assert_equal [ [ w[:school].id, w[:student].id ] ],
        Notification.where(notifiable: message).pluck(:school_id, :user_id), key
    end
  end

  test "read receipt broadcasts render each school's messages without a request school" do
    @worlds.each do |key, w|
      conversation = DirectConversation.find_or_create_for!(workspace: w[:workspace], users: [ w[:instructor], w[:student] ])
      message = conversation.messages.create!(author: w[:instructor], body: "Read me", school_id: w[:school].id)
      broadcasts = []
      original = ActionCable.server.method(:broadcast)
      ActionCable.server.define_singleton_method(:broadcast) { |stream, payload| broadcasts << [ stream, payload ] }
      begin
        ReadReceiptBroadcastJob.perform_now(conversation, w[:student].id, nil, Time.current, nil, message.id)
      ensure
        ActionCable.server.define_singleton_method(:broadcast, original)
      end

      assert broadcasts.any?, key
      assert broadcasts.all? { |_stream, payload| payload.to_json.exclude?(@worlds.except(key).values.first[:student].email) }, key
    end
  end

  private

  def world(school)
    slug = school.slug
    admin = person("#{slug}-admin", :admin)
    instructor = person("#{slug}-instructor", :instructor)
    student = person("#{slug}-student", :student)
    { admin => :admin, instructor => :instructor, student => :student }.each do |user, role|
      school.school_memberships.create!(user: user, role: role, state: :active)
    end
    curriculum = Curriculum.create!(name: "#{school.name} jobs curriculum", school_id: school.id)
    cohort = Cohort.create!(curriculum: curriculum, school_id: school.id, name: "#{school.name} jobs cohort",
      start_date: Date.current, status: :active, stripe_price_id: "price_cohort_#{slug}")
    cohort.cohort_instructor_assignments.create!(user: instructor, school_id: school.id)
    enrollment = Enrollment.create!(user: student, cohort: cohort, school_id: school.id, curriculum_id: curriculum.id)
    workspace = Workspace.find_or_create_for_cohort!(cohort)
    { school: school, admin: admin, instructor: instructor, student: student, cohort: cohort, enrollment: enrollment, workspace: workspace }
  end

  def person(name, role)
    User.create!(clerk_id: "jobs-#{name}", email: "jobs-#{name}@example.test", first_name: name.tr("-", " ").titleize,
      last_name: "Person", role: role, community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
  end
end
