require "test_helper"
require_relative "../support/non_transactional_test_cleanup"
require_relative "../support/lock_wait_helpers"
require "timeout"

class LearningSkipDatesConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include LockWaitHelpers

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @slug = "skiprace#{SecureRandom.hex(3)}"
    ENV["ACTIVE_SCHOOL_SLUGS"] = @slug

    @created_csg = School.csg.nil?
    School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "America/Chicago") if @created_csg

    @school = School.create!(slug: @slug, name: "Skip Race #{@slug}", time_zone: "America/Chicago")
    @admin = User.create!(clerk_id: "sr_admin_#{@slug}", email: "sr-admin-#{@slug}@example.invalid", role: :admin)
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    SchoolSetting.create!(school_id: @school.id, features: { "learning_skip_dates" => true })

    # Pick a future Monday relative to today in school time so preview cutoff matches Time.current across threads.
    school_today = LearningCalendar.today(school_id: @school.id)
    days_until_monday = ((1 - school_today.wday) % 7) + 14
    @future_monday = school_today + days_until_monday

    @curriculum = Curriculum.create!(name: "Shared Core #{@slug}", school_id: @school.id)
    @mod = CurriculumModule.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Foundations",
      position: 0, day_offset: 0, schedule_days: "weekdays"
    )
    @lesson1 = Lesson.create!(
      curriculum_module: @mod, school_id: @school.id, curriculum_id: @curriculum.id,
      title: "Intro", position: 0, release_day: 0, published: true
    )
    @lesson2 = Lesson.create!(
      curriculum_module: @mod, school_id: @school.id, curriculum_id: @curriculum.id,
      title: "Setup", position: 1, release_day: 1, published: true
    )

    @cohort_a = Cohort.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Cohort A",
      start_date: @future_monday, end_date: @future_monday + 45,
      status: :upcoming, course_delivery: "program"
    )
    @cohort_b = Cohort.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Cohort B",
      start_date: @future_monday, end_date: @future_monday + 45,
      status: :upcoming, course_delivery: "program"
    )
    CohortModuleSchedule.create!(cohort: @cohort_a, curriculum_module: @mod, start_date: @future_monday, school_id: @school.id, curriculum_id: @curriculum.id)
    CohortModuleSchedule.create!(cohort: @cohort_b, curriculum_module: @mod, start_date: @future_monday, school_id: @school.id, curriculum_id: @curriculum.id)

    @threads = []
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    finish_test_threads(@threads)
    CohortLearningDateAdjustment.where(school_id: @school&.id).delete_all
    LearningSkipDate.where(school_id: @school&.id).delete_all
    CohortModuleSchedule.where(school_id: @school&.id).delete_all
    Cohort.where(school_id: @school&.id).delete_all
    Lesson.where(school_id: @school&.id).delete_all
    CurriculumModule.where(school_id: @school&.id).delete_all
    Curriculum.where(school_id: @school&.id).delete_all
    SchoolSetting.where(school_id: @school&.id).delete_all
    SchoolAuditEvent.where(school_id: @school&.id).delete_all
    SchoolMembership.where(school_id: @school&.id).delete_all
    delete_test_users(@admin)
    School.where(id: @school&.id).delete_all
    if @created_csg
      SchoolAuditEvent.where(school_id: School::CSG_ID).delete_all
      School.where(id: School::CSG_ID).delete_all
    end
  end

  test "two-cohort apply waits on shared lesson lock, recomputes fingerprint under lock, and refuses as stale with zero writes" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(add: add_payload)

    holding = Queue.new
    release = Queue.new

    lesson_writer = Thread.new do
      ActiveRecord::Base.with_connection do |connection|
        # Mirrors Api::V1::LessonsController#update (`@lesson.with_lock`)
        lesson = Lesson.find(@lesson1.id)
        lesson.with_lock do
          lesson.update!(release_day: 2)
          holding << connection.select_value("SELECT pg_backend_pid()").to_i
          release.pop
        end
      end
      :updated
    end
    @threads << lesson_writer
    holder_pid = Timeout.timeout(10) { holding.pop }

    applier = Thread.new do
      ActiveRecord::Base.with_connection do
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        begin
          School.find(@school.id).with_lock("FOR NO KEY UPDATE") do
            LearningSkipDateBatchService.new(context: apply_context).apply!(
              add: add_payload,
              fingerprint: preview[:fingerprint],
              cutoff_date: preview[:cutoff_date],
              actor: @admin
            )
          end
          :applied
        rescue LearningSkipDateBatchService::StalePreviewError => e
          e
        end
      end
    end
    @threads << applier

    # Apply must block on the lesson row lock held by lesson_writer.
    wait_for_lock_waiters(holder_pid, workers: [ applier ])
    release << true

    assert_equal :updated, Timeout.timeout(30) { lesson_writer.value }
    apply_result = Timeout.timeout(30) { applier.value }

    assert_instance_of LearningSkipDateBatchService::StalePreviewError, apply_result,
      "apply must refuse with StalePreviewError after concurrent lesson edit commits"
    assert_equal 0, LearningSkipDate.where(school_id: @school.id).count,
      "stale refusal must write zero skip dates"
    assert_equal 0, CohortLearningDateAdjustment.where(school_id: @school.id).count,
      "stale refusal must write zero adjustments for both cohorts"
  end

  test "two-cohort apply holds shared lesson lock across fingerprint verification so concurrent lesson edit cannot commit before publish" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(add: add_payload)

    after_fingerprint = Queue.new
    release_apply = Queue.new

    applier = Thread.new do
      ActiveRecord::Base.with_connection do |connection|
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        service = LearningSkipDateBatchService.new(context: apply_context)
        service.define_singleton_method(:compute_fingerprint) do |**kwargs|
          fp = super(**kwargs)
          after_fingerprint << connection.select_value("SELECT pg_backend_pid()").to_i
          release_apply.pop
          fp
        end

        School.find(@school.id).with_lock("FOR NO KEY UPDATE") do
          service.apply!(
            add: add_payload,
            fingerprint: preview[:fingerprint],
            cutoff_date: preview[:cutoff_date],
            actor: @admin
          )
        end
      end
      :applied
    end
    @threads << applier
    applier_pid = Timeout.timeout(10) { after_fingerprint.pop }

    lesson_writer = Thread.new do
      ActiveRecord::Base.with_connection do
        lesson = Lesson.find(@lesson1.id)
        lesson.with_lock do
          lesson.update!(release_day: 2)
        end
      end
      :updated
    end
    @threads << lesson_writer

    # Lesson writer must block on apply's lesson lock instead of committing between fingerprint and publish.
    wait_for_lock_waiters(applier_pid, workers: [ lesson_writer ])
    release_apply << true

    assert_equal :applied, Timeout.timeout(30) { applier.value }
    assert_equal :updated, Timeout.timeout(30) { lesson_writer.value }
    assert_equal 1, LearningSkipDate.where(school_id: @school.id).count
    assert_equal 2, @lesson1.reload.release_day
  end
end
