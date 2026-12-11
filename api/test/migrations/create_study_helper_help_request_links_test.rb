require "test_helper"
require Rails.root.join("db/migrate/20261209020000_create_study_helper_help_request_links").to_s
require Rails.root.join("db/migrate/20261209020100_validate_study_helper_help_request_link_keys").to_s

class CreateStudyHelperHelpRequestLinksTest < ActiveSupport::TestCase
  test "both directions set transactional timeouts and reverse the links table, the flag column, its indexes and key" do
    migration = CreateStudyHelperHelpRequestLinks.new
    connection = ActiveRecord::Base.connection

    { down: false, up: true }.each do |direction, present|
      connection.execute("SET LOCAL lock_timeout = '8s'")
      connection.execute("SET LOCAL statement_timeout = '1min'")
      migration.migrate(direction)

      assert_equal "2s", connection.select_value("SHOW lock_timeout")
      assert_equal "30s", connection.select_value("SHOW statement_timeout")
      assert_equal present, connection.table_exists?(:study_helper_help_request_links)
      assert_equal present, connection.column_exists?(:study_helper_flags, :help_request_id)
      assert_equal present, connection.index_exists?(:study_helper_flags, %i[thread_id help_request_id], name: "idx_study_helper_flags_ask_leon_help_request")
      assert_equal present, connection.foreign_keys(:study_helper_flags).any? { |key| key.name == "fk_study_helper_flags_help_request" }
    end
    StudyHelperFlag.reset_column_information
    StudyHelperHelpRequestLink.reset_column_information
  end

  test "the keys are added NOT VALID, and the next migration validates every one with transactional timeouts" do
    connection = ActiveRecord::Base.connection
    names = ValidateStudyHelperHelpRequestLinkKeys::KEYS.values.flatten
    validated = -> { connection.select_rows("SELECT conname, convalidated FROM pg_constraint WHERE conname IN (#{names.map { |name| connection.quote(name) }.join(", ")})").to_h }

    CreateStudyHelperHelpRequestLinks.new.migrate(:down)
    CreateStudyHelperHelpRequestLinks.new.migrate(:up)
    assert_equal names.to_h { |name| [ name, false ] }, validated.call, "added NOT VALID, so adding scans nothing"

    connection.execute("SET LOCAL lock_timeout = '8s'")
    ValidateStudyHelperHelpRequestLinkKeys.new.migrate(:up)
    assert_equal "2s", connection.select_value("SHOW lock_timeout")
    assert_equal "30s", connection.select_value("SHOW statement_timeout")
    assert_equal names.to_h { |name| [ name, true ] }, validated.call
    ValidateStudyHelperHelpRequestLinkKeys.new.migrate(:down)
    assert_equal names.to_h { |name| [ name, true ] }, validated.call, "the down is a no-op"
  ensure
    StudyHelperFlag.reset_column_information
    StudyHelperHelpRequestLink.reset_column_information
  end

  test "the keys delete with the request, null the thread and reply, and a link or flag is unique per request and thread" do
    school = School.create!(slug: "sh-link-mig-#{SecureRandom.hex(3)}", name: "Link Migration School", time_zone: "UTC")
    other_school = School.create!(slug: "sh-link-mig-b-#{SecureRandom.hex(3)}", name: "Link Migration School B", time_zone: "UTC")
    curriculum = Curriculum.create!(name: "Link Migration", school_id: school.id)
    lesson = Lesson.create!(curriculum_module: CurriculumModule.create!(curriculum: curriculum, name: "One", position: 0, day_offset: 0,
      schedule_days: "daily"), title: "Loops", position: 0, release_day: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum", body: "Add.")
    cohort = Cohort.create!(name: "Link Migration", curriculum: curriculum, school_id: school.id, start_date: Date.current, status: :active)
    learner = User.create!(clerk_id: "sh_link_mig_#{SecureRandom.hex(3)}", email: "link-mig-#{SecureRandom.hex(3)}@example.test", role: :student)
    school.school_memberships.create!(user: learner, role: :student, state: :active)
    Enrollment.create!(user: learner, cohort: cohort, status: :active)
    request = HelpRequest.create!(school_id: school.id, student: learner, cohort: cohort, context_type: :exercise, context_source: :primary, context_id: block.id,
      context_label: "Sum", context_path: "/lessons/#{lesson.id}", category: :concept, message: "Stuck.")
    reply = request.follow_up!(learner, body: "Still stuck.")
    thread = StudyHelperThread.create!(school_id: school.id, cohort: cohort, user: learner, curriculum: curriculum, content_block: block,
      learner_visible: true, last_message_at: Time.current, metadata_expires_at: 1.year.from_now)
    now = Time.current
    link = { school_id: school.id, help_request_id: request.id, thread_id: thread.id, help_request_reply_id: reply.id, created_at: now }
    flag = { school_id: school.id, thread_id: thread.id, kind: "ask_leon", help_request_id: request.id, created_at: now, metadata_expires_at: 1.year.from_now }

    StudyHelperHelpRequestLink.insert_all!([ link ])
    StudyHelperFlag.insert_all!([ flag ])
    assert_raises(ActiveRecord::RecordNotUnique) { StudyHelperHelpRequestLink.transaction(requires_new: true) { StudyHelperHelpRequestLink.insert_all!([ link ]) } }
    assert_raises(ActiveRecord::RecordNotUnique) { StudyHelperFlag.transaction(requires_new: true) { StudyHelperFlag.insert_all!([ flag ]) } }
    assert_raises(ActiveRecord::InvalidForeignKey, "a link can't point at another school's request") do
      StudyHelperHelpRequestLink.transaction(requires_new: true) { StudyHelperHelpRequestLink.insert_all!([ link.merge(school_id: other_school.id, thread_id: nil) ]) }
    end

    reply.delete
    assert_nil StudyHelperHelpRequestLink.sole.help_request_reply_id
    thread.delete
    assert_nil StudyHelperHelpRequestLink.sole.thread_id, "a purged conversation leaves the link"
    assert_empty StudyHelperFlag.all, "the flag goes with its thread"

    StudyHelperFlag.insert_all!([ flag.merge(thread_id: StudyHelperThread.create!(school_id: school.id, cohort: cohort, user: learner,
      curriculum: curriculum, content_block: block, learner_visible: true, last_message_at: now, metadata_expires_at: 1.year.from_now).id) ])
    request.delete
    assert_empty StudyHelperHelpRequestLink.all, "the link goes with its request"
    assert_nil StudyHelperFlag.sole.help_request_id, "the flag stays without it"
  end
end
