require "test_helper"
require "minitest/mock"
require_relative "../support/query_counter"

class DailyUnlockNotificationsTest < ActiveSupport::TestCase
  include QueryCounter

  setup do
    travel_to Time.utc(2026, 11, 17, 21, 5) # Nov 18 07:05 Guam, UTC Nov 17
    @env = ENV.to_h.slice("RESEND_API_KEY", "RESEND_FROM_EMAIL")
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG <notifications@example.test>"
    @send = Resend::Emails.method(:send)
    @sent = []
    sent = @sent
    Resend::Emails.define_singleton_method(:send) { |params, options: {}| sent << params; { id: "scheduled-test" } }
    @curriculum = Curriculum.create!(name: "Scheduled course")
    @mod = @curriculum.modules.create!(name: "Daily", position: 0, day_offset: 0, schedule_days: "daily")
    @cohort = Cohort.create!(curriculum: @curriculum, name: "Daily cohort", start_date: LearningCalendar.today, status: :active)
    @lesson = @mod.lessons.create!(title: "Today lesson", position: 0, release_day: 0)
    @enrollment = enroll("first")
  end

  teardown do
    Resend::Emails.define_singleton_method(:send, @send)
    %w[RESEND_API_KEY RESEND_FROM_EMAIL].each { |key| ENV[key] = @env[key] }
    travel_back
  end

  test "school-local midnight sends today's lesson exactly once on repeat" do
    assert_not_equal Date.current, LearningCalendar.today
    2.times { DailyUnlockNotifications.new.call }
    assert_equal 1, @sent.size
    assert_includes @sent.first[:html], "/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}"
  end

  test "a brand lookup failure leaves claims available for a retry" do
    original = SchoolBranding.method(:for_users)
    SchoolBranding.define_singleton_method(:for_users) { |_users| raise ActiveRecord::ConnectionNotEstablished }
    assert_no_difference("ScheduledNotificationAttempt.count") do
      assert_raises(ActiveRecord::ConnectionNotEstablished) { DailyUnlockNotifications.new.call }
    end
    assert_empty @sent

    SchoolBranding.define_singleton_method(:for_users, original)
    2.times { DailyUnlockNotifications.new.call }
    assert_equal @enrollment.user.email, @sent.sole.fetch(:to)
    assert_includes @sent.sole.fetch(:html), @lesson.title
  ensure
    SchoolBranding.define_singleton_method(:for_users, original)
  end

  test "an unsafe school sender releases only its own claims, allowing a retry" do
    CsgSchoolBootstrap.new(apply: true).run
    school = School.create!(name: "Synthetic", slug: "synthetic", time_zone: "UTC")
    outsider = enroll("synthetic")
    school.school_memberships.create!(user: outsider.user, role: "student", state: "active")
    metrics = {}

    assert_raises(DailyUnlockNotifications::DeliveryFailed) { DailyUnlockNotifications.new.call(metrics: metrics) }
    assert_equal [ 2, 1, 1, 1 ], metrics.values_at(:claimed, :sent, :failed, :released)
    assert_equal [ @enrollment.user.email ], @sent.map { |message| message.fetch(:to) }
    assert_equal 2, ScheduledNotificationAttempt.count
    assert_not ScheduledNotificationAttempt.exists?(key: DailyUnlockNotifications.digest_key(outsider.id, LearningCalendar.today))
    assert_not ScheduledNotificationAttempt.exists?(key: DailyUnlockNotifications.claim_key(outsider.id, @lesson.id))

    ENV["RESEND_FROM_EMAIL"] = "CSG <#{SchoolBranding::SCHOOL_FROM_MAILBOX}>"
    2.times { DailyUnlockNotifications.new.call }
    assert_equal [ @enrollment.user.email, outsider.user.email ], @sent.map { |message| message.fetch(:to) }
    assert_equal %("Synthetic via Hafa Class" <#{SchoolBranding::SCHOOL_FROM_MAILBOX}>), @sent.last.fetch(:from)
  end

  test "lesson-only overrides, personal required scope, pauses, expired access and self-paced rules" do
    @enrollment.module_assignments.destroy_all
    @enrollment.lesson_assignments.create!(lesson: @lesson, unlock_date_override: LearningCalendar.today)
    optional = @mod.lessons.create!(title: "Optional lesson", position: 1, release_day: 0)
    @enrollment.lesson_assignments.create!(lesson: optional, unlock_date_override: LearningCalendar.today)
    @cohort.update!(settings: { "features" => { "learning_plans" => true } })
    SchoolSetting.current.update!(features: { "learning_plans" => true })
    @enrollment.create_learning_plan!(title: "Personal", active: true,
      lesson_overrides: [ { "lesson_id" => optional.id, "required" => false, "reason" => "Not in plan" } ])
    paused = enroll("paused")
    paused.update!(status: :paused)
    expired = enroll("expired")
    expired.update_columns(access_expires_at: 1.second.ago)
    locked = enroll("locked")
    locked.lesson_assignments.create!(lesson: @lesson, unlocked: false)
    locked.lesson_assignments.create!(lesson: optional, unlocked: false)
    self_paced = Cohort.create!(curriculum: @curriculum, name: "Self-paced", start_date: LearningCalendar.today, course_delivery: "self_paced", status: :active)
    enroll("self_paced", cohort: self_paced)
    DailyUnlockNotifications.new.call
    assert_equal [ @enrollment.user.email ], @sent.map { |mail| mail[:to] }
    assert_includes @sent.first[:html], "Today lesson"
    assert_not_includes @sent.first[:html], "Optional lesson"
  end

  test "catch-up is capped at three school days and includes late releases on the next digest" do
    @cohort.update!(start_date: LearningCalendar.today - 3)
    recent = 3.times.map { |index| @mod.lessons.create!(title: "Recent #{index}", position: index + 1, release_day: index + 1) }
    metrics = {}
    DailyUnlockNotifications.new.call(last_date: LearningCalendar.today - 10, metrics: metrics)
    assert_equal 1, @sent.size
    recent.each { |lesson| assert_includes @sent.last[:html], lesson.title }
    assert_not_includes @sent.last[:html], @lesson.title
    assert_equal 3, metrics[:catch_up_days]
    late = @mod.lessons.create!(title: "Late yesterday", position: 5, release_day: 3)
    travel 1.day
    DailyUnlockNotifications.new.call(last_date: LearningCalendar.today - 1)
    assert_equal 2, @sent.size
    assert_includes @sent.last[:html], late.title
    assert_not_includes @sent.last[:html], recent.last.title
  end

  test "uncertain provider delivery retains claims across failure and next-day catch-up" do
    attempts = 0
    sent = @sent
    Resend::Emails.define_singleton_method(:send) do |params, options: {}|
      attempts += 1
      sent << params
      raise "connection lost after acceptance"
    end
    assert_raises(DailyUnlockNotifications::DeliveryFailed) { DailyUnlockNotifications.new.call }
    assert_equal 2, ScheduledNotificationAttempt.count
    DailyUnlockNotifications.new.call
    travel 1.day
    DailyUnlockNotifications.new.call(last_date: LearningCalendar.today - 2)
    assert_equal 1, attempts
  end

  test "provider claims survive a failed checkpoint" do
    task = ScheduledTick::TASKS.find { |entry| entry.name == "daily_unlocks" }
    original = ScheduledTaskRun.instance_method(:update!)
    ScheduledTaskRun.define_method(:update!) { |*| raise "checkpoint lost" }
    assert_not ScheduledTick.new(tasks: [ task ]).call
    assert_equal 1, @sent.size
    ScheduledTaskRun.define_method(:update!, original)
    assert ScheduledTick.new(tasks: [ task ]).call
    assert_equal 1, @sent.size
  ensure
    ScheduledTaskRun.define_method(:update!, original) if original
  end

  test "accepted daily unlock is counted as sent and its pending tracking catches up without resending" do
    school = School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "UTC")
    metrics = {}
    failed_writes = 0
    fail_tracking = ->(*) { failed_writes += 1; raise ActiveRecord::ConnectionNotEstablished }

    SchoolMailDelivery.stub(:record_acceptance, fail_tracking) do
      DailyUnlockNotifications.new.call(metrics: metrics)
    end
    assert_equal 2, failed_writes
    assert_equal [ 1, 0, 1 ], [ metrics[:sent], metrics[:failed], @sent.size ]
    assert_equal [ school.id, "scheduled-test" ], PendingSchoolMailAcceptance.sole.attributes.values_at("school_id", "provider_id")

    ResendMailEvent.create!(webhook_id: "daily-complaint", provider_id: "scheduled-test", kind: "email.complained", suppress: true,
      recipient_digest: SchoolMailDelivery.recipient_digest(@enrollment.user.email))
    assert_not SchoolMailDelivery.suppressed?(school.id, @enrollment.user.email)
    recovery = ScheduledTick::TASKS.find { |task| task.name == "school_mail_acceptance_recovery" }
    assert ScheduledTick.new(tasks: [ recovery ]).call
    assert SchoolMailDelivery.suppressed?(school.id, @enrollment.user.email)
    assert_equal 0, PendingSchoolMailAcceptance.count
    DailyUnlockNotifications.new.call
    assert_equal 1, @sent.size
  end

  test "queries stay flat as recipients grow apart from indexed mail tracking and the send budget per send" do
    School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "UTC")
    DailyUnlockNotifications.new.call
    ScheduledNotificationAttempt.delete_all
    @sent.clear
    small = capture_queries { DailyUnlockNotifications.new.call }
    9.times { |index| enroll("growth#{index}") }
    ScheduledNotificationAttempt.delete_all
    @sent.clear
    large = capture_queries { DailyUnlockNotifications.new.call }
    assert_equal 10, @sent.size
    mail_lookup = /FROM "school_mail_deliveries" .*LIMIT (?:1|\$\d+)\z/
    mail_write = /INSERT INTO "school_mail_deliveries"/
    # One round trip per send reads the hold and counts the school's email budget (SendBudget).
    send_budget = /INSERT INTO delivery_counters/
    size_without_mail_tracking = ->(queries) { queries.reject { |query| query.match?(mail_lookup) || query.match?(mail_write) || query.match?(send_budget) }.size }
    assert_equal 10, large.count { |query| query.include?("INNER JOIN resend_mail_events") }
    assert_equal 10, large.count { |query| query.match?(mail_write) }
    assert_equal 10, large.count { |query| query.match?(send_budget) }
    assert_equal size_without_mail_tracking.call(small), size_without_mail_tracking.call(large), "1 recipient: #{small.size}; 10 recipients: #{large.size}\n#{large.join("\n")}"
  end

  test "upcoming cohorts whose start date arrived use Learn's active scope" do
    @cohort.update_columns(status: Cohort.statuses.fetch("upcoming"))
    DailyUnlockNotifications.new.call
    assert_equal 1, @sent.size
  end

  private

  def enroll(name, cohort: @cohort)
    user = User.create!(clerk_id: "scheduled_#{name}", email: "scheduled-#{name}@example.test", role: :student)
    enrollment = Enrollment.create!(cohort: cohort, user: user)
    enrollment.module_assignments.create!(curriculum_module: @mod, unlocked: true)
    enrollment
  end
end

class DailyUnlockNotificationsTest
  test "digest waits until school 07:00 and records counts once that day" do
    task = ScheduledTick::TASKS.find { |entry| entry.name == "daily_unlocks" }
    assert ScheduledTick.new(now: Time.utc(2026, 11, 17, 20, 59), tasks: [ task ]).call
    assert_empty @sent
    assert ScheduledTick.new(now: Time.utc(2026, 11, 17, 21), tasks: [ task ]).call
    assert_equal 1, @sent.size
    result = ScheduledTaskRun.find_by!(name: "daily_unlocks").last_result
    assert_equal 1, result["claimed"]
    assert_equal 1, result["sent"]
    assert_equal 0, result["failed"]
    assert ScheduledTick.new(now: Time.utc(2026, 11, 18, 1), tasks: [ task ]).call
    assert_equal 1, @sent.size
  end

  test "supplied time governs upcoming cohort, expiry and school-day eligibility" do
    target = Time.current + 1.day
    @cohort.update_columns(status: Cohort.statuses.fetch("upcoming"), start_date: LearningCalendar.today(at: target))
    @enrollment.update_columns(access_expires_at: target + 1.hour)
    expired = enroll("target_expired")
    expired.update_columns(access_expires_at: target - 1.hour)
    DailyUnlockNotifications.new.call(now: target)
    assert_equal [ @enrollment.user.email ], @sent.map { |mail| mail[:to] }
  end

  test "optional lessons remain eligible without an active personal plan" do
    @lesson.update!(required: false)
    DailyUnlockNotifications.new.call
    assert_equal 1, @sent.size
    assert_includes @sent.first[:html], @lesson.title
  end

  [ 422, 429, 500, 503, 408, nil ].each do |status|
    test "HTTP #{status || 'timeout'} releases only definite rejection claims" do
      attempts = 0
      original = @send
      Resend::Emails.define_singleton_method(:send) do |*, **|
        attempts += 1
        raise(status ? Resend::Error::ERRORS.fetch(status, Resend::Error).new("provider failure", status) : Timeout::Error.new("uncertain timeout"))
      end
      metrics = {}
      assert_raises(DailyUnlockNotifications::DeliveryFailed) { DailyUnlockNotifications.new.call(metrics: metrics) }
      retryable = [ 422, 429 ].include?(status)
      assert_equal(retryable ? 0 : 2, ScheduledNotificationAttempt.count)
      assert_equal 1, metrics[:failed]
      Resend::Emails.define_singleton_method(:send) { |*, **| attempts += 1; { id: "success" } }
      DailyUnlockNotifications.new.call
      assert_equal(retryable ? 2 : 1, attempts)
    ensure
      Resend::Emails.define_singleton_method(:send, original) if original
    end
  end

  test "partial failure retries cannot send a second same-day digest after a late release" do
    other = enroll("partial_retry")
    accepted = []
    first = @enrollment.user.email
    Resend::Emails.define_singleton_method(:send) do |params, **|
      raise Resend::Error::RateLimitExceededError.new("reject", 429) unless params[:to] == first

      accepted << params
      { id: "accepted" }
    end
    assert_raises(DailyUnlockNotifications::DeliveryFailed) { DailyUnlockNotifications.new.call }
    late = @mod.lessons.create!(title: "Late release", position: 10, release_day: 0)
    Resend::Emails.define_singleton_method(:send) { |params, **| accepted << params; { id: "accepted" } }
    DailyUnlockNotifications.new.call
    assert_equal 1, accepted.count { |params| params[:to] == first }
    assert_equal 1, accepted.count { |params| params[:to] == other.user.email }
    travel 1.day
    DailyUnlockNotifications.new.call
    first_later = accepted.select { |params| params[:to] == first }.last
    assert_includes first_later[:html], late.title
    assert_equal 2, accepted.count { |params| params[:to] == first }
    assert_equal 1, accepted.count { |params| params[:to] == other.user.email }
  end

  test "dry preview reports only unclaimed recipients and lessons with no writes or sends" do
    SchoolSetting.delete_all
    assert_no_difference("SchoolSetting.count") { DailyUnlockNotifications.new.preview }
    preview = DailyUnlockNotifications.new.preview
    assert_equal 1, preview[:recipients]
    assert_equal 1, preview[:lessons]
    assert_empty @sent
    assert_equal 0, ScheduledNotificationAttempt.count
    DailyUnlockNotifications.new.call
    assert_equal 0, DailyUnlockNotifications.new.preview[:would_claim]
  end
end

class DailyUnlockNotificationsTest
  test "course-outline experience switch and system audit actors do not alter digests" do
    FeatureSwitchChange.insert_all!([ { actor_id: nil, cohort_id: @cohort.id, before: {}, after: { "student_experience_v2" => false }, created_at: Time.current, updated_at: Time.current } ])
    outputs = [ false, true ].map do |enabled|
      @cohort.update!(settings: { "features" => { "student_experience_v2" => enabled } })
      ScheduledNotificationAttempt.delete_all
      @sent.clear
      DailyUnlockNotifications.new.call
      assert_equal 1, @sent.size
      @sent.first.slice(:to, :subject, :html)
    end
    assert_equal outputs.first, outputs.last
    assert_nil FeatureSwitchChange.last.actor_id
  end

  test "groups multiple lessons and exercises unlocking on the same day into one digest" do
    second = @mod.lessons.create!(title: "Second same-day lesson", position: 1, release_day: 0)
    third = @mod.lessons.create!(title: "Third same-day lesson", position: 2, release_day: 0)
    [ @lesson, second, third ].each_with_index do |lesson, idx|
      lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Exercise #{idx}A", submission_type: :text_submission)
      lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Exercise #{idx}B", submission_type: :text_submission)
    end

    DailyUnlockNotifications.new.call
    assert_equal 1, @sent.size
    html = @sent.first[:html]
    assert_includes html, "3 new lessons unlocked!"
    [ @lesson, second, third ].each do |lesson|
      assert_includes html, lesson.title
      assert_includes html, "/lessons/#{lesson.id}?cohort_id=#{@cohort.id}"
    end
  end

  test "excludes dropped, completed, archived, and invite-pending students while sending to eligible active learners" do
    dropped = enroll("dropped")
    dropped.update!(status: :dropped)
    completed = enroll("completed")
    completed.update!(status: :completed)
    archived = enroll("archived")
    archived.user.update!(archived_at: 1.hour.ago)
    invited = enroll("invited")
    invited.user.update!(clerk_id: "pending_invite_123")

    DailyUnlockNotifications.new.call
    assert_equal [ @enrollment.user.email ], @sent.map { |mail| mail[:to] }
  end

  test "school timezone DST transitions honor local midnight and 7am send boundary without duplicate sends" do
    previous_zone = Rails.application.config.x.school.time_zone
    Rails.application.config.x.school.time_zone = "America/Chicago"
    task = ScheduledTick::TASKS.find { |entry| entry.name == "daily_unlocks" }

    # Spring-forward day in Chicago: 2026-03-08 (UTC-6 -> UTC-5 at 02:00 local).
    # 06:59 CDT = 11:59 UTC (not due yet); 07:00 CDT = 12:00 UTC (due!).
    @cohort.update!(start_date: Date.new(2026, 3, 8))
    assert ScheduledTick.new(now: Time.utc(2026, 3, 8, 11, 59), tasks: [ task ]).call
    assert_empty @sent
    assert ScheduledTick.new(now: Time.utc(2026, 3, 8, 12, 0), tasks: [ task ]).call
    assert_equal 1, @sent.size
    assert ScheduledTick.new(now: Time.utc(2026, 3, 8, 13, 0), tasks: [ task ]).call
    assert_equal 1, @sent.size

    # Fall-back day in Chicago: 2026-11-01 (UTC-5 -> UTC-6 at 02:00 local, 25-hour day).
    # 06:59 CST = 12:59 UTC (not due yet); 07:00 CST = 13:00 UTC (due once!).
    ScheduledTaskRun.delete_all
    ScheduledNotificationAttempt.delete_all
    @sent.clear
    @cohort.update!(start_date: Date.new(2026, 11, 1))
    assert ScheduledTick.new(now: Time.utc(2026, 11, 1, 12, 59), tasks: [ task ]).call
    assert_empty @sent
    assert ScheduledTick.new(now: Time.utc(2026, 11, 1, 13, 0), tasks: [ task ]).call
    assert_equal 1, @sent.size
    assert ScheduledTick.new(now: Time.utc(2026, 11, 1, 14, 0), tasks: [ task ]).call
    assert_equal 1, @sent.size
  ensure
    Rails.application.config.x.school.time_zone = previous_zone
  end

  test "safe deep links ignore unsafe FRONTEND_URL values and fall back to a trusted origin" do
    originals = ENV.to_h.slice("PUBLIC_FRONTEND_URL", "FRONTEND_URL")
    ENV["PUBLIC_FRONTEND_URL"] = "javascript:alert(1)"
    ENV["FRONTEND_URL"] = "//evil.example,https://learn.trusted.test"

    DailyUnlockNotifications.new.call
    assert_equal 1, @sent.size
    html = @sent.first[:html]
    assert_includes html, "https://learn.trusted.test/lessons/#{@lesson.id}?cohort_id=#{@cohort.id}"
    assert_includes html, "https://learn.trusted.test/materials?cohort_id=#{@cohort.id}"
    refute_includes html, "javascript:"
    refute_includes html, "evil.example"
  ensure
    %w[PUBLIC_FRONTEND_URL FRONTEND_URL].each { |key| ENV[key] = originals[key] }
  end

  test "refuses delivery before reserving claims when production has no safe public frontend origin" do
    originals = ENV.to_h.slice("RAILS_ENV", "RACK_ENV", "PUBLIC_FRONTEND_URL", "FRONTEND_URL", "ALLOWED_ORIGINS")
    ENV["RAILS_ENV"] = "production"
    ENV["PUBLIC_FRONTEND_URL"] = "http://localhost:5173"
    ENV["FRONTEND_URL"] = "http://localhost:5173"
    ENV["ALLOWED_ORIGINS"] = ""

    assert_not NotificationEmailService.configured?
    assert_no_difference("ScheduledNotificationAttempt.count") do
      assert_raises(NotificationEmailService::ConfigurationError) { DailyUnlockNotifications.new.call }
    end
    assert_empty @sent
  ensure
    %w[RAILS_ENV RACK_ENV PUBLIC_FRONTEND_URL FRONTEND_URL ALLOWED_ORIGINS].each { |key| ENV[key] = originals[key] }
  end
end
