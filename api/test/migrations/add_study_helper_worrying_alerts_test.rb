require "test_helper"
require Rails.root.join("db/migrate/20261208010000_add_study_helper_worrying_alerts").to_s

class AddStudyHelperWorryingAlertsTest < ActiveSupport::TestCase
  test "both directions set transactional timeouts and reverse the alert columns, constraints, indexes and table" do
    migration = AddStudyHelperWorryingAlerts.new
    connection = ActiveRecord::Base.connection

    { down: false, up: true }.each do |direction, present|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      migration.migrate(direction)

      assert_equal "2s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal present, connection.table_exists?(:study_helper_alert_windows)
      assert_equal present, connection.column_exists?(:study_helper_flags, :alert_state)
      assert_equal present, connection.index_exists?(:study_helper_flags, %i[thread_id turn_id], name: "idx_study_helper_flags_worrying_turn")
      names = connection.check_constraints(:study_helper_flags).map(&:name)
      assert_equal present, names.include?("chk_study_helper_flags_worrying_alert")
    end
    StudyHelperFlag.reset_column_information
  end

  test "a worrying flag must carry an alert state and every other kind must not" do
    school = School.create!(slug: "sh-alert-mig-#{SecureRandom.hex(3)}", name: "Alert Migration School", time_zone: "UTC")
    curriculum = Curriculum.create!(name: "Alert Migration", school_id: school.id)
    lesson = Lesson.create!(curriculum_module: CurriculumModule.create!(curriculum: curriculum, name: "One", position: 0, day_offset: 0,
      schedule_days: "daily"), title: "Loops", position: 0, release_day: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum", body: "Add.")
    cohort = Cohort.create!(name: "Alert Migration", curriculum: curriculum, school_id: school.id, start_date: Date.current, status: :active)
    learner = User.create!(clerk_id: "sh_alert_mig_#{SecureRandom.hex(3)}", email: "alert-mig-#{SecureRandom.hex(3)}@example.test", role: :student)
    thread = StudyHelperThread.create!(school_id: school.id, cohort: cohort, user: learner, curriculum: curriculum, content_block: block,
      learner_visible: true, last_message_at: Time.current, metadata_expires_at: 1.year.from_now)
    row = { school_id: school.id, thread_id: thread.id, created_at: Time.current, metadata_expires_at: 1.year.from_now }

    assert_raises(ActiveRecord::StatementInvalid) { StudyHelperFlag.transaction(requires_new: true) { StudyHelperFlag.insert_all!([ row.merge(kind: "worrying") ]) } }
    assert_raises(ActiveRecord::StatementInvalid) do
      StudyHelperFlag.transaction(requires_new: true) { StudyHelperFlag.insert_all!([ row.merge(kind: "reached_step_4", alert_state: "pending") ]) }
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      StudyHelperFlag.transaction(requires_new: true) { StudyHelperFlag.insert_all!([ row.merge(kind: "worrying", alert_state: "sent") ]) }
    end
    StudyHelperFlag.insert_all!([ row.merge(kind: "worrying", alert_state: "in_app_only", turn_id: nil) ])
    assert_equal "in_app_only", StudyHelperFlag.sole.alert_state
  end
end
