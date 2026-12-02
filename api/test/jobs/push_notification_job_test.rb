require "test_helper"

class PushNotificationJobTest < ActiveJob::TestCase
  test "queued intervention push skips an owner who loses cohort access" do
    curriculum = Curriculum.create!(name: "Private intervention push")
    cohort = Cohort.create!(curriculum: curriculum, name: "Private intervention push", start_date: Date.current, status: :active)
    owner = User.create!(clerk_id: "private_push_owner", email: "private-push-owner@example.com", role: :instructor)
    student = User.create!(clerk_id: "private_push_student", email: "private-push-student@example.com", role: :student)
    cohort.cohort_instructor_assignments.create!(user: owner)
    enrollment = Enrollment.create!(user: student, cohort: cohort)
    intervention = Intervention.create!(enrollment: enrollment, owner: owner, created_by: owner, trigger_type: :manual, next_follow_up_at: 1.day.from_now)
    notification = owner.notifications.create!(notifiable: intervention, notification_type: :intervention, title: "Private follow-up", path: "/admin/interventions/#{intervention.id}")
    cohort.cohort_instructor_assignments.destroy_all
    deliveries = []
    original_web_delivery = WebPushNotificationService.method(:intervention_changed)
    original_expo_delivery = ExpoPushNotificationService.method(:intervention_changed)
    WebPushNotificationService.define_singleton_method(:intervention_changed) { |*| deliveries << :web }
    ExpoPushNotificationService.define_singleton_method(:intervention_changed) { |*| deliveries << :expo }

    PushNotificationJob.perform_now("Intervention", intervention.id, [ notification.id ])

    assert_empty deliveries
  ensure
    WebPushNotificationService.define_singleton_method(:intervention_changed, original_web_delivery) if original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:intervention_changed, original_expo_delivery) if original_expo_delivery
  end

  test "queued intervention push delivers only to the current valid owner" do
    curriculum = Curriculum.create!(name: "Owner filter")
    cohort = Cohort.create!(curriculum: curriculum, name: "Owner filter", start_date: Date.current, status: :active)
    owner = User.create!(clerk_id: "push_filter_owner", email: "push-filter-owner@example.com", role: :admin)
    former_owner = User.create!(clerk_id: "push_filter_former", email: "push-filter-former@example.com", role: :admin)
    student = User.create!(clerk_id: "push_filter_student", email: "push-filter-student@example.com", role: :student)
    enrollment = Enrollment.create!(user: student, cohort: cohort)
    intervention = Intervention.create!(enrollment: enrollment, owner: owner, created_by: owner, trigger_type: :manual, next_follow_up_at: 1.day.from_now)
    notifications = [ owner, former_owner ].map do |recipient|
      recipient.notifications.create!(notifiable: intervention, notification_type: :intervention, title: "Private follow-up", path: "/admin/interventions/#{intervention.id}")
    end
    deliveries = { web: [], expo: [] }
    original_web_delivery = WebPushNotificationService.method(:intervention_changed)
    original_expo_delivery = ExpoPushNotificationService.method(:intervention_changed)
    WebPushNotificationService.define_singleton_method(:intervention_changed) { |_, items| deliveries[:web] << items.pluck(:id) }
    ExpoPushNotificationService.define_singleton_method(:intervention_changed) { |_, items| deliveries[:expo] << items.pluck(:id) }

    PushNotificationJob.perform_now("Intervention", intervention.id, notifications.map(&:id))

    assert_equal [ [ notifications.first.id ] ], deliveries[:web]
    assert_equal [ [ notifications.first.id ] ], deliveries[:expo]
  ensure
    WebPushNotificationService.define_singleton_method(:intervention_changed, original_web_delivery) if original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:intervention_changed, original_expo_delivery) if original_expo_delivery
  end

  test "Expo delivery still runs when web push raises unexpectedly" do
    user = User.create!(clerk_id: "push_job_author", email: "push-job-author@example.com", role: :admin)
    announcement = Announcement.create!(title: "Delivery isolation", body: "Test", author: user, audience: :global, status: :published)
    notification = user.notifications.create!(notifiable: announcement, notification_type: :announcement, title: "Update", body: "Test", path: "/updates")
    expo_deliveries = []
    original_web_delivery = WebPushNotificationService.method(:announcement_published)
    original_expo_delivery = ExpoPushNotificationService.method(:announcement_published)
    WebPushNotificationService.define_singleton_method(:announcement_published) { |*, **| raise "web push unavailable" }
    ExpoPushNotificationService.define_singleton_method(:announcement_published) { |notifiable, notifications| expo_deliveries << [ notifiable, notifications.pluck(:id) ] }

    assert_nothing_raised do
      PushNotificationJob.perform_now("Announcement", announcement.id, [ notification.id ])
    end
    assert_equal [ [ announcement, [ notification.id ] ] ], expo_deliveries
  ensure
    WebPushNotificationService.define_singleton_method(:announcement_published, original_web_delivery) if defined?(original_web_delivery) && original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:announcement_published, original_expo_delivery) if defined?(original_expo_delivery) && original_expo_delivery
  end

  test "web push delivery still runs when Expo raises unexpectedly" do
    user = User.create!(clerk_id: "push_job_message_author", email: "push-job-message-author@example.com", role: :admin)
    curriculum = Curriculum.create!(name: "Push Job Curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Push Job Cohort", start_date: Date.current, status: :active)
    message = Message.create!(channel: cohort.channels.find_by!(name: "Class Chat"), author: user, body: "Hello")
    notification = user.notifications.create!(notifiable: message, notification_type: :message, title: "Message", body: "Hello", path: "/messages/#{message.id}")
    web_deliveries = []
    original_web_delivery = WebPushNotificationService.method(:message_created)
    original_expo_delivery = ExpoPushNotificationService.method(:message_created)
    WebPushNotificationService.define_singleton_method(:message_created) { |notifiable, notifications| web_deliveries << [ notifiable, notifications.pluck(:id) ] }
    expo_attempts = 0
    errors = []
    log_error_was_owned = Rails.logger.singleton_methods(false).include?(:error)
    original_log_error = Rails.logger.method(:error)
    Rails.logger.define_singleton_method(:error) do |entry = nil, *arguments, &block|
      entry = block.call if entry.nil? && block
      errors << entry.to_s
      original_log_error.call(entry, *arguments)
    end
    ExpoPushNotificationService.define_singleton_method(:message_created) do |*, **|
      expo_attempts += 1
      raise "Expo unavailable"
    end

    assert_nothing_raised do
      2.times { PushNotificationJob.perform_now("Message", message.id, [ notification.id ]) }
    end
    assert_equal [ [ message, [ notification.id ] ] ], web_deliveries
    assert_equal 1, expo_attempts, "a provider exception may follow partial external delivery and must not be retried blindly"
    provider_errors = errors.select { |entry| entry.include?("provider=ExpoPushNotificationService") }
    assert_equal 1, provider_errors.size
    assert_includes provider_errors.first, "notification_ids=#{notification.id}"
  ensure
    if defined?(original_log_error) && original_log_error
      if defined?(log_error_was_owned) && log_error_was_owned
        Rails.logger.define_singleton_method(:error, original_log_error)
      elsif Rails.logger.singleton_methods(false).include?(:error)
        Rails.logger.singleton_class.send(:remove_method, :error)
      end
    end
    WebPushNotificationService.define_singleton_method(:message_created, original_web_delivery) if defined?(original_web_delivery) && original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:message_created, original_expo_delivery) if defined?(original_expo_delivery) && original_expo_delivery
  end

  test "message push skips a recipient who blocks before the queued job runs" do
    author = User.create!(clerk_id: "push_block_author", email: "push-block-author@example.com", role: :student)
    recipient = User.create!(clerk_id: "push_block_recipient", email: "push-block-recipient@example.com", role: :student)
    curriculum = Curriculum.create!(name: "Push block curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Push block cohort", start_date: Date.current, status: :active)
    [ author, recipient ].each { |user| Enrollment.create!(user: user, cohort: cohort, status: :active) }
    message = Message.create!(channel: cohort.channels.find_by!(name: "Class Chat"), author: author, body: "Must not push")
    notification = recipient.notifications.create!(actor: author, notifiable: message, notification_type: :message, title: "Message", body: message.body, path: "/messages")
    UserBlock.create!(blocker: recipient, blocked_user: author)
    deliveries = []
    original_web_delivery = WebPushNotificationService.method(:message_created)
    original_expo_delivery = ExpoPushNotificationService.method(:message_created)
    WebPushNotificationService.define_singleton_method(:message_created) { |_message, notifications| deliveries << notifications.pluck(:id) }
    ExpoPushNotificationService.define_singleton_method(:message_created) { |_message, notifications| deliveries << notifications.pluck(:id) }

    PushNotificationJob.perform_now("Message", message.id, [ notification.id ])

    assert_empty deliveries
    assert Notification.exists?(notification.id)
  ensure
    WebPushNotificationService.define_singleton_method(:message_created, original_web_delivery) if defined?(original_web_delivery) && original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:message_created, original_expo_delivery) if defined?(original_expo_delivery) && original_expo_delivery
  end

  test "message push stops when the message is deleted before the queued job runs" do
    author = User.create!(clerk_id: "push_deleted_author", email: "push-deleted-author@example.com", role: :student)
    recipient = User.create!(clerk_id: "push_deleted_recipient", email: "push-deleted-recipient@example.com", role: :student)
    curriculum = Curriculum.create!(name: "Deleted push curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Deleted push cohort", start_date: Date.current, status: :active)
    [ author, recipient ].each { |user| Enrollment.create!(user: user, cohort: cohort, status: :active) }
    message = Message.create!(channel: cohort.channels.find_by!(name: "Class Chat"), author: author, body: "Do not notify", deleted_at: Time.current)
    notification = recipient.notifications.create!(actor: author, notifiable: message, notification_type: :message, title: "Message", body: message.body, path: "/messages")
    deliveries = []
    original_web_delivery = WebPushNotificationService.method(:message_created)
    original_expo_delivery = ExpoPushNotificationService.method(:message_created)
    WebPushNotificationService.define_singleton_method(:message_created) { |*| deliveries << :web }
    ExpoPushNotificationService.define_singleton_method(:message_created) { |*| deliveries << :expo }

    PushNotificationJob.perform_now("Message", message.id, [ notification.id ])

    assert_empty deliveries
    assert_empty message.reload.web_push_attempted_notification_ids
    assert_empty message.expo_push_attempted_notification_ids
  ensure
    WebPushNotificationService.define_singleton_method(:message_created, original_web_delivery) if defined?(original_web_delivery) && original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:message_created, original_expo_delivery) if defined?(original_expo_delivery) && original_expo_delivery
  end

  test "message push stops when deletion commits before the provider claim" do
    author = User.create!(clerk_id: "push_deleted_claim_author", email: "push-deleted-claim-author@example.com", role: :student)
    recipient = User.create!(clerk_id: "push_deleted_claim_recipient", email: "push-deleted-claim-recipient@example.com", role: :student)
    curriculum = Curriculum.create!(name: "Deleted claim push curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Deleted claim push cohort", start_date: Date.current, status: :active)
    [ author, recipient ].each { |user| Enrollment.create!(user: user, cohort: cohort, status: :active) }
    message = Message.create!(channel: cohort.channels.find_by!(name: "Class Chat"), author: author, body: "Do not claim")
    stale_message = Message.find(message.id)
    notification = recipient.notifications.create!(actor: author, notifiable: message, notification_type: :message, title: "Message", body: message.body, path: "/messages")
    deliveries = []
    original_web_delivery = WebPushNotificationService.method(:message_created)
    WebPushNotificationService.define_singleton_method(:message_created) { |*| deliveries << :web }
    message.update!(deleted_at: Time.current)

    PushNotificationJob.new.send(
      :deliver_message_push,
      WebPushNotificationService,
      :web_push_attempted_notification_ids,
      stale_message,
      Notification.where(id: notification.id)
    )

    assert_empty deliveries
    assert_empty message.reload.web_push_attempted_notification_ids
  ensure
    WebPushNotificationService.define_singleton_method(:message_created, original_web_delivery) if defined?(original_web_delivery) && original_web_delivery
  end

  test "repeated message jobs forward each notification only once per provider" do
    author = User.create!(clerk_id: "push_dedupe_author", email: "push-dedupe-author@example.com", role: :student)
    recipient = User.create!(clerk_id: "push_dedupe_recipient", email: "push-dedupe-recipient@example.com", role: :student)
    curriculum = Curriculum.create!(name: "Push dedupe curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Push dedupe cohort", start_date: Date.current, status: :active)
    [ author, recipient ].each { |user| Enrollment.create!(user: user, cohort: cohort, status: :active) }
    message = Message.create!(channel: cohort.channels.find_by!(name: "Class Chat"), author: author, body: "Deliver push once")
    notification = recipient.notifications.create!(actor: author, notifiable: message, notification_type: :message, title: "Message", body: message.body, path: "/messages")
    web_deliveries = []
    expo_deliveries = []
    original_web_delivery = WebPushNotificationService.method(:message_created)
    original_expo_delivery = ExpoPushNotificationService.method(:message_created)
    WebPushNotificationService.define_singleton_method(:message_created) { |_message, notifications| web_deliveries.concat(notifications.pluck(:id)) }
    ExpoPushNotificationService.define_singleton_method(:message_created) { |_message, notifications| expo_deliveries.concat(notifications.pluck(:id)) }

    2.times { PushNotificationJob.perform_now("Message", message.id, [ notification.id ]) }

    assert_equal [ notification.id ], web_deliveries
    assert_equal [ notification.id ], expo_deliveries
    assert_equal [ notification.id ], message.reload.web_push_attempted_notification_ids
    assert_equal [ notification.id ], message.expo_push_attempted_notification_ids
  ensure
    WebPushNotificationService.define_singleton_method(:message_created, original_web_delivery) if defined?(original_web_delivery) && original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:message_created, original_expo_delivery) if defined?(original_expo_delivery) && original_expo_delivery
  end

  test "submission events fan out to isolated web and Expo delivery" do
    student = User.create!(clerk_id: "push_job_submission_student", email: "push-job-submission-student@example.com", role: :student)
    staff = User.create!(clerk_id: "push_job_submission_staff", email: "push-job-submission-staff@example.com", role: :instructor)
    curriculum = Curriculum.create!(name: "Push submission curriculum")
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Push module", position: 0, day_offset: 0, schedule_days: "weekdays")
    lesson = Lesson.create!(curriculum_module: mod, title: "Push lesson", position: 0, release_day: 0)
    block = ContentBlock.create!(lesson: lesson, block_type: :exercise, position: 0, title: "Push exercise")
    submission = Submission.create!(user: student, content_block: block, text: "Ready")
    notification = staff.notifications.create!(notifiable: submission, notification_type: :submission, title: "New submission", body: "Ready", path: "/admin/grading")
    web_deliveries = []
    expo_deliveries = []
    original_web_delivery = WebPushNotificationService.method(:submission_changed)
    original_expo_delivery = ExpoPushNotificationService.method(:submission_changed)
    WebPushNotificationService.define_singleton_method(:submission_changed) { |item, notifications| web_deliveries << [ item, notifications.pluck(:id) ] }
    ExpoPushNotificationService.define_singleton_method(:submission_changed) { |item, notifications| expo_deliveries << [ item, notifications.pluck(:id) ] }

    PushNotificationJob.perform_now("Submission", submission.id, [ notification.id ])

    assert_equal [ [ submission, [ notification.id ] ] ], web_deliveries
    assert_equal [ [ submission, [ notification.id ] ] ], expo_deliveries
  ensure
    WebPushNotificationService.define_singleton_method(:submission_changed, original_web_delivery) if defined?(original_web_delivery) && original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:submission_changed, original_expo_delivery) if defined?(original_expo_delivery) && original_expo_delivery
  end

  test "help request events fan out to web and Expo delivery" do
    student = User.create!(clerk_id: "push_job_help_student", email: "push-job-help-student@example.com", role: :student)
    staff = User.create!(clerk_id: "push_job_help_staff", email: "push-job-help-staff@example.com", role: :instructor)
    curriculum = Curriculum.create!(name: "Push help curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Push help cohort", start_date: Date.current, status: :active)
    Enrollment.create!(user: student, cohort: cohort, status: :active)
    help_request = HelpRequest.create!(student: student, cohort: cohort, context_type: :lesson, context_source: :primary, context_id: 1, context_label: "Routes", context_path: "/lessons/1", category: :concept, urgency: :normal, message: "How do these pieces connect?")
    notification = staff.notifications.create!(notifiable: help_request, notification_type: :help_request, title: "Student asked for help", body: "Routes", path: "/admin/support")
    web_deliveries = []
    expo_deliveries = []
    original_web_delivery = WebPushNotificationService.method(:help_request_changed)
    original_expo_delivery = ExpoPushNotificationService.method(:help_request_changed)
    WebPushNotificationService.define_singleton_method(:help_request_changed) { |item, notifications| web_deliveries << [ item, notifications.pluck(:id) ] }
    ExpoPushNotificationService.define_singleton_method(:help_request_changed) { |item, notifications| expo_deliveries << [ item, notifications.pluck(:id) ] }

    PushNotificationJob.perform_now("HelpRequest", help_request.id, [ notification.id ])

    assert_equal [ [ help_request, [ notification.id ] ] ], web_deliveries
    assert_equal [ [ help_request, [ notification.id ] ] ], expo_deliveries
  ensure
    WebPushNotificationService.define_singleton_method(:help_request_changed, original_web_delivery) if defined?(original_web_delivery) && original_web_delivery
    ExpoPushNotificationService.define_singleton_method(:help_request_changed, original_expo_delivery) if defined?(original_expo_delivery) && original_expo_delivery
  end
  test "push providers use the recipient's staff role in the notification school" do
    previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    learner = User.create!(clerk_id: "school_push_learner", email: "school-push-learner@example.test")
    staff = User.create!(clerk_id: "school_push_instructor", email: "school-push-instructor@example.test", role: :student)
    school.school_memberships.create!(user: learner, role: :student, state: :active)
    school.school_memberships.create!(user: staff, role: :instructor, state: :active)
    curriculum = Curriculum.create!(name: "School push curriculum", school_id: school.id)
    cohort = Cohort.create!(curriculum: curriculum, school_id: school.id, name: "School push cohort", start_date: Date.current, status: :active)
    cohort.enrollments.create!(user: learner, school_id: school.id, curriculum_id: curriculum.id)
    request = HelpRequest.create!(student: learner, cohort: cohort, context_type: :lesson, context_source: :primary,
      context_id: 1, context_label: "Routes", context_path: "/lessons/1", category: :concept, urgency: :normal, message: "How do these pieces connect?")
    notification = staff.notifications.create!(school_id: school.id, notifiable: request, notification_type: :help_request,
      title: "Student asked for help", body: "Routes", path: "/admin/support")
    observer = User.create!(clerk_id: "school_push_observer", email: "school-push-observer@example.test")
    school.school_memberships.create!(user: observer, role: :observer, state: :active)
    observer_notification = observer.notifications.create!(school_id: school.id, notifiable: request, notification_type: :help_request,
      title: "Queued before role change", path: "/admin/support")
    web_payloads = []
    expo_payloads = []
    web = WebPushNotificationService.new
    expo = ExpoPushNotificationService.new
    web.define_singleton_method(:deliver_to_user) { |user_id, payload| web_payloads << [ user_id, JSON.parse(payload) ] }
    expo.define_singleton_method(:deliver_notifications) do |notifications, &build|
      notifications.each { |notice| expo_payloads << [ notice.user_id, build.call(notice) ] }
    end
    original_web_new = WebPushNotificationService.method(:new)
    original_web_configured = WebPushNotificationService.method(:configured?)
    original_expo_new = ExpoPushNotificationService.method(:new)
    WebPushNotificationService.define_singleton_method(:new) { web }
    WebPushNotificationService.define_singleton_method(:configured?) { true }
    ExpoPushNotificationService.define_singleton_method(:new) { expo }

    SchoolContext::Request.set(context: SchoolContext.resolve(user: learner, selector: "csg")) do
      PushNotificationJob.perform_now("HelpRequest", request.id, [ notification.id, observer_notification.id ])
    end

    assert_equal [ [ staff.id, NotificationDeliveryService.staff_help_request_path(request) ] ],
      web_payloads.map { |user_id, payload| [ user_id, payload.fetch("destination_path") ] }
    assert_equal [ [ staff.id, "/staff/support/#{request.id}" ] ],
      expo_payloads.map { |user_id, payload| [ user_id, payload.dig(:data, :destination_path) ] }
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
    WebPushNotificationService.define_singleton_method(:new, original_web_new) if original_web_new
    WebPushNotificationService.define_singleton_method(:configured?, original_web_configured) if original_web_configured
    ExpoPushNotificationService.define_singleton_method(:new, original_expo_new) if original_expo_new
  end

  test "flag-off enrollment pushes preserve legacy recipients and exclude observer-only accounts" do
    previous_slugs = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    curriculum = Curriculum.create!(name: "Enrollment pushes")
    cohort = Cohort.create!(curriculum: curriculum, name: "Enrollment cohort", start_date: Date.current, status: :active)
    student = User.create!(clerk_id: "enrollment_push", email: "enrollment-push@example.com", role: :student)
    enrollment = Enrollment.create!(user: student, cohort: cohort)
    notification = student.notifications.create!(notifiable: enrollment, notification_type: :system, title: "Enrolled", path: "/cohorts/#{cohort.id}")
    csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "UTC")
    school = School.create!(slug: "push-observer-school", name: "Observer school", time_zone: "UTC")
    observer = User.create!(clerk_id: "push_observer", email: "push-observer@example.test")
    dual_member = User.create!(clerk_id: "push_dual", email: "push-dual@example.test")
    csg.school_memberships.create!(user: dual_member, role: :student, state: :active)
    ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
    [ observer, dual_member ].each do |user|
      school.school_memberships.create!(user: user, role: :observer, state: :active)
    end
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    observer_notification, dual_notification = [ observer, dual_member ].map do |user|
      user.notifications.create!(notifiable: enrollment, notification_type: :system, title: "Enrolled", path: notification.path)
    end
    deliveries = []
    web = WebPushNotificationService.method(:system_notice)
    expo = ExpoPushNotificationService.method(:system_notice)
    # The recipient query has no order, so compare the ids as sets.
    WebPushNotificationService.define_singleton_method(:system_notice) { |record, rows| deliveries << [ :web, record.id, rows.pluck(:id).sort ] }
    ExpoPushNotificationService.define_singleton_method(:system_notice) { |record, rows| deliveries << [ :expo, record.id, rows.pluck(:id).sort ] }
    assert_empty student.school_memberships
    PushNotificationJob.perform_now("Enrollment", enrollment.id, [ notification.id, observer_notification.id, dual_notification.id ])
    legacy_ids = [ notification.id, dual_notification.id ].sort
    assert_equal [ [ :web, enrollment.id, legacy_ids ], [ :expo, enrollment.id, legacy_ids ] ], deliveries
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
    WebPushNotificationService.define_singleton_method(:system_notice, web) if web
    ExpoPushNotificationService.define_singleton_method(:system_notice, expo) if expo
  end
end
