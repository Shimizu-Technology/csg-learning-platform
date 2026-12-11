require "test_helper"
require Rails.root.join("db/migrate/20261209030000_allow_study_helper_thread_message_source").to_s
require Rails.root.join("db/migrate/20261209030100_validate_study_helper_thread_message_source").to_s

class AllowStudyHelperThreadMessageSourceTest < ActiveSupport::TestCase
  test "both directions set transactional timeouts and reverse the source constraint, dm_message_id column, indexes and key" do
    allow = AllowStudyHelperThreadMessageSource.new
    connection = ActiveRecord::Base.connection
    allowed = ->(type) do
      expression = connection.check_constraints(:messages).find { |candidate| candidate.name == "messages_source_pair" }.expression
      connection.select_value("SELECT (#{expression}) FROM (SELECT #{connection.quote(type)}::varchar AS source_type, 1::bigint AS source_id) AS candidate")
    end

    { down: false, up: true }.each do |direction, present|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      allow.migrate(direction)

      assert_equal "2s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal present, allowed.call("StudyHelperThread")
      assert allowed.call("Intervention")
      refute allowed.call("User")
      assert_equal present, connection.column_exists?(:study_helper_flags, :dm_message_id)
      assert_equal present, connection.index_exists?(:study_helper_flags, %i[thread_id dm_message_id], name: "idx_study_helper_flags_ask_leon_dm_message")
      assert_equal present, connection.index_exists?(:study_helper_flags, :dm_message_id, name: "idx_study_helper_flags_dm_message")
      assert_equal present, connection.foreign_keys(:study_helper_flags).any? { |key| key.name == "fk_study_helper_flags_dm_message" }
    end
  ensure
    StudyHelperFlag.reset_column_information
    Message.reset_column_information
  end

  test "constraints are added NOT VALID and validated in the next migration with transactional timeouts" do
    connection = ActiveRecord::Base.connection
    names = %w[messages_source_pair fk_study_helper_flags_dm_message]
    validated = -> { connection.select_rows("SELECT conname, convalidated FROM pg_constraint WHERE conname IN (#{names.map { |name| connection.quote(name) }.join(", ")})").to_h }

    AllowStudyHelperThreadMessageSource.new.migrate(:down)
    AllowStudyHelperThreadMessageSource.new.migrate(:up)
    assert_equal names.to_h { |name| [ name, false ] }, validated.call

    connection.execute("SET LOCAL lock_timeout = '8s'")
    ValidateStudyHelperThreadMessageSource.new.migrate(:up)
    assert_equal "2s", connection.select_value("SHOW lock_timeout")
    assert_equal "30s", connection.select_value("SHOW statement_timeout")
    assert_equal names.to_h { |name| [ name, true ] }, validated.call

    ValidateStudyHelperThreadMessageSource.new.migrate(:down)
    assert_equal names.to_h { |name| [ name, true ] }, validated.call
  ensure
    StudyHelperFlag.reset_column_information
    Message.reset_column_information
  end

  test "ask_leon DM flags are unique per thread and message, null on message delete, and cascade on thread delete" do
    school = School.create!(slug: "sh-dm-mig-#{SecureRandom.hex(3)}", name: "DM Migration School", time_zone: "UTC")
    curriculum = Curriculum.create!(name: "DM Migration", school_id: school.id)
    lesson = Lesson.create!(curriculum_module: CurriculumModule.create!(curriculum: curriculum, name: "One", position: 0, day_offset: 0,
      schedule_days: "daily"), title: "Loops", position: 0, release_day: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum", body: "Add.")
    cohort = Cohort.create!(name: "DM Migration", curriculum: curriculum, school_id: school.id, start_date: Date.current, status: :active)
    learner = User.create!(clerk_id: "sh_dm_mig_#{SecureRandom.hex(3)}", email: "dm-mig-#{SecureRandom.hex(3)}@example.test", role: :student)
    instructor = User.create!(clerk_id: "sh_dm_inst_#{SecureRandom.hex(3)}", email: "dm-inst-#{SecureRandom.hex(3)}@example.test", role: :instructor)
    school.school_memberships.create!(user: learner, role: :student, state: :active)
    school.school_memberships.create!(user: instructor, role: :instructor, state: :active)
    Enrollment.create!(user: learner, cohort: cohort, status: :active)
    workspace = cohort.workspace || Workspace.create!(name: "DM Mig WS", slug: "dm-mig-ws-#{cohort.id}", workspace_type: :cohort, cohort: cohort, school_id: school.id)
    conversation = DirectConversation.find_or_create_for!(workspace: workspace, users: [ learner, instructor ])
    DirectConversation.where(id: conversation.id).update_all(school_id: school.id) if conversation.school_id.nil?
    now = Time.current
    thread = StudyHelperThread.create!(school_id: school.id, cohort: cohort, user: learner, curriculum: curriculum, content_block: block,
      learner_visible: true, last_message_at: now, metadata_expires_at: now + 1.year)
    message = conversation.messages.new(school_id: school.id, author: learner, body: "Stuck.", source_type: "StudyHelperThread", source_id: thread.id)
    message.save!(validate: false)

    flag = { school_id: school.id, thread_id: thread.id, kind: "ask_leon", dm_message_id: message.id, created_at: now, metadata_expires_at: now + 1.year }
    StudyHelperFlag.insert_all!([ flag ])
    assert_raises(ActiveRecord::RecordNotUnique) do
      StudyHelperFlag.transaction(requires_new: true) { StudyHelperFlag.insert_all!([ flag ]) }
    end

    message.delete
    assert_nil StudyHelperFlag.sole.dm_message_id, "deleting the DM message nulls dm_message_id without blocking delete"

    thread.delete
    assert_empty StudyHelperFlag.all, "the flag cascades with its thread"
  end
end
