require "test_helper"
require_relative "../support/non_transactional_test_cleanup"
require "timeout"
require_relative "../support/course_package_fixture"

class CoursePackageConcurrencyTest < ActiveSupport::TestCase
  include CoursePackageFixture
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  test "a concurrent staff correction is retained when a revision waits for content locks" do
    data = package
    data["key"] = "concurrent-package-correction"
    result = CoursePackageImporter.new(data).call
    @curriculum = Curriculum.find(result[:curriculum_id])
    block_id = @curriculum.modules.first.lessons.first.content_blocks.last.id
    data["revision"] = "2026-10-05"
    held = Queue.new
    release_editor = Queue.new
    importer_started = Queue.new
    editor = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        ContentBlock.transaction do
          block = ContentBlock.lock.find(block_id)
          block.update!(body: "Concurrent staff correction")
          held << true
          release_editor.pop
        end
      end
    end
    Timeout.timeout(10) { held.pop }
    importer = CoursePackageImporter.new(data)
    importer.define_singleton_method(:lock_imported_content!) do |curriculum|
      importer_started << true
      super(curriculum)
    end
    worker = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        begin
          importer.call
        rescue CoursePackageImporter::InvalidPackage => error
          error
        end
      end
    end
    Timeout.timeout(10) { importer_started.pop }
    release_editor << true
    Timeout.timeout(10) { editor.join; worker.join }
    assert_instance_of CoursePackageImporter::InvalidPackage, worker.value
    assert_equal "Concurrent staff correction", ContentBlock.find(block_id).body
    assert_equal "2026-10-04", @curriculum.reload.course_package_revision
  ensure
    release_editor << true if release_editor
    finish_test_threads(editor, worker)
    @curriculum&.destroy!
  end

  test "database deadlock conflicts roll back and return a retryable package error" do
    data = package
    data["key"] = "concurrent-package-deadlock"
    result = CoursePackageImporter.new(data).call
    @curriculum = Curriculum.find(result[:curriculum_id])
    data["revision"] = "2026-10-05"
    importer = CoursePackageImporter.new(data)
    importer.define_singleton_method(:lock_imported_content!) { |_curriculum| raise ActiveRecord::Deadlocked, "simulated database conflict" }
    assert_raises(CoursePackageImporter::InvalidPackage) { importer.call }
    assert_equal "2026-10-04", @curriculum.reload.course_package_revision
  ensure
    @curriculum&.destroy!
  end

  test "a concurrent learner section credit save blocks a conflicting section boundary change under block locks" do
    data = package
    data["key"] = "concurrent-section-credit"
    data["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
    data["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 60, "required" => true }
    ]
    result = CoursePackageImporter.new(data).call
    @curriculum = Curriculum.find(result[:curriculum_id])
    block = @curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first
    block.update!(s3_video_key: "content_videos/550e8400-e29b-41d4-a716-446655440000/concurrent.mp4")
    source = LessonVideoSections.new(block).sources.fetch("default")
    @learner = User.create!(clerk_id: "concurrent-section-learner", email: "concurrent-section-learner@example.com", role: :student)

    revised = data.deep_dup
    revised["revision"] = "2026-10-05"
    revised["modules"][0]["lessons"][0]["blocks"][0]["video_segments"][0]["end_seconds"] = 61

    learner_locked = Queue.new
    release_learner = Queue.new
    importer_waiting = Queue.new

    learner_thread = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        Progress.transaction do
          progress = Progress.create!(
            user: @learner,
            content_block: block,
            status: :in_progress,
            video_total_watched: 65,
            completed_video_sections: { source => [ "0:60" ] }
          )
          learner_locked << progress.id
          release_learner.pop
        end
      end
    end
    Timeout.timeout(10) { learner_locked.pop }

    importer = CoursePackageImporter.new(revised)
    importer.define_singleton_method(:lock_imported_content!) do |curriculum|
      importer_waiting << true
      super(curriculum)
    end
    worker = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        begin
          importer.call
        rescue CoursePackageImporter::InvalidPackage => error
          error
        end
      end
    end
    Timeout.timeout(10) { importer_waiting.pop }
    release_learner << true
    Timeout.timeout(10) { learner_thread.join; worker.join }

    assert_instance_of CoursePackageImporter::InvalidPackage, worker.value
    assert_includes worker.value.message, "0:60"
    assert_includes worker.value.message, "saved learner credit"
    assert_equal 60, block.reload.metadata["video_segments"].first["end_seconds"]
    assert_equal "2026-10-04", @curriculum.reload.course_package_revision
  ensure
    release_learner << true if release_learner
    finish_test_threads(learner_thread, worker)
    Progress.where(user: @learner).delete_all if @learner
    @learner&.destroy!
    @curriculum&.destroy!
  end
end
