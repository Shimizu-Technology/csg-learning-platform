# A flag-off (all NULL school_id) CSG graph across the ownership families,
# plus a few rows under another school. Used by the stamp tests and to print
# the sample dry run in the PR: bin/rails runner 'require "./test/support/legacy_ownership_seed"; LegacyOwnershipSeed.build'
# This PR's tests apply the stamp before #472 (SchoolOwnership) is merged.
LegacyOwnershipStamp.skip_legacy_scope_gate_in_tests = true
# ...and before #465 (LegacyPushSettlement).
LegacyOwnershipStamp.skip_push_settlement_gate_in_tests = true

module LegacyOwnershipSeed
  module_function

  def build(memberships: true)
    csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
    other = School.find_by(slug: "stamp-other") || School.create!(name: "Stamp other school", slug: "stamp-other", time_zone: "UTC")
    admin = user("admin", :admin)
    teacher = user("teacher", :instructor)
    student = user("student", :student)
    outsider = user("outsider", :student)
    if memberships
      [ admin, teacher, student ].each { |u| csg.school_memberships.create!(user: u, role: u.role, state: :active) }
    end
    other.school_memberships.create!(user: outsider, role: :student, state: :active)

    curriculum = Curriculum.create!(name: "Stamp curriculum", status: :active)
    mod = curriculum.modules.create!(name: "Week one", position: 0)
    lesson = mod.all_lessons.create!(title: "Stamp lesson", lesson_type: :exercise, position: 0, release_day: 0, published: true)
    rubric = curriculum.rubrics.create!(title: "Stamp rubric",
      rubric_criteria_attributes: [ { title: "Clarity", description: "Clear code", position: 0 } ])
    criterion = rubric.rubric_criteria.sole
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "FizzBuzz", body: "Write it",
      filename: "fb.rb", submission_type: :text_submission, rubric: rubric)
    check_block = lesson.content_blocks.create!(block_type: :checkpoint, position: 1, title: "Quick check")
    knowledge_check = check_block.create_knowledge_check!(prompt: "2+2?", options: %w[3 4], correct_option: 1, explanation: "Four")

    cohort = Cohort.create!(name: "Stamp cohort", curriculum: curriculum, start_date: Date.current - 2, status: :active)
    cohort.cohort_instructor_assignments.create!(user: teacher)
    enrollment = cohort.enrollments.create!(user: student, status: :active)
    enrollment.module_assignments.create!(curriculum_module: mod, unlocked: true)
    enrollment.lesson_assignments.create!(lesson: lesson, unlocked: true)
    cohort.cohort_module_submission_windows.create!(curriculum_module: mod, week_number: 1,
      submissions_close_at: 3.days.from_now, created_by: admin, updated_by: admin)

    submission = Submission.create!(user: student, enrollment: enrollment, content_block: block, text: "puts 1")
    submission.submission_criterion_results.create!(rubric_criterion: criterion, rating: :meets)
    Progress.create!(enrollment: enrollment, user: student, content_block: block, status: :completed)
    KnowledgeCheckAttempt.create!(enrollment: enrollment, user: student, knowledge_check: knowledge_check, selected_option: 1, correct: true)

    recording = cohort.recordings.create!(uploaded_by: admin, title: "Day 1", source_kind: "uploaded",
      s3_key: "recordings/cohort_#{cohort.id}/20261129100000_abcd1234_day1.mp4", content_type: "video/mp4",
      file_size: 2048, duration_seconds: 600, status: :published)
    recording.lesson_recordings.create!(lesson: lesson, position: 0)

    config = PrivateMeetingConfig.create!(cohort: cohort, instructor: teacher, enabled: true, duration_minutes: 30)
    config.private_meeting_slots.create!(instructor: teacher, starts_at: 4.days.from_now.change(min: 0), ends_at: 4.days.from_now.change(min: 30))

    workspace = cohort.reload.workspace
    channel = workspace.channels.first
    message = channel.messages.create!(author: admin, body: "Welcome")
    channel.messages.create!(author: student, body: "Thanks", parent_message: message)
    MessagePreference.create!(user: student, target: channel, muted: true)
    announcement = Announcement.create!(author: admin, title: "Update", body: "Body", audience: :cohort, cohort: cohort, status: :published)
    Notification.create!(user: student, actor: admin, notifiable: announcement, notification_type: :announcement,
      title: announcement.title, body: announcement.body, path: "/announcements/#{announcement.id}")

    # Another school's rows: stamped parents with NULL children.
    foreign_curriculum = Curriculum.create!(name: "Other curriculum", status: :active)
    Curriculum.where(id: foreign_curriculum.id).update_all(school_id: other.id)
    foreign_module = foreign_curriculum.modules.create!(name: "Other week", position: 0)
    foreign_cohort = Cohort.create!(name: "Other cohort", curriculum: foreign_curriculum, start_date: Date.current, status: :active)
    Cohort.where(id: foreign_cohort.id).update_all(school_id: other.id)
    foreign_announcement = Announcement.create!(author: admin, title: "Other", body: "Body", audience: :cohort,
      cohort: foreign_cohort, status: :published)
    outsider_notification = Notification.create!(user: outsider, actor: admin, notifiable: announcement,
      notification_type: :announcement, title: "x", body: "y", path: "/announcements/#{announcement.id}")

    {
      csg: csg, other: other, admin: admin, teacher: teacher, student: student, outsider: outsider,
      curriculum: curriculum, module: mod, lesson: lesson, block: block, rubric: rubric, cohort: cohort,
      enrollment: enrollment, submission: submission, recording: recording, message: message, channel: channel,
      announcement: announcement, foreign_module: foreign_module, foreign_announcement: foreign_announcement,
      outsider_notification: outsider_notification
    }
  end

  # For non-transactional tests sharing a database with others: record each
  # table's IDs (the full set for small tables, so an explicit ID such as
  # CSG's 1 is caught), then reverse this test's stamp runs and delete only
  # rows that were not there before. Fails loudly if it cannot restore.
  SMALL_TABLE = 5_000

  def baseline!
    connection = ActiveRecord::Base.connection
    tables = connection.select_values(<<~SQL)
      SELECT c.table_name FROM information_schema.columns c
      WHERE c.table_schema = 'public' AND c.column_name = 'id'
        AND c.table_name NOT IN ('schema_migrations', 'ar_internal_metadata')
    SQL
    ids = tables.to_h do |table|
      quoted = connection.quote_table_name(table)
      count = connection.select_value("SELECT count(*) FROM #{quoted}").to_i
      [ table, count <= SMALL_TABLE ? connection.select_values("SELECT id FROM #{quoted}").map(&:to_i) : connection.select_value("SELECT max(id) FROM #{quoted}").to_i ]
    end
    { ids: ids, runs: OwnershipStampRun.pluck(:run_id) }
  end

  def restore!(baseline)
    connection = ActiveRecord::Base.connection
    activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    OwnershipStampRun.where(status: "running").where.not(run_id: baseline[:runs]).update_all(status: "abandoned")
    OwnershipStampRun.where(kind: "stamp").where.not(run_id: baseline[:runs]).order(id: :desc).pluck(:run_id).each do |run_id|
      result = LegacyOwnershipUnstamp.new(run_id: run_id, apply: true, confirm: LegacyOwnershipUnstamp::CONFIRMATION, allow_partial: true,
        output: StringIO.new).run
      raise "Cleanup could not unstamp run #{run_id}: #{result[:summary].inspect}" if result[:summary][:blocked].positive?
    end
    pending = baseline[:ids].to_h do |table, known|
      filter = known.is_a?(Array) ? (known.empty? ? "TRUE" : "id <> ALL(ARRAY[#{known.join(',')}]::bigint[])") : "id > #{Integer(known)}"
      [ table, filter ]
    end
    pending.select! { |table, filter| connection.select_value("SELECT 1 FROM #{connection.quote_table_name(table)} WHERE #{filter} LIMIT 1") }
    10.times do
      break if pending.empty?

      pending.reject! do |table, filter|
        connection.execute("DELETE FROM #{connection.quote_table_name(table)} WHERE #{filter}")
        true
      rescue ActiveRecord::InvalidForeignKey
        false
      end
    end
    raise "Could not clean up rows in #{pending.keys.join(', ')}" if pending.any?
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = activation if activation
  end

  def user(name, role)
    User.find_by(clerk_id: "stamp-#{name}") ||
      User.create!(email: "stamp-#{name}@example.test", clerk_id: "stamp-#{name}", role: role,
        first_name: "Stamp", last_name: name.capitalize)
  end
end
