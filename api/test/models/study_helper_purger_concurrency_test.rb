require "test_helper"

# Two-connection concurrency tests for StudyHelper::Purger and TurnRecorder:
# - An in-flight or locked turn is skipped by FOR UPDATE SKIP LOCKED without blocking.
# - delete_expired_threads! avoids deadlocking with a concurrent turn lock,
#   operator purge (School FOR NO KEY UPDATE + Turn FOR UPDATE -> Thread FOR UPDATE),
#   cohort deletion (Cohort FOR NO KEY UPDATE -> Flag FOR UPDATE -> Thread FOR UPDATE),
#   or standalone flag lock.
# - TurnRecorder.lock_or_create_counter_for! survives a concurrent retention
#   purge deleting an expired counter between insert_all and lock.find_by.
class StudyHelperPurgerConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  setup do
    @threads = []
    @releases = []
    @extra_cohorts = []
    @extra_users = []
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
    @releases.each { |queue| queue << :teardown }
    finish_test_threads(@threads)
    if @school
      flag_ids = StudyHelperFlag.where(school_id: @school.id).pluck(:id)
      Notification.where(notifiable_type: "StudyHelperFlag", notifiable_id: flag_ids).delete_all if flag_ids.any?
      StudyHelperFlag.where(school_id: @school.id).delete_all
      StudyHelperExerciseCounter.where(school_id: @school.id).delete_all
      StudyHelperTurn.where(school_id: @school.id).delete_all
      StudyHelperThread.where(school_id: @school.id).delete_all
      @extra_cohorts.each { |cohort| cohort.destroy! if Cohort.exists?(cohort.id) }
      @cohort&.destroy!
      @curriculum&.destroy!
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      @school.destroy!
    end
    @extra_users.each { |user| user.destroy! if User.exists?(user.id) }
    @learner&.destroy!
  end

  test "purge skips an in-flight turn locked FOR UPDATE by another connection without blocking" do
    now = Time.current.change(usec: 0)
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
    release = new_release_queue
    worker_result = Queue.new
    @threads << Thread.new do
      signaled = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperTurn.transaction do
          StudyHelperTurn.where(id: [ in_flight.id, locked_expired.id ]).order(:id).lock.pluck(:id)
          locked << :ready
          signaled = true
          raise "timed out waiting for release signal" unless release.pop(timeout: 10)
        end
      end
      worker_result << :ok
    rescue StandardError => e
      locked << e unless signaled
      worker_result << e
    end

    assert_equal :ready, pop_with_timeout(locked, "in-flight turn lock")
    deleted = with_lock_timeout { StudyHelper::Purger.delete_expired_turns!(now: now, batch_size: 200) }
    assert_equal 1, deleted
    assert StudyHelperTurn.exists?(in_flight.id), "unexpired in-flight turn stays"
    assert StudyHelperTurn.exists?(locked_expired.id), "locked expired turn is skipped without blocking"
    assert_not StudyHelperTurn.exists?(unlocked_expired.id), "unlocked expired turn is deleted"

    release << :go
    assert_equal :ok, pop_with_timeout(worker_result, "in-flight turn worker")
    finish_test_threads(@threads)

    assert_equal 1, with_lock_timeout { StudyHelper::Purger.delete_expired_turns!(now: now, batch_size: 200) }
    assert StudyHelperTurn.exists?(in_flight.id)
    assert_not StudyHelperTurn.exists?(locked_expired.id)
  end

  test "delete_expired_threads! skips a thread whose turn is locked elsewhere and does not deadlock with operator purge lock order" do
    now = Time.current.change(usec: 0)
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
    release = new_release_queue
    worker_result = Queue.new
    @threads << Thread.new do
      signaled = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperTurn.transaction do
          StudyHelperTurn.lock.find(turn_x.id)
          locked << :turn_locked
          signaled = true
          raise "timed out waiting for release signal" unless release.pop(timeout: 10)
        end
      end
      worker_result << :ok
    rescue StandardError => e
      locked << e unless signaled
      worker_result << e
    end

    assert_equal :turn_locked, pop_with_timeout(locked, "turn_x lock")
    deleted = with_lock_timeout { StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200) }
    assert_equal 1, deleted
    assert StudyHelperThread.exists?(thread_x.id), "thread with a locked turn is skipped instead of blocking"
    assert_not StudyHelperThread.exists?(thread_y.id), "thread without a locked turn is purged"

    release << :go
    assert_equal :ok, pop_with_timeout(worker_result, "turn_x lock worker")
    finish_test_threads(@threads)

    # Case 2: Connection 1 mimics Ai::OperatorPurger (School FOR NO KEY UPDATE -> Turn -> Thread).
    # delete_expired_threads! running concurrently skips the locked school instead of deadlocking.
    op_locked = Queue.new
    op_release = new_release_queue
    op_result = Queue.new
    @threads << Thread.new do
      signaled = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        School.transaction do
          School.lock("FOR NO KEY UPDATE").find(@school.id)
          StudyHelperTurn.lock.find(turn_x.id)
          op_locked << :school_and_turn_locked
          signaled = true
          raise "timed out waiting for op_release signal" unless op_release.pop(timeout: 10)

          StudyHelperThread.lock.find(thread_x.id)
          op_result << :ok
        end
      end
    rescue StandardError => e
      op_locked << e unless signaled
      op_result << e
    end

    assert_equal :school_and_turn_locked, pop_with_timeout(op_locked, "operator purge lock")
    assert_equal 0, with_lock_timeout { StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200) }
    op_release << :go
    assert_equal :ok, pop_with_timeout(op_result, "operator purge worker")
    finish_test_threads(@threads)

    # Once locks are released, thread_x purges cleanly and turn_x.thread_id becomes nil.
    assert_equal 1, with_lock_timeout { StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200) }
    assert_not StudyHelperThread.exists?(thread_x.id)
    assert_nil turn_x.reload.thread_id
  end

  test "delete_expired_threads! skips a cohort being deleted and skips threads with locked flags without deadlocking" do
    now = Time.current.change(usec: 0)
    owner = User.create!(clerk_id: "shpc_own_#{SecureRandom.hex(4)}", email: "shpc-own-#{SecureRandom.hex(4)}@example.test", role: :instructor)
    @extra_users << owner
    other_cohort = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Other Concurrency Cohort",
      start_date: Date.current, status: :active
    )
    @extra_cohorts << other_cohort

    thread_x = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 1, last_message_at: now - 13.months,
      metadata_expires_at: now - 1.minute
    )
    thread_z = StudyHelperThread.create!(
      school: @school, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 1, last_message_at: now - 13.months,
      metadata_expires_at: now - 1.minute
    )
    thread_y = StudyHelperThread.create!(
      school: @school, cohort: other_cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      learner_visible: true, message_count: 1, last_message_at: now - 13.months,
      metadata_expires_at: now - 1.minute
    )
    flag_x = StudyHelperFlag.create!(
      school: @school, thread: thread_x, kind: "worrying",
      alert_state: "delivered", alert_attempts: 1, alert_settled_at: now - 13.months,
      created_at: now - 13.months, metadata_expires_at: now - 1.minute
    )
    notification_x = StudyHelper::WorryingAlert.notify!(flag_x, owner: owner, path: StudyHelper::WorryingAlert.path(flag_x.id))

    # Case 1: Connection 1 mimics Cohort#destroy (Cohort FOR NO KEY UPDATE ->
    # Flag FOR UPDATE via DM/help-request ON DELETE SET NULL -> Thread FOR UPDATE).
    # delete_expired_threads! skips @cohort via Cohort FOR SHARE SKIP LOCKED and
    # still deletes other_cohort's expired thread_y without deadlocking.
    cohort_locked = Queue.new
    cohort_release = new_release_queue
    cohort_result = Queue.new
    @threads << Thread.new do
      signaled = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        Cohort.transaction do
          Cohort.lock("FOR NO KEY UPDATE").find(@cohort.id)
          StudyHelperFlag.lock.find(flag_x.id)
          cohort_locked << :cohort_and_flag_locked
          signaled = true
          raise "timed out waiting for cohort_release signal" unless cohort_release.pop(timeout: 10)

          StudyHelperThread.lock.find(thread_x.id)
          cohort_result << :ok
        end
      end
    rescue StandardError => e
      cohort_locked << e unless signaled
      cohort_result << e
    end

    assert_equal :cohort_and_flag_locked, pop_with_timeout(cohort_locked, "cohort deletion lock")
    assert_equal 1, with_lock_timeout { StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200) }
    assert StudyHelperThread.exists?(thread_x.id), "thread in deleting cohort is skipped"
    assert StudyHelperThread.exists?(thread_z.id), "other thread in deleting cohort is skipped"
    assert Notification.exists?(notification_x.id), "notification for skipped thread stays intact"
    assert_not StudyHelperThread.exists?(thread_y.id), "expired thread in another cohort still purges"
    cohort_release << :go
    assert_equal :ok, pop_with_timeout(cohort_result, "cohort deletion worker")
    finish_test_threads(@threads)

    # Case 2: Connection 1 holds ONLY flag_x FOR UPDATE (e.g. a concurrent DM or
    # help-request delete outside cohort destruction). delete_expired_threads!
    # skips thread_x via Flag FOR UPDATE SKIP LOCKED (keeping its notification)
    # and purges thread_z in the same cohort.
    flag_locked = Queue.new
    flag_release = new_release_queue
    flag_result = Queue.new
    @threads << Thread.new do
      signaled = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperFlag.transaction do
          StudyHelperFlag.lock.find(flag_x.id)
          flag_locked << :flag_locked
          signaled = true
          raise "timed out waiting for flag_release signal" unless flag_release.pop(timeout: 10)
        end
      end
      flag_result << :ok
    rescue StandardError => e
      flag_locked << e unless signaled
      flag_result << e
    end

    assert_equal :flag_locked, pop_with_timeout(flag_locked, "flag_x lock")
    assert_equal 1, with_lock_timeout { StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200) }
    assert StudyHelperThread.exists?(thread_x.id), "thread with a locked flag is skipped"
    assert Notification.exists?(notification_x.id), "notification stays when its thread is skipped"
    assert_not StudyHelperThread.exists?(thread_z.id), "unlocked sibling thread purges cleanly"
    flag_release << :go
    assert_equal :ok, pop_with_timeout(flag_result, "flag_x lock worker")
    finish_test_threads(@threads)

    # Once unlocked, thread_x and its worrying notification purge cleanly.
    assert_equal 2, with_lock_timeout { StudyHelper::Purger.delete_expired_threads!(now: now, batch_size: 200) }
    assert_not StudyHelperThread.exists?(thread_x.id)
    assert_not StudyHelperFlag.exists?(flag_x.id)
    assert_not Notification.exists?(notification_x.id)
  end

  test "TurnRecorder retries cleanly when a concurrent retention purge deletes an expired counter" do
    now = Time.current.change(usec: 0)
    expired = StudyHelperExerciseCounter.create!(
      school: @school, cohort: @cohort, user: @learner, curriculum: @curriculum, content_block: @block,
      examples_used: 2, read_error_digests: [ "a" * 64 ], metadata_expires_at: now - 1.minute
    )

    purge_locked = Queue.new
    release_purge = new_release_queue
    purge_result = Queue.new
    recorder_pid = Queue.new
    recorder_result = Queue.new

    # Connection 1 locks the expired counter (simulating delete_expired_counters! mid-batch).
    @threads << Thread.new do
      signaled = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperExerciseCounter.transaction do
          StudyHelperExerciseCounter.lock.find(expired.id)
          purge_locked << :locked
          signaled = true
          raise "timed out waiting for release_purge signal" unless release_purge.pop(timeout: 10)

          StudyHelperExerciseCounter.where(id: expired.id).delete_all
        end
      end
      purge_result << :ok
    rescue StandardError => e
      purge_locked << e unless signaled
      purge_result << e
    end

    assert_equal :locked, pop_with_timeout(purge_locked, "counter purge lock")

    # Connection 2 runs lock_or_create_counter_for! while Connection 1 holds the expired row.
    @threads << Thread.new do
      signaled = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        StudyHelperExerciseCounter.transaction do
          recorder_pid << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
          signaled = true
          counter = StudyHelper::TurnRecorder.lock_or_create_counter_for!(
            school_id: @school.id, cohort_id: @cohort.id, user_id: @learner.id,
            curriculum_id: @curriculum.id, content_block_id: @block.id, now: now
          )
          recorder_result << counter
        end
      end
    rescue StandardError => e
      recorder_pid << e unless signaled
      recorder_result << e
    end

    conn2_pid = pop_with_timeout(recorder_pid, "recorder backend pid")
    assert_kind_of Integer, conn2_pid, "recorder worker failed before lock wait: #{conn2_pid.inspect}"
    # Wait until Connection 2 is actually blocked on Connection 1's row lock in
    # pg_stat_activity so the post-delete retry path is deterministically exercised.
    assert wait_for_lock_wait(conn2_pid), "expected recorder connection (pid #{conn2_pid}) to block on the expired counter lock"
    release_purge << :delete_and_commit
    assert_equal :ok, pop_with_timeout(purge_result, "counter purge worker")

    outcome = pop_with_timeout(recorder_result, "recorder counter result")
    assert_instance_of StudyHelperExerciseCounter, outcome, "recorder must not raise RecordNotFound: #{outcome.inspect}"
    assert_not_equal expired.id, outcome.id, "fresh counter row created after concurrent purge deleted expired one"
    assert_equal 0, outcome.examples_used
    assert_empty outcome.read_error_digests
    assert_equal now + StudyHelperExerciseCounter::METADATA_RETENTION, outcome.metadata_expires_at
  end

  private

  def new_release_queue
    Queue.new.tap { |queue| @releases << queue }
  end

  def pop_with_timeout(queue, label = "worker signal")
    value = queue.pop(timeout: 10)
    assert_not_nil value, "timed out waiting for #{label}"
    value
  end

  def with_lock_timeout(timeout: "5s")
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection.execute("SET LOCAL lock_timeout = '#{timeout}'")
      yield
    end
  end

  def wait_for_lock_wait(pid, timeout: 5.0)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    sql = ActiveRecord::Base.sanitize_sql_array([
      "SELECT wait_event_type FROM pg_stat_activity WHERE pid = ?",
      pid
    ])
    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      return true if ActiveRecord::Base.connection.select_value(sql) == "Lock"

      sleep 0.01
    end
    false
  end
end
