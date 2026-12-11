require "test_helper"
require_relative "../../support/non_transactional_test_cleanup"
require_relative "../../support/row_lock_race_helpers"
require_relative "../../support/lock_wait_helpers"

# Ask Leon sends arriving together, each on its own database connection, as a
# double tap or two open tabs send them. Both queue behind a lock this test
# holds on the learner's enrollment, then race: one request is created, never
# two, and the flag is raised once per conversation and request.
class StudyHelper::AskLeonConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers
  include LockWaitHelpers

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS].freeze

  setup do
    @threads = []
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @school = School.create!(slug: "sh-ask-race-#{SecureRandom.hex(3)}", name: "Ask Race School", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @curriculum = Curriculum.create!(name: "Synthetic Ask Race Lab", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", body: "Add up `items`.")
    @cohort = Cohort.create!(name: "Ask Race Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7,
      status: :active, course_delivery: :guided)
    @learner = User.create!(clerk_id: "shaskrace_#{SecureRandom.hex(3)}", email: "ask-race-#{SecureRandom.hex(3)}@example.test", role: :student)
    @instructor = User.create!(clerk_id: "shaskrace_i_#{SecureRandom.hex(3)}", email: "ask-race-i-#{SecureRandom.hex(3)}@example.test", role: :instructor)
    @membership = @school.school_memberships.create!(user: @learner, role: :student, state: :active)
    @school.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @cohort.cohort_instructor_assignments.create!(user: @instructor, school_id: @school.id)
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, status: :active, joined_at: 2.days.ago)
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)
    @first, @second = 2.times.map do
      StudyHelperThread.create!(school_id: @school.id, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
        learner_visible: true, ladder_step: 4, highest_step: 4, last_message_at: Time.current, metadata_expires_at: 1.year.from_now)
    end
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      school_id = @school.id
      request_ids = HelpRequest.where(school_id: school_id).select(:id)
      Notification.where(notifiable_type: "HelpRequest", notifiable_id: request_ids).delete_all
      StudyHelperHelpRequestLink.where(school_id: school_id).delete_all
      StudyHelperFlag.where(school_id: school_id).delete_all
      HelpRequestReply.where(help_request_id: request_ids).delete_all
      HelpRequest.where(school_id: school_id).delete_all
      StudyHelperThread.where(school_id: school_id).delete_all
      ModuleAssignment.where(enrollment_id: @enrollment.id).delete_all
      Enrollment.where(id: @enrollment.id).delete_all
      CohortInstructorAssignment.where(cohort_id: @cohort.id).delete_all
      Cohort.where(id: @cohort.id).delete_all
      ContentBlock.where(id: @block.id).delete_all
      Lesson.where(id: @lesson.id).delete_all
      CurriculumModule.where(id: @module.id).delete_all
      Curriculum.where(id: @curriculum.id).delete_all
      SchoolAuditEvent.where(school_id: school_id).delete_all
      SchoolMembership.where(school_id: school_id).delete_all
      School.where(id: school_id).delete_all
    end
    delete_test_users(@learner, @instructor)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "two sends from two conversations at once create one request, follow it up once and link and flag both" do
    results = race!([ [ @first, "ask-a-#{SecureRandom.hex(6)}" ], [ @second, "ask-b-#{SecureRandom.hex(6)}" ] ])

    assert_equal %w[created followed_up], results.map(&:outcome).sort
    request = HelpRequest.sole
    assert_equal [ request.id ], results.map { |result| result.help_request.id }.uniq
    assert_equal 1, request.replies.count
    assert_equal [ @first.id, @second.id ].sort, StudyHelperHelpRequestLink.where(help_request_id: request.id).pluck(:thread_id).sort
    assert_equal [ [ @first.id, request.id ], [ @second.id, request.id ] ].sort,
      StudyHelperFlag.where(kind: "ask_leon").pluck(:thread_id, :help_request_id).sort
  end

  test "two copies of one send at once save it once: one request, one link, one flag" do
    id = "ask-twice-#{SecureRandom.hex(6)}"
    results = race!([ [ @first, id ], [ @first, id ] ])

    assert_equal [ false, true ], results.map(&:replayed).sort_by { |value| value ? 1 : 0 }
    assert_equal [ "created" ], results.map(&:outcome).uniq
    request = HelpRequest.sole
    assert_empty request.replies
    assert_equal [ @first.id ], StudyHelperHelpRequestLink.pluck(:thread_id)
    assert_equal 1, StudyHelperFlag.where(kind: "ask_leon").count
  end

  private

  # Each send waits for the enrollment lock this test holds, then they race.
  def race!(sends)
    workers = nil
    Enrollment.transaction do
      Enrollment.where(id: @enrollment.id).lock.pick(:id)
      holder = Enrollment.connection.select_value("SELECT pg_backend_pid()")
      workers = sends.map { |thread, id| in_thread { ask(thread, id) } }
      wait_for_lock_waiters(holder, workers: workers)
    end
    workers.map { |worker| Timeout.timeout(60) { worker.value } }
  end

  def ask(thread, client_request_id)
    StudyHelper::AskLeon.call(
      user: User.find(@learner.id), context: SchoolContext.from_membership(SchoolMembership.find(@membership.id)),
      cohort_id: @cohort.id, block_id: @block.id, thread_id: thread.id, message: "I'm still stuck on Sum a list after the hints.",
      client_request_id: client_request_id
    )
  end
end
