require "test_helper"

# Bulk "Optional extra" waits at most BulkOptionalExtras.lock_timeout for a
# lesson someone else is saving, then answers busy with nothing saved.
# Committed rows and a second connection, so not transactional.
class BulkOptionalExtrasLockTimeoutTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  setup do
    @curriculum = Curriculum.create!(name: "Synthetic bulk optional lock")
    mod = @curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = mod.all_lessons.create!(title: "Recorded class", position: 0, release_day: 0)
    @lesson.content_blocks.create!(block_type: :text, position: 0, body: "Read first.")
    @recording = @lesson.content_blocks.create!(block_type: :recording, position: 1, title: "Class recording", video_url: "https://example.invalid/class")
  end

  teardown do
    BulkOptionalExtras.lock_timeout = "5s"
    if @curriculum
      lessons = Lesson.where(module_id: @curriculum.modules.select(:id))
      ContentBlock.where(lesson_id: lessons.select(:id)).delete_all
      lessons.delete_all
      @curriculum.modules.delete_all
      @curriculum.delete
    end
  end

  test "a lesson locked by another save times out to busy with nothing saved, and a retry saves" do
    ApplicationRecord.with_connection do |connection|
      # Use savepoints so the service can recover from the first lock timeout.
      connection.transaction(joinable: false) do
        backend_pid = connection.select_value("SELECT pg_backend_pid()")
        original_lock_timeout = connection.select_value("SHOW lock_timeout")
        BulkOptionalExtras.lock_timeout = "300ms"
        holding = Queue.new
        release = Queue.new
        begin
          worker = Thread.new do
            ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
              ApplicationRecord.transaction do
                Lesson.where(id: @lesson.id).lock("FOR NO KEY UPDATE").pluck(:id)
                holding << :holding
                Timeout.timeout(30) { release.pop }
              end
              :released
            end
          end
          Timeout.timeout(30) { holding.pop }

          result = BulkOptionalExtras.new(curriculum: @curriculum).apply!(block_ids: [ @recording.id ])
          assert result[:busy]
          assert_equal 0, result[:video_count]
          assert_equal [ [ @lesson.id, BulkOptionalExtras::BUSY ] ], result[:skipped].map { |item| [ item[:id], item[:reason] ] }
          assert_not @recording.reload.optional_extra?
        ensure
          release << :go
          finish_test_threads(worker)
        end

        # End each attempt's transaction without letting PgBouncer release its backend.
        assert_equal :released, Timeout.timeout(30) { worker.value }
        connection.execute("COMMIT AND CHAIN")
        result = BulkOptionalExtras.new(curriculum: @curriculum).apply!(block_ids: [ @recording.id ])
        assert_nil result[:busy]
        assert_equal 1, result[:video_count]
        connection.execute("COMMIT AND CHAIN")

        assert_equal backend_pid, connection.select_value("SELECT pg_backend_pid()"), "the retry's backend is still pinned"
        assert_equal original_lock_timeout, connection.select_value("SHOW lock_timeout"), "SET LOCAL ended with the transaction"
        assert @recording.reload.optional_extra?
      end
    end
  end
end
