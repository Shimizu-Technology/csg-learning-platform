require "test_helper"
require_relative "../../support/non_transactional_test_cleanup"
require_relative "../../support/row_lock_race_helpers"
require "minitest/mock"

# Sample 10 and an operator purge of a learner at the same school, each on its
# own database connection, as concurrent requests are. Both take the school
# row first (the purge FOR NO KEY UPDATE, the sample FOR SHARE), so whichever
# holds it, the other waits and then completes: no deadlock, and no mark on a
# purged conversation.
class StudyHelper::WeeklyReviewConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers
  include PurgerRegistrySnapshot

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @threads = []
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @registries = purger_registries
    @school = School.create!(slug: "sh-review-race-#{SecureRandom.hex(3)}", name: "Review Race School", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @curriculum = Curriculum.create!(name: "Synthetic Review Race", school_id: @school.id)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", body: "Add.")
    @cohort = Cohort.create!(name: "Race Cohort", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 7, status: :active)
    @owner = User.create!(clerk_id: "shrevrace_owner_#{SecureRandom.hex(3)}", email: "rev-race-owner-#{SecureRandom.hex(3)}@example.test", role: :admin)
    @learner = User.create!(clerk_id: "shrevrace_a_#{SecureRandom.hex(3)}", email: "rev-race-a-#{SecureRandom.hex(3)}@example.test", role: :student)
    @classmate = User.create!(clerk_id: "shrevrace_b_#{SecureRandom.hex(3)}", email: "rev-race-b-#{SecureRandom.hex(3)}@example.test", role: :student)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    @learner_threads = 3.times.map { |index| thread!(@learner, Time.current - (index + 1).hours) }
    @classmate_threads = 3.times.map { |index| thread!(@classmate, Time.current - (index + 1).hours) }
    Ai::OperatorPurger.reset_user_content_purgers!
    StudyHelper::Purger.register!
  end

  teardown do
    finish_test_threads(@threads)
    restore_purger_registries(@registries) if @registries
    if @school
      school_id = @school.id
      StudyHelperReviewMark.where(school_id: school_id).delete_all
      StudyHelperThread.where(school_id: school_id).delete_all
      StudyHelperExerciseCounter.where(school_id: school_id).delete_all
      [ AiAuditEvent, AiLearnerExclusion, SchoolAuditEvent ].each { |model| model.where(school_id: school_id).delete_all }
      Cohort.where(id: @cohort.id).delete_all
      ContentBlock.where(id: @block.id).delete_all
      Lesson.where(id: @lesson.id).delete_all
      CurriculumModule.where(id: @module.id).delete_all
      Curriculum.where(id: @curriculum.id).delete_all
      SchoolMembership.where(school_id: school_id).delete_all
      School.where(id: school_id).delete_all
    end
    delete_test_users(@owner, @learner, @classmate, *Array(@extra_users))
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "a sample that waits on a purge's school lock completes after it, with no mark on a purged conversation" do
    purged = Queue.new
    go = Queue.new
    Ai::OperatorPurger.register_user_content_purger("study_helper") do |school_id:, user_id:|
      count = StudyHelper::Purger.purge_user_content(school_id: school_id, user_id: user_id)
      purged << true
      go.pop(timeout: 30)
      count
    end
    purge = in_thread { Ai::OperatorPurger.new.call(school: School.find(@school.id), target_user_id: @learner.id, actor: User.find(@owner.id), feature_key: "study_helper") }
    purged.pop(timeout: 30)

    sampler = in_thread { StudyHelper::WeeklyReview.sample!(reviewer: User.find(@owner.id)) }
    wait_until_blocked_or_done(sampler)
    assert sampler.alive?, "the sample waits for the purge's school lock"

    go << true
    assert Timeout.timeout(60) { purge.value }.ok?
    assert_equal 3, Timeout.timeout(60) { sampler.value }
    assert_equal @classmate_threads.map(&:id).sort, StudyHelperReviewMark.where(school_id: @school.id).pluck(:thread_id).sort
  end

  test "a purge that waits on a sample's school lock completes after it and takes the learner's marks with the threads" do
    locked = Queue.new
    go = Queue.new
    original = StudyHelper::WeeklyReview.method(:pick_threads)
    pause = lambda do |*args|
      locked << true
      go.pop(timeout: 30)
      original.call(*args)
    end
    StudyHelper::WeeklyReview.stub(:pick_threads, pause) do
      sampler = in_thread { StudyHelper::WeeklyReview.sample!(reviewer: User.find(@owner.id)) }
      locked.pop(timeout: 30)

      purge = in_thread { Ai::OperatorPurger.new.call(school: School.find(@school.id), target_user_id: @learner.id, actor: User.find(@owner.id), feature_key: "study_helper") }
      wait_until_blocked_or_done(purge)
      assert purge.alive?, "the purge waits for the sample's school lock"

      go << true
      assert_equal 6, Timeout.timeout(60) { sampler.value }
      assert Timeout.timeout(60) { purge.value }.ok?
    end

    assert_equal 0, StudyHelperThread.where(id: @learner_threads.map(&:id)).count
    assert_equal @classmate_threads.map(&:id).sort, StudyHelperReviewMark.where(school_id: @school.id).pluck(:thread_id).sort
  end

  test "a ladder reset holding the learner's threads and a sample drawn in reverse id order both finish, without a deadlock" do
    admin = User.create!(clerk_id: "shrevrace_admin_#{SecureRandom.hex(3)}", email: "rev-race-admin-#{SecureRandom.hex(3)}@example.test", role: :admin)
    @extra_users = [ admin ]
    membership = @school.school_memberships.create!(user: admin, role: :admin, state: :active)
    a, b = @learner_threads.sort_by(&:id).first(2)
    locked = Queue.new
    go = Queue.new
    original_counter = StudyHelper::TurnRecorder.method(:lock_or_create_counter_for!)
    # reset_ladder! pauses once it holds the learner's threads FOR UPDATE.
    pause = lambda do |**args|
      locked << true
      go.pop(timeout: 30)
      original_counter.call(**args)
    end
    reversed = ->(*) { [ [ b.id, @school.id ], [ a.id, @school.id ] ] }

    StudyHelper::TurnRecorder.stub(:lock_or_create_counter_for!, pause) do
      StudyHelper::WeeklyReview.stub(:pick_threads, reversed) do
        reset = in_thread do
          StudyHelper::TurnRecorder.reset_ladder!(context: SchoolContext.from_membership(SchoolMembership.find(membership.id)),
            cohort: Cohort.find(@cohort.id), user: User.find(@learner.id), block: ContentBlock.find(@block.id), actor: User.find(admin.id))
        end
        locked.pop(timeout: 30)

        sampler = in_thread { StudyHelper::WeeklyReview.sample!(reviewer: User.find(@owner.id)) }
        wait_until_blocked_or_done(sampler)
        assert sampler.alive?, "the sample's key checks wait for the reset's thread locks"

        go << true
        assert Timeout.timeout(60) { reset.value }
        assert_equal 2, Timeout.timeout(60) { sampler.value }
      end
    end

    assert_equal [ a.id, b.id ], StudyHelperReviewMark.where(school_id: @school.id).order(:id).pluck(:thread_id)
  ensure
    StudyHelperExerciseCounter.where(school_id: @school.id).delete_all if @school
  end

  private

  def thread!(learner, at)
    StudyHelperThread.create!(school: @school, cohort: @cohort, user: learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, last_message_at: at, created_at: at, metadata_expires_at: at + 1.year)
  end
end
