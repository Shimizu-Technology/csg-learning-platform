require "test_helper"
require_relative "../support/legacy_ownership_seed"
require_relative "../support/legacy_workspace_ownership_fixture"
require_relative "../support/course_package_fixture"
require_relative "../support/legacy_ownership_stamp_test_helpers"

class LegacyOwnershipStampTest < ActiveSupport::TestCase
  include CoursePackageFixture
  include LegacyOwnershipStampTestHelpers
  include LegacyWorkspaceOwnershipFixture

  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @seed = LegacyOwnershipSeed.build
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    # DDL in a test rolls back with it; drop any column info cached meanwhile.
    ActiveRecord::Base.connection.schema_cache.clear!
    [ Workspace, Channel, ContentReport ].each(&:reset_column_information)
  end

  test "every nullable school_id table is covered and ownership edges point at earlier tables" do
    connection = ActiveRecord::Base.connection
    nullable = connection.select_values(<<~SQL).sort
      SELECT table_name FROM information_schema.columns
      WHERE table_schema = 'public' AND column_name = 'school_id' AND is_nullable = 'YES'
    SQL
    # NULL means "platform", not "legacy CSG", on these tables, so the stamp must
    # never claim their rows: school_delivery_alerts keeps NULL for platform-level
    # delivery alerts (its dedupe index uses COALESCE(school_id, 0)).
    platform_scoped = %w[school_delivery_alerts]
    assert_equal nullable - platform_scoped, LegacyOwnershipStamp.present_specs.map(&:table).sort
    assert_empty platform_scoped & LegacyOwnershipStamp::TABLES.map(&:table)

    order = LegacyOwnershipStamp::TABLES.each_with_index.to_h { |spec, index| [ spec.table, index ] }
    OwnershipValidatePlan.foreign_keys(connection).each do |fk|
      next unless order.key?(fk[:table_name]) && order.key?(fk[:parent]) && fk[:columns].include?("school_id")

      assert_operator order.fetch(fk[:parent]), :<=, order.fetch(fk[:table_name]),
        "#{fk[:name]}: #{fk[:parent]} must be stamped before #{fk[:table_name]}"
    end
    LegacyOwnershipStamp::TABLES.each do |spec|
      spec.owners.each_value do |parent|
        assert_operator order.fetch(parent), :<, order.fetch(spec.table), "#{spec.table} owner #{parent} must come first"
      end
    end
  end

  test "a dry run writes nothing and predicts the apply" do
    before = snapshot
    result = stamp.run

    assert_equal before, snapshot
    assert_equal 0, ActiveRecord::Base.connection.select_value("SELECT count(*) FROM ownership_stamp_runs")
    assert_equal "dry_run", result[:summary][:mode]
    assert_operator result[:summary][:would_stamp], :>, 20
    applied = stamp(apply: true).run
    assert_equal result[:summary][:would_stamp], applied[:summary][:stamped]
    assert_equal result[:tables].map { |r| r.slice(:table, :skipped) }, applied[:tables].map { |r| r.slice(:table, :skipped) }
  end

  test "apply stamps legacy rows parent before child with derived keys, records each row and leaves updated_at alone" do
    updated_before = updated_at_snapshot
    result = stamp(apply: true).run
    s = @seed

    assert_equal 1, s[:curriculum].reload.school_id
    assert_equal 1, s[:cohort].reload.school_id
    assert_equal [ 1, s[:curriculum].id ], s[:lesson].reload.slice(:school_id, :curriculum_id).values
    assert_equal [ 1, s[:curriculum].id ], s[:block].reload.slice(:school_id, :curriculum_id).values
    assert_equal [ 1, s[:curriculum].id ], s[:enrollment].reload.slice(:school_id, :curriculum_id).values
    assert_equal [ 1, s[:curriculum].id, s[:rubric].id ], s[:submission].reload.slice(:school_id, :curriculum_id, :rubric_id).values
    assert_equal [ [ 1, s[:rubric].id ] ], SubmissionCriterionResult.pluck(:school_id, :rubric_id)
    assert_equal [ [ 1, s[:cohort].id, s[:curriculum].id ] ], LessonRecording.pluck(:school_id, :cohort_id, :curriculum_id)
    assert_equal [ [ 1, s[:cohort].id ] ], PrivateMeetingSlot.pluck(:school_id, :cohort_id)
    assert_equal [ [ 1, s[:channel].id, nil ] ], MessagePreference.pluck(:school_id, :channel_id, :direct_conversation_id)
    assert_equal [ 1 ], Message.distinct.pluck(:school_id)
    assert_equal updated_before, updated_at_snapshot, "plain UPDATEs never touch updated_at"

    entries = ActiveRecord::Base.connection.select_rows(
      "SELECT table_name, row_id FROM ownership_stamp_entries WHERE run_id = '#{result[:summary][:run_id]}' ORDER BY id"
    )
    assert_equal result[:summary][:stamped], entries.size
    order = LegacyOwnershipStamp::TABLES.map(&:table)
    tables = entries.map(&:first).chunk_while { |a, b| a == b }.map(&:first)
    assert_equal tables.sort_by { |table| order.index(table) }, tables, "batches run parent before child"
    assert_includes entries, [ "submissions", s[:submission].id ]
    assert_equal "finished", ActiveRecord::Base.connection.select_value(
      "SELECT status FROM ownership_stamp_runs WHERE run_id = '#{result[:summary][:run_id]}'"
    )

    assert_equal({}, OwnershipValidatePlan.new.blocker_counts)
    OwnershipValidatePlan.new.plan.each { |step| ActiveRecord::Base.connection.execute(step[:validate]) }
    assert_equal 0, ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM pg_constraint WHERE NOT convalidated AND connamespace = 'public'::regnamespace"
    ), "every NOT VALID constraint validates after the stamp"
  end

  test "rows under another school's parent or without a CSG membership are reported, not stamped" do
    # Deletion-request alerts stay global: notifications_scope_shape forbids a school.
    deletion_alert = Notification.create!(user: @seed[:admin], notifiable: @seed[:admin], notification_type: :data_deletion_request,
      title: "Deletion request", body: "b", path: "/admin/safety")
    result = stamp(apply: true).run
    s = @seed
    tables = result[:tables].index_by { |row| row[:table] }

    assert_nil s[:foreign_module].reload.school_id
    assert_equal({ "foreign_parent:curricula" => 1 }, tables.fetch("modules")[:skipped])
    assert_nil s[:foreign_announcement].reload.school_id
    assert_equal({ "foreign_parent:cohorts" => 1 }, tables.fetch("announcements")[:skipped])
    assert_nil s[:outsider_notification].reload.school_id
    assert_equal({ "check:notifications_scope_shape" => 1, "missing_csg_membership:user_id" => 1 }, tables.fetch("notifications")[:skipped])
    assert_nil deletion_alert.reload.school_id
    foreign_workspace = Workspace.find_by!(cohort_id: Cohort.where(school_id: s[:other].id).select(:id))
    assert_nil foreign_workspace.school_id
    assert_equal [ s[:other].id ], Cohort.where.not(id: s[:cohort].id).distinct.pluck(:school_id), "never overwritten"
    assert_equal [ s[:other].id ], Curriculum.where.not(id: s[:curriculum].id).distinct.pluck(:school_id)
    assert_equal tables.fetch("channels")[:skipped_rows], Channel.where(school_id: nil).count
  end

  test "owner edges without a composite key are checked: booking slots, read cursors and storage keys" do
    s = @seed
    connection = ActiveRecord::Base.connection
    other_cohort = Cohort.where(school_id: s[:other].id).first
    s[:other].school_memberships.create!(user: s[:teacher], role: :instructor, state: :active)
    teacher_config = PrivateMeetingConfig.create!(cohort: other_cohort, instructor: s[:teacher], enabled: true, duration_minutes: 30)
    PrivateMeetingConfig.where(id: teacher_config.id).update_all(school_id: s[:other].id)
    other_slot = connection.select_value(<<~SQL)
      INSERT INTO private_meeting_slots (private_meeting_config_id, instructor_id, starts_at, ends_at, school_id, cohort_id, created_at, updated_at)
      VALUES (#{teacher_config.id}, #{s[:teacher].id}, now() + interval '5 days', now() + interval '5 days 30 minutes',
        #{s[:other].id}, #{other_cohort.id}, now(), now()) RETURNING id
    SQL
    booking = connection.select_value(<<~SQL)
      INSERT INTO private_meeting_bookings (cohort_id, enrollment_id, instructor_id, private_meeting_slot_id, student_id,
        starts_at, ends_at, week_number, created_at, updated_at)
      VALUES (#{s[:cohort].id}, #{s[:enrollment].id}, #{s[:teacher].id}, #{other_slot}, #{s[:student].id},
        now() + interval '5 days', now() + interval '5 days 30 minutes', 1, now(), now()) RETURNING id
    SQL
    foreign_channel = Channel.find_by!(cohort_id: other_cohort.id)
    with_deferred_legacy_workspace_key do
      connection.execute("UPDATE workspaces SET school_id = #{s[:other].id} WHERE cohort_id = #{other_cohort.id}")
      connection.execute("UPDATE channels SET school_id = #{s[:other].id} WHERE id = #{foreign_channel.id}")
    end
    other_message = connection.select_value(<<~SQL)
      INSERT INTO messages (channel_id, author_id, body, school_id, created_at, updated_at)
      VALUES (#{foreign_channel.id}, #{s[:outsider].id}, 'hi', #{s[:other].id}, now(), now()) RETURNING id
    SQL
    read_state = connection.select_value(<<~SQL)
      INSERT INTO channel_read_states (channel_id, user_id, last_read_message_id, created_at, updated_at)
      VALUES (#{s[:channel].id}, #{s[:student].id}, #{other_message}, now(), now()) RETURNING id
    SQL
    other_key = PendingS3Deletion.create!(key: "recordings/cohort_#{other_cohort.id}/20261129100000_abcd1234_x.mp4",
      reason: "test", next_attempt_at: Time.current)
    csg_key = PendingS3Deletion.create!(key: "recordings/cohort_#{s[:cohort].id}/20261129100000_abcd1234_y.mp4",
      reason: "test", next_attempt_at: Time.current)

    tables = stamp(apply: true).run[:tables].index_by { |row| row[:table] }

    assert_nil connection.select_value("SELECT school_id FROM private_meeting_bookings WHERE id = #{booking}")
    assert_equal({ "foreign_parent:private_meeting_slots" => 1 }, tables.fetch("private_meeting_bookings")[:skipped])
    assert_nil connection.select_value("SELECT school_id FROM channel_read_states WHERE id = #{read_state}")
    assert_equal({ "foreign_parent:messages" => 1 }, tables.fetch("channel_read_states")[:skipped])
    assert_nil other_key.reload.school_id
    assert_equal School::CSG_ID, csg_key.reload.school_id
    assert_equal({ "storage_owner_conflict" => 1 }, tables.fetch("pending_s3_deletions")[:skipped])
  end

  test "legacy content redirects get the typed target column MovedContent reads once activated" do
    s = @seed
    copy = CurriculumCopy.create!(cohort: s[:cohort], source_curriculum: s[:curriculum], copy_curriculum: s[:curriculum], created_by: s[:admin])
    redirect = ContentRedirect.create!(curriculum_copy: copy, cohort: s[:cohort], record_type: "Lesson", old_id: s[:lesson].id + 1000,
      new_id: s[:lesson].id)

    stamp(apply: true).run

    assert_equal [ 1, s[:curriculum].id, s[:lesson].id, nil, nil, nil ],
      redirect.reload.slice(:school_id, :destination_curriculum_id, :new_lesson_id, :new_module_id, :new_content_block_id,
        :new_knowledge_check_id).values
    assert_equal({}, OwnershipValidatePlan.new.blocker_counts)
  end

  test "a submission keeps the rubric it was graded on; mixed rubric history is reported" do
    s = @seed
    replacement = s[:curriculum].rubrics.create!(title: "Replacement", rubric_criteria_attributes: [ { title: "New", description: "New", position: 0 } ])
    ContentBlock.where(id: s[:block].id).update_all(rubric_id: replacement.id)
    mixed = Submission.create!(user: s[:student], enrollment: s[:enrollment], content_block: s[:block], text: "second")
    SubmissionCriterionResult.insert_all!([
      { submission_id: mixed.id, rubric_criterion_id: s[:rubric].rubric_criteria.sole.id, rating: 1, created_at: Time.current, updated_at: Time.current },
      { submission_id: mixed.id, rubric_criterion_id: replacement.rubric_criteria.sole.id, rating: 1, created_at: Time.current, updated_at: Time.current }
    ])

    tables = stamp(apply: true).run[:tables].index_by { |row| row[:table] }

    assert_equal s[:rubric].id, s[:submission].reload.rubric_id, "the recorded criteria decide, not the block's current rubric"
    assert_nil mixed.reload.school_id
    assert_equal({ "ambiguous_rubric" => 1 }, tables.fetch("submissions")[:skipped])
    assert_equal({ "parent_unstamped:submissions" => 2 }, tables.fetch("submission_criterion_results")[:skipped])
  end

  test "same-table parents settle in passes, and the dry run matches across batch boundaries" do
    s = @seed
    connection = ActiveRecord::Base.connection
    other_cohort = Cohort.where(school_id: s[:other].id).first
    # Children with lower IDs than their sources: one source stamps, one is under another school.
    connection.execute(<<~SQL)
      INSERT INTO cohort_files (id, cohort_id, title, created_at, updated_at) VALUES
        (900010, #{s[:cohort].id}, 'source', now(), now()),
        (900011, #{other_cohort.id}, 'foreign source', now(), now());
      INSERT INTO cohort_files (id, cohort_id, title, source_cohort_file_id, created_at, updated_at) VALUES
        (900001, #{s[:cohort].id}, 'copy', 900010, now(), now()),
        (900002, #{s[:cohort].id}, 'copy of foreign', 900011, now(), now());
    SQL

    dry = stamp(batch_size: 1).run[:tables].index_by { |row| row[:table] }.fetch("cohort_files")
    applied = stamp(apply: true, batch_size: 1).run[:tables].index_by { |row| row[:table] }.fetch("cohort_files")

    assert_equal 2, dry[:stamped]
    assert_equal dry.slice(:stamped, :skipped), applied.slice(:stamped, :skipped)
    assert_equal [ [ 900001, 1 ], [ 900002, nil ], [ 900010, 1 ], [ 900011, nil ] ],
      connection.select_rows("SELECT id, school_id FROM cohort_files WHERE id > 900000 ORDER BY id")
  end

  test "an unexpected constraint rejection rolls the batch back and retries its rows one at a time" do
    connection = ActiveRecord::Base.connection
    reply = Message.where.not(parent_message_id: nil).sole
    connection.execute(<<~SQL)
      CREATE FUNCTION stamp_test_reject() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        IF NEW.school_id IS NOT NULL AND NEW.id = #{reply.id} THEN
          RAISE EXCEPTION 'rejected' USING ERRCODE = 'check_violation', CONSTRAINT = 'stamp_test_reject';
        END IF;
        RETURN NEW;
      END $$;
      CREATE TRIGGER stamp_test_reject BEFORE UPDATE ON messages FOR EACH ROW EXECUTE FUNCTION stamp_test_reject();
    SQL

    tables = stamp(apply: true).run[:tables].index_by { |row| row[:table] }

    assert_equal({ "update_rejected:stamp_test_reject" => 1 }, tables.fetch("messages")[:skipped])
    assert_nil reply.reload.school_id
    assert_equal 1, @seed[:message].reload.school_id
  end

  test "an apply without memberships stamps nothing that needs one and reports why" do
    SchoolMembership.where(school_id: School::CSG_ID).delete_all
    result = stamp(apply: true).run
    reasons = result[:tables].flat_map { |row| row[:skipped].keys }

    assert_includes reasons, "missing_csg_membership:user_id"
    assert_nil @seed[:enrollment].reload.school_id
    assert_equal 1, @seed[:curriculum].reload.school_id, "rows with no member edge still stamp"
    assert_equal({}, OwnershipValidatePlan.new.blocker_counts)
  end

  test "content_reports and course_purchases are stamped once their school_id columns exist" do
    connection = ActiveRecord::Base.connection
    s = @seed
    foreign_channel = Channel.find_by!(cohort_id: Cohort.where(school_id: s[:other].id).select(:id))
    with_deferred_legacy_workspace_key do
      connection.execute(<<~SQL)
        UPDATE workspaces SET school_id = #{s[:other].id} WHERE cohort_id IN (SELECT id FROM cohorts WHERE school_id = #{s[:other].id});
        UPDATE channels SET school_id = #{s[:other].id} WHERE id = #{foreign_channel.id};
      SQL
    end
    other_message_id = connection.select_value(<<~SQL)
      INSERT INTO messages (channel_id, author_id, body, school_id, created_at, updated_at)
      VALUES (#{foreign_channel.id}, #{s[:outsider].id}, 'hi', #{s[:other].id}, now(), now()) RETURNING id
    SQL
    reports = [ s[:message].id, other_message_id, nil ].map do |message_id|
      connection.select_value(<<~SQL)
        INSERT INTO content_reports (message_id, reported_user_id, reporter_id, created_at, updated_at)
        VALUES (#{message_id || 'NULL'}, #{s[:admin].id}, #{s[:student].id}, now(), now()) RETURNING id
      SQL
    end
    purchase = connection.select_value(<<~SQL)
      INSERT INTO course_purchases (cohort_id, user_id, stripe_price_id, created_at, updated_at)
      VALUES (#{s[:cohort].id}, #{s[:student].id}, 'price_x', now(), now()) RETURNING id
    SQL
    present = %i[content_reports course_purchases].select { |table| connection.column_exists?(table, :school_id) }
    absent = %w[content_reports course_purchases] - present.map(&:to_s)
    planned = stamp.run[:tables].map { |row| row[:table] }
    assert_empty absent & planned, "a table without school_id yet is skipped"

    # The columns and keys #459 and #456 add, unless they have merged.
    unless present.include?(:content_reports)
      connection.execute(<<~SQL)
        ALTER TABLE content_reports ADD COLUMN school_id bigint;
        ALTER TABLE content_reports ADD CONSTRAINT fk_content_reports_school FOREIGN KEY (school_id) REFERENCES schools (id) NOT VALID;
        ALTER TABLE content_reports ADD CONSTRAINT fk_content_reports_message_school FOREIGN KEY (school_id, message_id)
          REFERENCES messages (school_id, id) NOT VALID;
      SQL
    end
    unless present.include?(:course_purchases)
      connection.execute(<<~SQL)
        ALTER TABLE course_purchases ADD COLUMN school_id bigint;
        ALTER TABLE course_purchases ADD CONSTRAINT fk_course_purchases_school FOREIGN KEY (school_id) REFERENCES schools (id) NOT VALID;
      SQL
    end
    result = stamp(apply: true).run
    tables = result[:tables].index_by { |row| row[:table] }

    assert_equal [ 1, nil, 1 ], reports.map { |id| connection.select_value("SELECT school_id FROM content_reports WHERE id = #{id}") }
    assert_equal({ "foreign_parent:messages" => 1 }, tables.fetch("content_reports")[:skipped])
    assert_equal 1, connection.select_value("SELECT school_id FROM course_purchases WHERE id = #{purchase}")
    assert_equal({}, OwnershipValidatePlan.new.blocker_counts)
  end

  test "a long same-table chain settles completely and matches the dry run" do
    connection = ActiveRecord::Base.connection
    # 25 files, each copied from the next-higher id: one more level per pass.
    rows = (0...25).map do |n|
      source = n == 24 ? "NULL" : (910_001 + n + 1).to_s
      "(#{910_001 + n}, #{@seed[:cohort].id}, 'chain #{n}', #{source}, now(), now())"
    end
    connection.execute("INSERT INTO cohort_files (id, cohort_id, title, source_cohort_file_id, created_at, updated_at) VALUES #{rows.reverse.join(', ')}")

    dry = stamp(batch_size: 1).run[:tables].index_by { |row| row[:table] }.fetch("cohort_files")
    applied = stamp(apply: true, batch_size: 1).run[:tables].index_by { |row| row[:table] }.fetch("cohort_files")

    assert_equal 25, dry[:stamped]
    assert_equal 25, applied[:stamped]
    assert_equal 0, CohortFile.where(id: 910_001..910_025, school_id: nil).count
  end

  test "a taken-over run cannot write again" do
    old = stamp(apply: true)
    OwnershipStampLedger.start!(ActiveRecord::Base.connection, run_id: old.run_id, kind: "stamp")
    replacement = LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION, takeover: old.run_id,
      output: StringIO.new, allow_open_transaction: true)
    replacement.run

    assert_equal "abandoned", OwnershipStampRun.find_by!(run_id: old.run_id).status
    error = assert_raises(OwnershipStampLedger::Refused) { OwnershipStampLedger.assert_running!(old.run_id) }
    assert_match(/no longer running/, error.message)
    assert_equal 0, OwnershipStampEntry.where(run_id: old.run_id).count
  end

  test "rollback keeps a parent stamped while a later run's child points at it" do
    s = @seed
    first = stamp(apply: true).run
    cursor = ChannelReadState.create!(channel: s[:channel], user: s[:student], last_read_message_id: s[:message].id)
    second = stamp(apply: true).run
    assert_equal School::CSG_ID, cursor.reload.school_id
    assert_equal 1, second[:summary][:stamped]

    dry_output = StringIO.new
    dry = LegacyOwnershipUnstamp.new(run_id: first[:summary][:run_id], output: dry_output, allow_open_transaction: true).run
    assert_includes dry_output.string, '"child_table":"channel_read_states"'
    assert_raises(LegacyOwnershipUnstamp::Refused) { unstamp(first, apply: true).run }
    applied = unstamp(first, apply: true, allow_partial: true).run

    assert_equal 1, dry[:summary][:blocked], "the dry run predicts the owner-edge blocker"
    assert_equal({ s[:message].id => "referenced_by:channel_read_states.last_read_message_id" },
      applied[:tables].find { |row| row[:table] == "messages" }[:blocked])
    # The kept message also keeps its channel, workspace, cohort and curriculum.
    assert_operator applied[:summary][:blocked], :>, 1
    assert_equal School::CSG_ID, s[:message].reload.school_id
    assert_equal School::CSG_ID, s[:curriculum].reload.school_id
    assert_nil s[:enrollment].reload.school_id

    unstamp(second, apply: true).run
    remaining = OwnershipStampEntry.live.where(run_id: first[:summary][:run_id])
    assert_equal [
      [ "channels", s[:channel].id ],
      [ "cohorts", s[:cohort].id ],
      [ "curricula", s[:curriculum].id ],
      [ "messages", s[:message].id ],
      [ "workspaces", s[:channel].workspace_id ]
    ], remaining.order(:table_name).pluck(:table_name, :row_id)
    # The blocked summary counts independent blockers. With #466, the channel
    # reverses in the workspace batch and is counted as a separate unstamped row.
    remaining_count = remaining.count
    assert_equal remaining_count, unstamp(first, apply: true).run[:summary][:unstamped]
    assert_empty remaining
    assert_nil s[:message].reload.school_id
    assert_nil s[:curriculum].reload.school_id
  end

  test "a pending deletion whose encoded parent stays NULL is not stamped" do
    foreign_block = @seed[:foreign_module].lessons.create!(title: "Other lesson", lesson_type: :exercise, position: 0, release_day: 0)
      .content_blocks.create!(block_type: :text, title: "Other", body: "b", position: 0)
    key = PendingS3Deletion.create!(key: "content_videos/block_#{foreign_block.id}/abc/video.mp4", reason: "test", next_attempt_at: Time.current)

    dry = stamp.run[:tables].index_by { |row| row[:table] }.fetch("pending_s3_deletions")
    applied = stamp(apply: true).run[:tables].index_by { |row| row[:table] }.fetch("pending_s3_deletions")

    assert_nil foreign_block.reload.school_id
    assert_nil key.reload.school_id
    assert_equal({ "storage_owner_unresolved" => 1 }, dry[:skipped])
    assert_equal dry[:skipped], applied[:skipped]
  end

  test "a flag-off package re-import after stamping updates the stamped curriculum" do
    importer = CoursePackageImporter.new(package)
    curriculum_id = importer.call[:curriculum_id]
    stamp(apply: true).run
    assert_equal School::CSG_ID, Curriculum.find(curriculum_id).school_id

    assert_no_difference "Curriculum.count" do
      assert_equal curriculum_id, CoursePackageImporter.new(package).call[:curriculum_id]
    end
  end

  test "a flag-off import refuses a package key held by both a NULL and a CSG curriculum" do
    key = package.fetch("key")
    Curriculum.create!(name: "Legacy draft", course_package_key: key)
    csg = Curriculum.create!(name: "CSG draft", course_package_key: "temp-#{key}")
    Curriculum.where(id: csg.id).update_all(school_id: School::CSG_ID, course_package_key: key)

    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(package).preview }
    assert_no_difference "Curriculum.count" do
      assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(package).call }
    end
  end

  test "a NULL curriculum whose package key a CSG curriculum already holds is reported" do
    stamped = Curriculum.create!(name: "Package A", course_package_key: "pkg-a")
    Curriculum.where(id: stamped.id).update_all(school_id: School::CSG_ID)
    duplicate = Curriculum.create!(name: "Package A again", course_package_key: "pkg-a")

    tables = stamp(apply: true).run[:tables].index_by { |row| row[:table] }

    assert_nil duplicate.reload.school_id
    assert_equal({ "package_key_conflict" => 1 }, tables.fetch("curricula")[:skipped])
  end

  test "notifications about school-less records resolve their owner through the cohort or are reported" do
    s = @seed
    connection = ActiveRecord::Base.connection
    other_cohort = Cohort.where(school_id: s[:other].id).first
    purchase = connection.select_value(<<~SQL)
      INSERT INTO course_purchases (cohort_id, user_id, stripe_price_id, created_at, updated_at)
      VALUES (#{other_cohort.id}, #{s[:student].id}, 'price_other', now(), now()) RETURNING id
    SQL
    now = Time.current
    about_purchase, unknown = Notification.insert_all!([
      { user_id: s[:admin].id, notifiable_type: "CoursePurchase", notifiable_id: purchase, notification_type: 11,
        title: "Purchase", body: "b", path: "/admin", created_at: now, updated_at: now },
      { user_id: s[:admin].id, notifiable_type: "DataDeletionRequest", notifiable_id: 1, notification_type: 5,
        title: "x", body: "y", path: "/admin", created_at: now, updated_at: now }
    ], returning: :id).rows.flatten.map { |id| Notification.find(id) }

    reasons = stamp(apply: true).run[:tables].find { |row| row[:table] == "notifications" }[:skipped].keys

    assert_nil about_purchase.reload.school_id
    assert(reasons.any? { |reason| reason.match?(/\A(foreign_parent:cohorts|parent_unstamped:course_purchases)\z/) }, reasons.inspect)
    assert_nil unknown.reload.school_id
    assert_includes reasons, "polymorphic_owner_unknown:DataDeletionRequest"
  end

  test "rollback preflight names rows the app stamped after the run" do
    result = stamp(apply: true).run
    later = @seed[:curriculum].reload.modules.create!(name: "Week two", position: 1)
    assert_equal School::CSG_ID, later.reload.school_id, "CurriculumOwnership stamps it under the stamped curriculum"

    output = StringIO.new
    LegacyOwnershipUnstamp.new(run_id: result[:summary][:run_id], output: output, allow_open_transaction: true).run
    blocker = output.string.lines.map { |line| JSON.parse(line) }.find { |line| line["event"] == "out_of_ledger_blocker" && line["child_table"] == "modules" }
    assert_equal [ later.id ], blocker["sample_ids"]
    assert_match(/CurriculumOwnership/, blocker["source"])
    assert_raises(LegacyOwnershipUnstamp::Refused) { unstamp(result, apply: true).run }
    assert_equal School::CSG_ID, @seed[:curriculum].reload.school_id, "nothing reversed after a refused preflight"
  end

  test "a content redirect whose target was deleted stamps without a typed target" do
    s = @seed
    copy = CurriculumCopy.create!(cohort: s[:cohort], source_curriculum: s[:curriculum], copy_curriculum: s[:curriculum], created_by: s[:admin])
    redirect = ContentRedirect.create!(curriculum_copy: copy, cohort: s[:cohort], record_type: "Lesson", old_id: s[:lesson].id + 2000,
      new_id: s[:lesson].id)
    ContentRedirect.where(id: redirect.id).update_all(new_id: s[:lesson].id + 999_999)

    tables = stamp(apply: true).run[:tables].index_by { |row| row[:table] }

    assert_equal [ 1, nil ], redirect.reload.slice(:school_id, :new_lesson_id).values
    assert_equal({}, tables.fetch("content_redirects")[:skipped])
  end

  test "a rerun is idempotent and resumes only rows still NULL" do
    first = stamp(apply: true).run
    after_first = snapshot
    second = stamp(apply: true).run

    assert_operator first[:summary][:stamped], :>, 0
    assert_equal 0, second[:summary][:stamped]
    assert_equal first[:summary][:skipped], second[:summary][:skipped]
    assert_equal after_first, snapshot
    assert_equal 0, stamp.run[:summary][:would_stamp]
  end

  test "small batches give the same result as one batch" do
    result = stamp(apply: true, batch_size: 1).run
    assert_operator result[:summary][:stamped], :>, 20
    assert_equal 0, stamp.run[:summary][:would_stamp]
  end

  test "rollback restores exactly what the run stamped, once" do
    stamped_by_other = Curriculum.create!(name: "Stamped elsewhere", status: :active)
    Curriculum.where(id: stamped_by_other.id).update_all(school_id: School::CSG_ID)
    before = snapshot
    updated_before = updated_at_snapshot
    result = stamp(apply: true).run

    stamped = snapshot
    dry = unstamp(result).run
    assert_equal result[:summary][:stamped], dry[:summary][:would_unstamp]
    assert_equal stamped, snapshot, "the dry run unstamps nothing"

    applied = unstamp(result, apply: true).run
    assert_equal result[:summary][:stamped], applied[:summary][:unstamped]
    assert_equal 0, applied[:summary][:blocked]
    assert_equal before, snapshot
    assert_equal School::CSG_ID, stamped_by_other.reload.school_id, "rows outside the run stay stamped"
    assert_equal updated_before, updated_at_snapshot

    # A later run restamps the rows; replaying the first rollback must not undo it.
    second = stamp(apply: true).run
    assert_equal result[:summary][:stamped], second[:summary][:stamped]
    assert_equal 0, unstamp(result, apply: true).run[:summary][:unstamped]
    assert_equal stamped, snapshot
  end

  test "apply refuses without confirmation, inside a transaction, with activation on, or while another run is running" do
    assert_raises(LegacyOwnershipStamp::Refused) { LegacyOwnershipStamp.new(apply: true, output: StringIO.new).run }
    error = assert_raises(LegacyOwnershipStamp::Refused) do
      LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION, output: StringIO.new).run
    end
    assert_match(/outside any transaction/, error.message)

    OwnershipStampLedger.start!(ActiveRecord::Base.connection, run_id: "crashed-run", kind: "stamp")
    error = assert_raises(OwnershipStampLedger::Refused) { stamp(apply: true).run }
    assert_match(/TAKEOVER_RUN=crashed-run/, error.message)
    assert_nil @seed[:curriculum].reload.school_id
    LegacyOwnershipStamp.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION, takeover: "crashed-run",
      output: StringIO.new, allow_open_transaction: true).run
    assert_equal 1, @seed[:curriculum].reload.school_id

    assert_raises(LegacyOwnershipUnstamp::Refused) { LegacyOwnershipUnstamp.new(run_id: "no-such-run", output: StringIO.new).run }
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    assert_raises(LegacyOwnershipStamp::Refused) { stamp.run }
  ensure
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
  end

  test "validate plan pre-checks leave the caller's statement timeout alone" do
    connection = ActiveRecord::Base.connection
    connection.execute("SET LOCAL statement_timeout = '45s'")

    OwnershipValidatePlan.new.blocker_counts

    assert_equal "45s", connection.select_value("SHOW statement_timeout")
  end

  test "APPLY refuses until #472's SchoolOwnership helper is deployed; the dry run still reports" do
    without_helper = Class.new(LegacyOwnershipStamp) { define_method(:legacy_scope_ready?) { false } }

    error = assert_raises(LegacyOwnershipStamp::Refused) do
      without_helper.new(apply: true, confirm: LegacyOwnershipStamp::CONFIRMATION, output: StringIO.new, allow_open_transaction: true).run
    end
    assert_match(/#472/, error.message)
    assert_nil @seed[:curriculum].reload.school_id
    assert_operator without_helper.new(output: StringIO.new).run[:summary][:would_stamp], :>, 0
  end

  test "the #472 gate looks up the real helper: missing, partial and complete" do
    assert_equal "SchoolOwnership", LegacyOwnershipStamp::LEGACY_SCOPE_HELPER
    assert_equal %i[legacy_ids_for same_school?], LegacyOwnershipStamp::LEGACY_SCOPE_METHODS
    skip_flag = LegacyOwnershipStamp.skip_legacy_scope_gate_in_tests
    LegacyOwnershipStamp.skip_legacy_scope_gate_in_tests = false
    Object.const_set(:LegacyScopeProbePartial, Module.new { def self.legacy_ids_for(_) = [] })
    Object.const_set(:LegacyScopeProbeFull, Module.new do
      def self.legacy_ids_for(_) = []
      def self.same_school?(_, _) = true
    end)

    LegacyOwnershipStamp.legacy_scope_helper_name = "LegacyScopeProbeMissing"
    assert_not LegacyOwnershipStamp.legacy_scope_ready?, "undefined helper"
    error = assert_raises(LegacyOwnershipStamp::Refused) { stamp(apply: true).run }
    assert_match(/#472/, error.message)

    LegacyOwnershipStamp.legacy_scope_helper_name = "LegacyScopeProbePartial"
    assert_not LegacyOwnershipStamp.legacy_scope_ready?, "helper without same_school?"
    assert_raises(LegacyOwnershipStamp::Refused) { stamp(apply: true).run }
    assert_nil @seed[:curriculum].reload.school_id

    LegacyOwnershipStamp.legacy_scope_helper_name = "LegacyScopeProbeFull"
    assert LegacyOwnershipStamp.legacy_scope_ready?, "helper with both methods"
    stamp(apply: true).run
    assert_equal School::CSG_ID, @seed[:curriculum].reload.school_id

    # The default name is #472's module: ready exactly when it is loaded.
    LegacyOwnershipStamp.legacy_scope_helper_name = nil
    assert_equal !"SchoolOwnership".safe_constantize.nil?, LegacyOwnershipStamp.legacy_scope_ready?
  ensure
    LegacyOwnershipStamp.skip_legacy_scope_gate_in_tests = skip_flag
    LegacyOwnershipStamp.legacy_scope_helper_name = nil
    %i[LegacyScopeProbePartial LegacyScopeProbeFull].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name, false) }
  end

  test "rollback keeps a cohort a later run's notification reaches through a cohort-owned target" do
    s = @seed
    assert_includes LegacyOwnershipStamp.cohort_owned_types.map(&:first), "ActivityEvent"
    first = stamp(apply: true).run
    now = Time.current
    event_id = ActivityEvent.insert_all!([ { actor_id: s[:student].id, subject_user_id: s[:student].id, cohort_id: s[:cohort].id,
      event_type: "lesson_completed", created_at: now } ], returning: :id).rows.flatten.first
    notification_id = Notification.insert_all!([ { user_id: s[:admin].id, notifiable_type: "ActivityEvent", notifiable_id: event_id,
      notification_type: 5, title: "Activity", body: "b", path: "/admin", created_at: now, updated_at: now } ], returning: :id).rows.flatten.first
    second = stamp(apply: true).run
    assert_equal School::CSG_ID, Notification.find(notification_id).school_id, "the cohort-owned target resolved to CSG"

    output = StringIO.new
    LegacyOwnershipUnstamp.new(run_id: first[:summary][:run_id], output: output, allow_open_transaction: true).run
    blockers = output.string.lines.map { |line| JSON.parse(line) }.select { |line| line["event"] == "out_of_ledger_blocker" }
    assert(blockers.any? { |b| b["child_table"] == "notifications" && b["parent_table"] == "cohorts" && b["via"].include?("activity_events") }, blockers.inspect)
    assert_raises(LegacyOwnershipUnstamp::Refused) { unstamp(first, apply: true).run }

    partial = unstamp(first, apply: true, allow_partial: true).run
    cohorts = partial[:tables].find { |row| row[:table] == "cohorts" }
    assert_equal "referenced_by:notifications.notifiable_id(activity_events.cohort_id)", cohorts[:blocked][s[:cohort].id]
    assert_equal School::CSG_ID, s[:cohort].reload.school_id

    unstamp(second, apply: true).run
    unstamp(first, apply: true).run
    assert_nil s[:cohort].reload.school_id
  end

  test "dry runs leave the caller's transaction timeouts alone" do
    applied = stamp(apply: true).run
    connection = ActiveRecord::Base.connection
    connection.execute("SET LOCAL lock_timeout = '7s'")
    connection.execute("SET LOCAL statement_timeout = '45s'")

    stamp.run
    unstamp(applied).run

    assert_equal %w[7s 45s], [ connection.select_value("SHOW lock_timeout"), connection.select_value("SHOW statement_timeout") ]
  end

  test "the notifications pass leaves unsettled pending pushes for #465's settlement" do
    pending = @seed[:announcement].reload
    notice = Notification.where(notifiable: pending, user: @seed[:student]).sole
    Object.const_set(:PushSettlementProbe, Module.new do
      define_singleton_method(:pending) { Notification.where(id: notice.id) }
      define_singleton_method(:unsettled) { |scope| scope.where(school_id: nil) }
    end)
    LegacyOwnershipStamp.push_settlement_name = "PushSettlementProbe"

    dry = stamp.run[:tables].find { |row| row[:table] == "notifications" }
    applied = stamp(apply: true).run[:tables].find { |row| row[:table] == "notifications" }

    assert_equal({ "pending_push_unsettled" => 1 }, applied[:skipped].slice("pending_push_unsettled"))
    assert_equal dry.slice(:stamped, :skipped), applied.slice(:stamped, :skipped)
    assert_nil notice.reload.school_id, "left NULL for the settlement step"
    assert_equal School::CSG_ID, @seed[:announcement].reload.school_id, "its source is stamped first"

    # After settlement stamps it, a rerun has nothing left to skip.
    Notification.where(id: notice.id).update_all(school_id: School::CSG_ID)
    rerun = stamp(apply: true).run[:tables].find { |row| row[:table] == "notifications" }
    assert_nil rerun[:skipped]["pending_push_unsettled"]
  ensure
    LegacyOwnershipStamp.push_settlement_name = nil
    Object.send(:remove_const, :PushSettlementProbe) if Object.const_defined?(:PushSettlementProbe, false)
  end

  test "a push #465 retired (still NULL, no longer unsettled) is stamped on the second run" do
    notice = Notification.where(notifiable: @seed[:announcement], user: @seed[:student]).sole
    retired = Set.new
    Object.const_set(:PushSettlementProbe, Module.new do
      define_singleton_method(:pending) { Notification.where(id: notice.id) }
      # Like #465: unsettled excludes rows that carry a retirement reason.
      define_singleton_method(:unsettled) { |scope| scope.where(school_id: nil).where.not(id: retired.to_a) }
    end)
    LegacyOwnershipStamp.push_settlement_name = "PushSettlementProbe"

    first = stamp(apply: true).run[:tables].find { |row| row[:table] == "notifications" }
    assert_equal 1, first[:skipped]["pending_push_unsettled"]
    assert_nil notice.reload.school_id

    retired << notice.id # #465 retires it: school_id stays NULL, the reason blocks delivery.
    second = stamp(apply: true).run[:tables].find { |row| row[:table] == "notifications" }
    assert_nil second[:skipped]["pending_push_unsettled"]
    assert_equal School::CSG_ID, notice.reload.school_id
  ensure
    LegacyOwnershipStamp.push_settlement_name = nil
    Object.send(:remove_const, :PushSettlementProbe) if Object.const_defined?(:PushSettlementProbe, false)
  end

  test "APPLY refuses until #465's settlement is loaded; the dry run says the check is unavailable" do
    flag = LegacyOwnershipStamp.skip_push_settlement_gate_in_tests
    LegacyOwnershipStamp.skip_push_settlement_gate_in_tests = false
    LegacyOwnershipStamp.push_settlement_name = "PushSettlementProbeMissing"

    error = assert_raises(LegacyOwnershipStamp::Refused) { stamp(apply: true).run }
    assert_match(/#465/, error.message)
    output = StringIO.new
    LegacyOwnershipStamp.new(output: output).run
    assert_includes output.string, '"pending_push_check":"unavailable_until_465"'
    assert_nil @seed[:curriculum].reload.school_id

    LegacyOwnershipStamp.push_settlement_name = nil
    # The names #465 must keep: its class and the two class methods the stamp calls.
    assert_equal "LegacyPushSettlement", LegacyOwnershipStamp::PUSH_SETTLEMENT
    assert_equal "LegacyPushSettlement", LegacyOwnershipStamp.push_settlement_name
    assert_equal %w[pending unsettled], LegacyOwnershipStamp::PUSH_SETTLEMENT_METHODS.map(&:to_s)
    settlement = "LegacyPushSettlement".safe_constantize
    if settlement
      assert(LegacyOwnershipStamp::PUSH_SETTLEMENT_METHODS.all? { |method| settlement.respond_to?(method) },
        "#465 renamed LegacyPushSettlement.pending or .unsettled")
      assert LegacyOwnershipStamp.push_settlement_ready?
    else
      assert_not LegacyOwnershipStamp.push_settlement_ready?
    end
  ensure
    LegacyOwnershipStamp.skip_push_settlement_gate_in_tests = flag
    LegacyOwnershipStamp.push_settlement_name = nil
  end

  test "the validate plan lists every NOT VALID constraint with a pre-check that finds violations" do
    plan = OwnershipValidatePlan.new.plan
    assert_equal ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM pg_constraint WHERE NOT convalidated AND connamespace = 'public'::regnamespace"
    ).to_i, plan.size
    assert_equal "curricula", plan.first[:table]

    # NOT VALID constraints still reject new violations; recreate the
    # pre-existing-row case by re-adding the key after the write.
    connection = ActiveRecord::Base.connection
    connection.execute("ALTER TABLE lessons DROP CONSTRAINT fk_lessons_module_school")
    Lesson.where(id: @seed[:lesson].id).update_all(school_id: @seed[:other].id, curriculum_id: @seed[:curriculum].id)
    connection.execute(<<~SQL)
      ALTER TABLE lessons ADD CONSTRAINT fk_lessons_module_school FOREIGN KEY (school_id, curriculum_id, module_id)
      REFERENCES modules (school_id, curriculum_id, id) NOT VALID
    SQL
    counts = OwnershipValidatePlan.new.blocker_counts
    assert_equal 1, counts.dig("lessons", "fk_lessons_module_school")
  end
end
