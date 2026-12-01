require "test_helper"
require "stringio"

class CohortQuietWindowDeliveryTest < ActiveSupport::TestCase
  setup do
    @env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "RESEND_API_KEY", "RESEND_FROM_EMAIL")
    @send = Resend::Emails.method(:send)
    @mail = []
    mail = @mail
    Resend::Emails.define_singleton_method(:send) { |params, options: {}| mail << params; { id: "quiet-test" } }
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "Hafa Class <#{SchoolBranding::SCHOOL_FROM_MAILBOX}>"
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: Rails.application.config.x.school.time_zone)
    @chicago = School.create!(name: "Actualize", slug: "actualize", time_zone: "America/Chicago")
    @quiet, _, @lesson, @learner = course(@chicago, "Quiet cohort", quiet: true)
    _, _, @csg_lesson, _ = course(@csg, "CSG cohort")
    @log = StringIO.new
    @logger = ActiveSupport::Logger.new(@log)
  end

  teardown do
    %w[ACTIVE_SCHOOL_SLUGS RESEND_API_KEY RESEND_FROM_EMAIL].each { |key| ENV[key] = @env[key] }
    Resend::Emails.define_singleton_method(:send, @send)
  end

  test "daily digest releases on the first hourly tick before the next Chicago daily clock" do
    saturday = Time.utc(2027, 3, 13, 13)
    release = Time.utc(2027, 3, 14, 6)
    travel_to(saturday) do
      assert tick("daily_unlocks")
      assert_includes @mail.sole.fetch(:html), @csg_lesson.title
      csg_run = task_run("daily_unlocks", @csg).last_result
      assert_equal %w[catch_up_days claimed duration_ms failed name released sent status], csg_run.keys.sort
      assert_equal({ @quiet.id.to_s => "2027-03-11" }, task_run("daily_unlocks", @chicago).last_result.fetch("deferred_cohorts"))
    end
    travel_to(release - 1.minute - 1.second) { assert tick("daily_unlocks"); assert_equal 1, @mail.size }
    travel_to(release) do
      assert tick("daily_unlocks")
      assert_equal "2027-03-13", task_run("daily_unlocks", @chicago).last_school_date.iso8601
      assert_nil task_run("daily_unlocks", @chicago).last_result["deferred_cohorts"]
      assert_equal @learner.user.email, @mail.last.fetch(:to)
      assert_includes @mail.last.fetch(:html), @lesson.title
      assert tick("daily_unlocks")
    end
    travel_to(Time.utc(2027, 3, 14, 12)) { assert tick("daily_unlocks") }
    assert_equal 2, @mail.size
  end

  test "a failed last quiet tick preserves newly held digests for release before the next daily run" do
    original_key = ENV.delete("RESEND_API_KEY")
    travel_to(Time.utc(2027, 3, 14, 5)) do
      assert_not tick("daily_unlocks")
      result = task_run("daily_unlocks", @chicago).last_result
      assert_equal "error", result.fetch("status")
      assert_equal({ @quiet.id.to_s => "2027-03-11" }, result.fetch("deferred_cohorts"))
    end

    ENV["RESEND_API_KEY"] = original_key
    travel_to(Time.utc(2027, 3, 14, 6)) do
      assert tick("daily_unlocks")
      assert_equal 1, @mail.count { |mail| mail.fetch(:to) == @learner.user.email }
      state = task_run("daily_unlocks", @chicago)
      assert_nil state.last_school_date
      assert_nil state.last_result["deferred_cohorts"]
    end
  ensure
    ENV["RESEND_API_KEY"] = original_key
  end

  test "scheduled cohort announcement keeps its time while held and publishes once on release" do
    scheduled = Time.utc(2027, 11, 6, 16)
    release = Time.utc(2027, 11, 7, 5)
    author = member(@chicago, :admin)
    announcement = travel_to(scheduled - 1.hour) do
      Announcement.create!(author: author, title: "Scheduled update", body: "Class update", cohort: @quiet,
        audience: :cohort, status: :draft, school_id: @chicago.id, scheduled_for: scheduled, scheduled_by: author)
    end
    # A due draft created with a future schedule is delivered by the same tick as a draft held for quiet time.
    travel_to(scheduled) do
      assert tick("scheduled_updates")
      assert announcement.reload.scheduled?
      assert_equal scheduled, announcement.scheduled_for
    end
    travel_to(release) do
      assert tick("scheduled_updates")
      assert announcement.reload.published?
      assert tick("scheduled_updates")
    end
    assert_equal 1, Notification.where(notifiable: announcement, user_id: @learner.user_id).count
  end

  test "a nudge due inside the window is reconsidered afterward and claims only once" do
    @quiet.update!(settings: @quiet.settings.merge("features" => { "learner_nudges" => true }))
    SchoolSetting.create!(school_id: @chicago.id, review_response_time: "One class day", features: { "learner_nudges" => true })
    @learner.update_columns(access_expires_at: Time.utc(2027, 3, 17, 13))
    travel_to(Time.utc(2027, 3, 13, 16)) do
      assert tick("learner_nudges")
      assert_empty @learner.learner_nudges
    end
    travel_to(Time.utc(2027, 3, 14, 13)) do
      assert tick("learner_nudges")
      assert tick("learner_nudges")
      assert_equal "access_ending", @learner.learner_nudges.sole.kind
      assert_equal 1, @mail.size
    end
    travel_to(Time.utc(2027, 3, 14, 14)) { assert tick("learner_nudges") }
    assert_equal 1, @mail.size
  end

  test "a pending nudge push can recover after a window longer than the push expiry limit" do
    @quiet.update!(settings: @quiet.settings.merge("features" => { "learner_nudges" => true }))
    SchoolSetting.create!(school_id: @chicago.id, review_response_time: "One class day", features: { "learner_nudges" => true })
    @learner.update_columns(access_expires_at: Time.utc(2027, 3, 21, 13))
    web = WebPushNotificationService.method(:system_notice)
    expo = ExpoPushNotificationService.method(:system_notice)
    pushes = []
    WebPushNotificationService.define_singleton_method(:system_notice) { |_record, scope| pushes << [ :web, scope.map(&:id) ] }
    ExpoPushNotificationService.define_singleton_method(:system_notice) { |_record, scope| pushes << [ :expo, scope.map(&:id) ] }

    travel_to(Time.utc(2027, 3, 12, 17)) { assert tick("learner_nudges") }
    nudge = @learner.learner_nudges.sole
    notice_id = nudge.notifications.sole.id
    nudge.update_columns(push_settled_at: nil, web_push_attempted_notification_ids: [], expo_push_attempted_notification_ids: [])
    pushes.clear
    travel_to(Time.utc(2027, 3, 13, 16)) do
      PushNotificationJob.perform_now("LearnerNudge", nudge.id, [ notice_id ])
      assert_empty pushes
      assert_nil nudge.reload.push_settled_at
    end
    travel_to(Time.utc(2027, 3, 14, 13)) do
      assert tick("learner_nudges")
      assert tick("learner_nudges")
      assert_equal [ [ :web, [ notice_id ] ], [ :expo, [ notice_id ] ] ], pushes
    end
  ensure
    WebPushNotificationService.define_singleton_method(:system_notice, web) if web
    ExpoPushNotificationService.define_singleton_method(:system_notice, expo) if expo
  end

  test "a deadline threshold that would arrive inside quiet time advances to the preceding eligible tick" do
    deadline = Time.utc(2027, 3, 14, 4)
    service = LearnerNudges.new
    assert_nil service.send(:before, "milestone", deadline, Time.utc(2027, 3, 12, 16), @quiet)
    assert_equal "24h", service.send(:before, "milestone", deadline, Time.utc(2027, 3, 12, 17), @quiet)
  end

  test "a nightly block and an adjacent cohort window advance the deadline together" do
    window = { "days" => [ 6 ], "start_time" => "08:00", "end_time" => "23:59", "ends_next_day" => false }
    @quiet.update!(settings: { "quiet_window" => window })
    # Saturday 23:30 deadline, Friday 23:30 threshold and Friday 20:00 last eligible tick.
    deadline = Time.utc(2027, 3, 14, 5, 30)
    last_tick = Time.utc(2027, 3, 13, 2)
    service = LearnerNudges.new(school_id: @chicago.id)
    assert_nil service.send(:before, "milestone", deadline, last_tick - 1.hour, @quiet)
    assert_equal "24h", service.send(:before, "milestone", deadline, last_tick, @quiet)

    @quiet.update!(settings: { "quiet_window" => window.merge("days" => [ 0 ]) })
    assert_nil service.send(:before, "milestone", deadline, last_tick, @quiet), "nightly hours alone do not advance the threshold"
  end

  test "malformed settings leave Chicago unlocks, nudges and scheduled update preview available" do
    healthy, _, _, other_learner = course(@chicago, "Other cohort")
    features = { "features" => { "learner_nudges" => true } }
    @quiet.update_columns(settings: features.merge("quiet_window" => { "days" => [ "Friday" ] }))
    healthy.update!(settings: features)
    SchoolSetting.create!(school_id: @chicago.id, review_response_time: "One class day", features: features.fetch("features"))
    [ @learner, other_learner ].each { |enrollment| enrollment.update_columns(access_expires_at: Time.utc(2027, 3, 21, 13)) }
    scheduled = Time.utc(2027, 3, 13, 15)
    author = member(@chicago, :admin)
    travel_to(scheduled - 1.hour) do
      [ @quiet, healthy ].each do |cohort|
        Announcement.create!(author: author, title: "Scheduled update", body: "Cohort news", cohort: cohort,
          audience: :cohort, status: :draft, school_id: @chicago.id, scheduled_for: scheduled, scheduled_by: author)
      end
    end

    travel_to(scheduled) do
      assert tick("daily_unlocks")
      assert_equal [ @learner.user.email, other_learner.user.email ].sort, @mail.map { |mail| mail.fetch(:to) }.sort
      assert_equal 2, ScheduledAnnouncementPublisher.preview(scheduled).fetch(:would_publish)
      assert tick("learner_nudges")
      assert_equal "access_ending", @learner.learner_nudges.sole.kind
      assert_equal "access_ending", other_learner.learner_nudges.sole.kind
    end
  end

  test "an invalid persisted school zone logs the cohort and fails open for the window" do
    @chicago.update_columns(time_zone: "Unknown/ClassZone")
    original_logger = Rails.logger
    Rails.logger = @logger
    assert_nil @quiet.quiet_window
    assert_includes @log.string, "cohort_id=#{@quiet.id} invalid_window=TZInfo::InvalidTimezoneIdentifier"
  ensure
    Rails.logger = original_logger
  end

  private

  def course(school, name, quiet: false)
    settings = quiet ? { "quiet_window" => CohortQuietWindow::DEFAULT } : {}
    curriculum = Curriculum.create!(name: name, school_id: school.id)
    mod = curriculum.modules.create!(name: "#{name} module", position: 0, day_offset: 0, schedule_days: "daily", school_id: school.id)
    cohort = Cohort.create!(name: name, school_id: school.id, curriculum: curriculum, start_date: Date.new(2027, 3, 10), status: :active, settings: settings)
    lesson = mod.lessons.create!(title: "#{name} lesson", position: 0, release_day: 3, school_id: school.id, curriculum_id: curriculum.id)
    user = member(school, :student)
    enrollment = cohort.enrollments.create!(user: user)
    enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
    [ cohort, mod, lesson, enrollment ]
  end

  def member(school, role)
    key = SecureRandom.hex(6)
    user = User.create!(email: "#{key}@example.test", clerk_id: "user_#{key}", role: role)
    school.school_memberships.find_or_create_by!(user: user) { |membership| membership.assign_attributes(role: role, state: :active) }
    user
  end

  def tick(name)
    task = ScheduledTick::TASKS.find { |entry| entry.name == name }
    ScheduledTick.new(now: Time.current, tasks: [ task ], logger: @logger).call
  end

  def task_run(name, school)
    ScheduledTaskRun.find_by!(name: ScheduledTaskRun.task_key(name, school_id: school.id))
  end
end
