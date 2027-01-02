require "test_helper"
require Rails.root.join("db/migrate/20270102000000_add_runner_snapshot_to_submissions").to_s

class AddRunnerSnapshotToSubmissionsTest < ActiveSupport::TestCase
  test "adds a nullable runner_snapshot column without touching a row, and rolls back cleanly" do
    curriculum = Curriculum.create!(name: "+qa- migration curriculum")
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Module", position: 0)
    lesson = Lesson.create!(curriculum_module: mod, title: "Lesson", position: 0, release_day: 0)
    block = ContentBlock.create!(lesson: lesson, block_type: :exercise, position: 0, submission_type: :text_submission)
    learner = User.create!(clerk_id: "qa_migration_learner", email: "learner+qa-migration@example.test", role: :student)
    ids = 2.times.map { |index| Submission.create!(user: learner, content_block: block, text: "attempt #{index}").id }
    connection = Submission.connection
    rows = -> { connection.select_rows("SELECT id, ctid::text, xmin::text FROM submissions WHERE id IN (#{ids.join(',')}) ORDER BY id") }
    filenode = -> { connection.select_value("SELECT pg_relation_filenode('submissions')") }
    before = rows.call
    node = filenode.call
    migration = AddRunnerSnapshotToSubmissions.new
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }

    ActiveRecord::Migration.suppress_messages do
      2.times do
        migration.migrate(:down)
        refute connection.column_exists?(:submissions, :runner_snapshot)
        migration.migrate(:up)
        migration.migrate(:up)
        connection.schema_cache.clear!
        column = connection.columns(:submissions).find { |candidate| candidate.name == "runner_snapshot" }
        assert_equal [ :jsonb, true, nil ], [ column.type, column.null, column.default ]
      end
    end

    # No row was written (same tuple location and version) and the table was not rewritten.
    assert_equal before, rows.call
    assert_equal node, filenode.call
    assert_equal [ nil, nil ], connection.select_values("SELECT runner_snapshot FROM submissions WHERE id IN (#{ids.join(',')})")
    changes = statements.grep(/\A\s*(ALTER|UPDATE|INSERT|DELETE)/i)
    # if_exists / if_not_exists are checked in Ruby, so a repeated step sends nothing.
    assert_equal [ 'ALTER TABLE "submissions" DROP COLUMN "runner_snapshot"', 'ALTER TABLE "submissions" ADD "runner_snapshot" jsonb' ],
      changes.uniq.grep_v(/schema_migrations/)
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    Submission.reset_column_information
    ActiveRecord::Base.with_connection(&:clear_cache!)
  end
end
