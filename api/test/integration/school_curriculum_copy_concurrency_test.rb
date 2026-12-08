require "test_helper"
require_relative "../support/non_transactional_test_cleanup"
require_relative "../support/lock_wait_helpers"
require "timeout"

# Rehearses CurriculumCopyForCohort under school-scoped enforcement alongside
# concurrent learner video_progress writes on staffed, tagged data.
class SchoolCurriculumCopyConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include LockWaitHelpers

  module InsideLearnerGuard
    mattr_accessor :callback

    def with_learning_write_guard(request_started_at:, **)
      super(request_started_at: request_started_at, **) do |*args|
        callback = InsideLearnerGuard.callback
        InsideLearnerGuard.callback = nil
        callback&.call
        yield(*args)
      end
    end
  end

  Enrollment.prepend(InsideLearnerGuard) unless Enrollment.ancestors.include?(InsideLearnerGuard)

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @slug = "copyrace#{SecureRandom.hex(3)}"
    @other_slug = "other#{SecureRandom.hex(3)}"
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@slug},#{@other_slug}"

    @created_csg = School.csg.nil?
    @csg = School.csg || School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: "csg", time_zone: "Pacific/Guam")
    @school = School.create!(name: "Copy School #{@slug}", slug: @slug, time_zone: "UTC")
    @other_school = School.create!(name: "Other School #{@other_slug}", slug: @other_slug, time_zone: "UTC")
    @admin = User.create!(clerk_id: "sc_admin_#{@slug}", email: "sc-admin-#{@slug}@example.invalid", role: :admin, first_name: "Ada")
    @student = User.create!(clerk_id: "sc_student_#{@slug}", email: "sc-student-#{@slug}@example.invalid", role: :student, first_name: "Sam")
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @school.school_memberships.create!(user: @student, role: :student, state: :active)

    @curriculum = Curriculum.create!(name: "Tagged Course #{@slug}", school_id: @school.id, status: :active)
    @module = @curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = @module.all_lessons.create!(title: "Intro", position: 0, release_day: 0)
    @video = @lesson.content_blocks.create!(
      block_type: :video, position: 0, title: "Watch",
      video_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
    )
    @cohort = Cohort.create!(name: "Tagged Cohort 1 #{@slug}", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 30, status: :active)
    @second_cohort = Cohort.create!(name: "Tagged Cohort 2 #{@slug}", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 30, status: :active)
    @enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
    @cohort.cohort_module_schedules.create!(curriculum_module: @module, start_date: Date.current.beginning_of_week(:monday))
    @cohort.cohort_module_submission_windows.create!(
      curriculum_module: @module, week_number: 1,
      submissions_close_at: 3.days.from_now, created_by: @admin, updated_by: @admin
    )
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)
    LessonAssignment.create!(enrollment: @enrollment, lesson: @lesson, unlocked: true)
    @threads = []
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    InsideLearnerGuard.callback = nil
    CurriculumCopyForCohort.stage_hook = nil
    CurriculumCopyForCohort.lock_timeout = "5s"
    finish_test_threads(@threads)

    copies = CurriculumCopy.where(cohort_id: @cohort&.id)
    curricula = [ @curriculum&.id, *copies.pluck(:copy_curriculum_id) ].compact
    ContentRedirect.where(cohort_id: @cohort&.id).delete_all
    copies.delete_all
    ActivityEvent.where(cohort_id: [ @cohort&.id, @second_cohort&.id ]).delete_all
    CohortModuleSubmissionWindow.where(cohort_id: [ @cohort&.id, @second_cohort&.id ]).delete_all
    CohortModuleSchedule.where(cohort_id: [ @cohort&.id, @second_cohort&.id ]).delete_all
    LessonAssignment.where(enrollment_id: @enrollment&.id).delete_all
    Progress.where(user_id: @student&.id).delete_all
    ModuleAssignment.where(enrollment_id: @enrollment&.id).delete_all
    Enrollment.find_by(id: @enrollment&.id)&.destroy!
    lesson_ids = Lesson.where(curriculum_id: curricula).ids
    ContentBlock.where(lesson_id: lesson_ids).delete_all
    Lesson.where(id: lesson_ids).delete_all
    CurriculumModule.where(curriculum_id: curricula).delete_all
    Cohort.where(id: [ @cohort&.id, @second_cohort&.id ]).delete_all
    Curriculum.where(id: curricula).delete_all
    SchoolMembership.where(school_id: [ @school&.id, @other_school&.id ]).delete_all
    SchoolAuditEvent.where(school_id: [ @school&.id, @other_school&.id, (School::CSG_ID if @created_csg) ].compact).delete_all
    School.where(id: [ @school&.id, @other_school&.id ]).delete_all
    School.where(id: School::CSG_ID).delete_all if @created_csg
    delete_test_users(@admin, @student)
  end

  test "copy first on tagged school data: concurrent learner video progress waits, gets 409 content_moved, and retry succeeds on the copy" do
    holding = Queue.new
    release = Queue.new
    CurriculumCopyForCohort.stage_hook = ->(stage) do
      next unless stage == :locked

      holding << ActiveRecord::Base.with_connection { |connection| connection.select_value("SELECT pg_backend_pid()") }.to_i
      release.pop
    end

    copy_thread = spawn_copy_thread
    copy_pid = Timeout.timeout(10) { holding.pop }
    learner_thread = Thread.current

    watcher = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        wait_for_lock_waiters(copy_pid, workers: [ learner_thread ])
      end
      release << true
    end
    @threads << watcher

    learner_video_progress

    assert_equal :committed, Timeout.timeout(30) { copy_thread.value }
    assert_response :conflict
    assert_equal "content_moved", response.parsed_body["code"]
    assert_empty Progress.where(enrollment_id: @enrollment.id)

    learner_video_progress
    assert_response :ok
    redirect = ContentRedirect.find_by!(school_id: @school.id, cohort_id: @cohort.id, record_type: "ContentBlock", old_id: @video.id)
    assert_equal [ redirect.new_content_block_id ], Progress.where(enrollment_id: @enrollment.id).pluck(:content_block_id)
    assert_equal redirect.destination_curriculum_id, @cohort.reload.curriculum_id
    assert_equal redirect.destination_curriculum_id, @enrollment.reload.curriculum_id
  end

  test "learner first on tagged school data: video progress finishes before copy repoints cohort and moves the progress row" do
    copy_thread = nil
    InsideLearnerGuard.callback = -> do
      holder_pid = ActiveRecord::Base.with_connection { |connection| connection.select_value("SELECT pg_backend_pid()") }.to_i
      copy_thread = spawn_copy_thread
      wait_for_lock_waiters(holder_pid, workers: [ copy_thread ])
    end

    learner_video_progress

    assert_response :ok
    assert_equal :committed, Timeout.timeout(30) { copy_thread.value }
    redirect = ContentRedirect.find_by!(school_id: @school.id, cohort_id: @cohort.id, record_type: "ContentBlock", old_id: @video.id)
    assert_equal [ redirect.new_content_block_id ], Progress.where(enrollment_id: @enrollment.id).pluck(:content_block_id)
    assert_equal redirect.destination_curriculum_id, @cohort.reload.curriculum_id
    assert_equal redirect.destination_curriculum_id, @enrollment.reload.curriculum_id
  end

  private

  def spawn_copy_thread
    thread = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        context = SchoolContext.resolve(user: @admin, selector: @slug)
        CurriculumCopyForCohort.new(
          cohort: @cohort,
          user: @admin,
          source_curriculum_id: @curriculum.id,
          context: context
        ).copy!
        :committed
      end
    end
    @threads << thread
    thread
  end

  def learner_video_progress
    with_clerk_user(@student) do
      patch "/api/v1/content_blocks/#{@video.id}/video_progress",
        params: { last_position_seconds: 12, total_watched_seconds: 12, duration_seconds: 120 },
        headers: { "Authorization" => "Bearer test_token", "X-School-Slug" => @slug },
        as: :json
    end
  end

  def with_clerk_user(user)
    payload = { "sub" => user.clerk_id, "email" => user.email, "first_name" => user.first_name, "last_name" => user.last_name }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original) if original
  end
end
