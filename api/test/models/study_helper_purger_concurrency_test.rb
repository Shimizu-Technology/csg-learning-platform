require "test_helper"

# Two-connection concurrency tests for StudyHelper::Purger and TurnRecorder:
# - An in-flight or locked turn is skipped by FOR UPDATE SKIP LOCKED without blocking.
# - delete_expired_threads! avoids deadlocking with a concurrent turn lock or
#   operator purge (School FOR NO KEY UPDATE + Turn FOR UPDATE -> Thread FOR UPDATE).
# - TurnRecorder.lock_or_create_counter_for! survives a concurrent retention
#   purge deleting an expired counter between insert_all and lock.find_by.
class StudyHelperPurgerConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  setup do
    @threads = []
    @school = School.create!(slug: "sh-purge-conc-#{SecureRandom.hex(4)}", name: "Purge Concurrency", time_zone: "UTC")
    @learner = User.create!(clerk_id: "shpc_lrn_#{SecureRandom.hex(4)}", email: "shpc-lrn-#{SecureRandom.hex(4)}@example.test", role: :student)
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Concurrency Cur")
    @mod = CurriculumModule.create!(curriculum: @curriculum, name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @lesson = Lesson.create!(curriculum_module: @mod, title: "Loops", position: 0, release_day: 0)
    @block = @lesson.content_blocks.create!(
      block_type: :exercise, position: 0, title: "Sum", study_helper_setting: :hints_on,
      body: "Add items.", solution: "total = sum(items)"
    )
    @cohort = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Concurrency Cohort",
      start_date: Date.current, status: :active
    )
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      StudyHelperExerciseCounter.where(school_id: @school.id).delete_all
      StudyHelperTurn.where(school_id: @school.id).delete_all
      StudyHelperThread.where(school_id: @school.id).delete_all
      @cohort&.destroy!
      @curriculum&.destroy!
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
    @learner&.destroy!
  end

  test "purge skips an in-flight turn locked FOR UPDATE by another connection without blocking" do
    now = Time.current
    in_flight = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: @learner, cohort: @cohort,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "in_progress", deadline_at: now + 1.minute, completed_at: nil,
      metadata_expires_at: now + 12.months
    )
    locked_expired = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: @learner, cohort: @cohort,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "completed", deadline_at: now - 1.minute, completed_at: now - 1.minute,
      metadata_expires_at: now - 1.minute
    )
    unlocked_expired = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: @learner, cohort: @cohort,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "completed", deadline_at: now - 1.minute, completed_at: now - 1.minute,
      metadata_expires_at: now - 1.minute
    )

    locked = Queue.new
    release = Queue.new
    @threads << Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperTurn.transaction do
          StudyHelperTurn.where(id: [ in_flight.id, locked_expired.id ]).order(:id).lock.pluck(:id)
          locked << :ready
          release.pop
        end
      end
    end

    assert_equal :ready, locked.pop
    deleted = StudyHelper::Purger.delete_expired_turns!(now: now, batch_size: 200)
    assert_equal 1, deleted
    assert StudyHelperTurn.exists?(in_flight.id), "unexpired in-flight turn stays"
    assert StudyHelperTurn.exists?(locked_expired.id), "locked expired turn is skipped without blocking"
    assert_not StudyHelperTurn.exists?(unlocked_expired.id), "unlocked expired turn is deleted"

    release << :go
    finish_test_threads(@threads)

    assert_equal 1, StudyHelper::Purger.delete_expired_turns!(now: now, batch_size: 200)
    assert StudyHelperTurn.exists?(in_flight.id)
    assert_not StudyHelperTurn.exists?(locked_expired.id)
  end

  test "delete_expired_threads! skips a thread whose turn is locked elsewhere and does not deadlock with operator purge lock order" do
    now = Time.current
    thread_x = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 1, last_message_at: now - 13.months,
      metadata_expires_at: now - 1.minute
    )
    thread_y = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 1, last_message_at: now - 13.months,
      metadata_expires_at: now - 1.minute
    )
    turn_x = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: @school, user: @learner, cohort: @cohort, thread: thread_x,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64,
      status: "completed", deadline_at: now + 1.minute, completed_at: now,
      metadata_expires_at: now + 12.months
    )

    # Case 1: Connection 1 holds turn_x FOR UPDATE; delete_expired_threads! must skip thread_x
    # (so ON DELETE SET NULL on turns.thread_id never blocks) and still delete thread_y.
    locked = Queue.new
    release = Queue.new
    @threads << Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperTurn.transaction do
          StudyHelperTurn.lock.find(turn_x.id)
          locked << :turn_locked
          release.pop
        end
      end
    end

    assert_equal :turn_locked, locked.pop
    deleted = StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200)
    assert_equal 1, deleted
    assert StudyHelperThread.exists?(thread_x.id), "thread with a locked turn is skipped instead of blocking"
    assert_not StudyHelperThread.exists?(thread_y.id), "thread without a locked turn is purged"

    release << :go
    finish_test_threads(@threads)

    # Case 2: Connection 1 mimics Ai::OperatorPurger (School FOR NO KEY UPDATE -> Turn -> Thread).
    # delete_expired_threads! running concurrently skips the locked school instead of deadlocking.
    op_locked = Queue.new
    op_release = Queue.new
    op_result = Queue.new
    @threads << Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        School.transaction do
          School.lock("FOR NO KEY UPDATE").find(@school.id)
          StudyHelperTurn.lock.find(turn_x.id)
          op_locked << :school_and_turn_locked
          op_release.pop
          StudyHelperThread.lock.find(thread_x.id)
          op_result << :ok
        end
      rescue StandardError => e
        op_result << e
      end
    end

    assert_equal :school_and_turn_locked, op_locked.pop
    assert_equal 0, StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200)
    op_release << :go
    assert_equal :ok, op_result.pop
    finish_test_threads(@threads)

    # Once locks are released, thread_x purges cleanly and turn_x.thread_id becomes nil.
    assert_equal 1, StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200)
    assert_not StudyHelperThread.exists?(thread_x.id)
    assert_nil turn_x.reload.thread_id
  end

  test "TurnRecorder retries cleanly when a concurrent retention purge deletes an expired counter" do
    now = Time.current
    expired = StudyHelperExerciseCounter.create!(
      school: @school, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      examples_used: 2, read_error_digests: [ "a" * 64 ], metadata_expires_at: now - 1.minute
    )

    purge_locked = Queue.new
    release_purge = Queue.new
    recorder_started = Queue.new
    recorder_result = Queue.new

    # Connection 1 locks the expired counter (simulating delete_expired_counters! mid-batch).
    @threads << Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperExerciseCounter.transaction do
          StudyHelperExerciseCounter.lock.find(expired.id)
          purge_locked << :locked
          release_purge.pop
          StudyHelperExerciseCounter.where(id: expired.id).delete_all
        end
      end
    end

    assert_equal :locked, purge_locked.pop

    # Connection 2 runs lock_or_create_counter_for! while Connection 1 holds the expired row.
    @threads << Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperExerciseCounter.transaction do
          recorder_started << :go
          counter = StudyHelper::TurnRecorder.lock_or_create_counter_for!(
            school_id: @school.id, cohort_id: @cohort.id, user_id: @learner.id,
            curriculum_id: @curriculum.id, content_block_id: @block.id, now: now
          )
          recorder_result << counter
        end
      rescue StandardError => e
        recorder_result << e
      end
    end

    assert_equal :go, recorder_started.pop
    # Give Connection 2 a moment to enter insert_all / lock wait on the expired row, then delete & commit.
    sleep 0.1
    release_purge << :delete_and_commit

    outcome = recorder_result.pop
    assert_instance_of StudyHelperExerciseCounter, outcome, "recorder must not raise RecordNotFound: #{outcome.inspect}"
    assert_not_equal expired.id, outcome.id, "fresh counter row created after concurrent purge deleted expired one"
    assert_equal 0, outcome.examples_used
    assert_empty outcome.read_error_digests
    assert_equal now + StudyHelperExerciseCounter::METADATA_RETENTION, outcome.metadata_expires_at
  end
end
