require "test_helper"
require Rails.root.join("db/migrate/20261209010000_create_study_helper_review_marks").to_s

class CreateStudyHelperReviewMarksTest < ActiveSupport::TestCase
  test "both directions set transactional timeouts and reverse the table, its keys and indexes" do
    migration = CreateStudyHelperReviewMarks.new
    connection = ActiveRecord::Base.connection

    { down: false, up: true }.each do |direction, present|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      migration.migrate(direction)

      assert_equal "2s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal present, connection.table_exists?(:study_helper_review_marks)
      next unless present

      assert connection.index_exists?(:study_helper_review_marks, %i[thread_id sample_week], unique: true,
        name: "idx_study_helper_review_marks_thread_week")
      keys = connection.foreign_keys(:study_helper_review_marks).to_h { |key| [ key.name, key.on_delete ] }
      assert_equal({ "fk_study_helper_review_marks_school" => nil, "fk_study_helper_review_marks_thread_school" => :cascade,
        "fk_study_helper_review_marks_reviewer" => :nullify }, keys)
    end
    StudyHelperReviewMark.reset_column_information
  end

  test "the checks hold the verdict, the marked time, the note, the week and the expiry together" do
    thread = thread!
    monday = Date.new(2026, 12, 7)
    now = Time.current
    row = { school_id: thread.school_id, thread_id: thread.id, sample_week: monday, content_expires_at: now + 90.days,
      metadata_expires_at: now + 1.year, created_at: now, updated_at: now }

    [
      row.merge(verdict: "unsure", marked_at: now),
      row.merge(verdict: "fine"),
      row.merge(marked_at: now),
      row.merge(note: "Unmarked rows hold no note"),
      row.merge(verdict: "problem", marked_at: now, note: ""),
      row.merge(verdict: "problem", marked_at: now, note: "x" * 501),
      row.merge(sample_week: monday + 1),
      row.merge(content_expires_at: now + 2.years)
    ].each do |invalid|
      assert_raises(ActiveRecord::StatementInvalid, invalid.inspect) do
        StudyHelperReviewMark.transaction(requires_new: true) { StudyHelperReviewMark.insert_all!([ invalid ]) }
      end
    end

    StudyHelperReviewMark.insert_all!([ row ])
    assert_raises(ActiveRecord::RecordNotUnique) do
      StudyHelperReviewMark.transaction(requires_new: true) { StudyHelperReviewMark.insert_all!([ row ]) }
    end
    StudyHelperReviewMark.insert_all!([ row.merge(sample_week: monday + 7, verdict: "problem", marked_at: now, note: "x" * 500) ])
    assert_equal 2, StudyHelperReviewMark.where(thread_id: thread.id).count

    thread.destroy!
    assert_equal 0, StudyHelperReviewMark.where(thread_id: thread.id).count, "a mark goes with its conversation"
  end

  private

  def thread!
    school = School.create!(slug: "sh-review-mig-#{SecureRandom.hex(3)}", name: "Review Migration School", time_zone: "UTC")
    curriculum = Curriculum.create!(name: "Review Migration", school_id: school.id)
    lesson = Lesson.create!(curriculum_module: CurriculumModule.create!(curriculum: curriculum, name: "One", position: 0, day_offset: 0,
      schedule_days: "daily"), title: "Loops", position: 0, release_day: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum", body: "Add.")
    cohort = Cohort.create!(name: "Review Migration", curriculum: curriculum, school_id: school.id, start_date: Date.current, status: :active)
    learner = User.create!(clerk_id: "sh_review_mig_#{SecureRandom.hex(3)}", email: "review-mig-#{SecureRandom.hex(3)}@example.test", role: :student)
    StudyHelperThread.create!(school_id: school.id, cohort: cohort, user: learner, curriculum: curriculum, content_block: block,
      learner_visible: true, last_message_at: Time.current, metadata_expires_at: 1.year.from_now)
  end
end
