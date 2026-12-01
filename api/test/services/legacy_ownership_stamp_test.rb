require "test_helper"
require_relative "../support/legacy_ownership_seed"

class LegacyOwnershipStampTest < ActiveSupport::TestCase
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @dir = Dir.mktmpdir("ownership-stamp")
    @seed = LegacyOwnershipSeed.build
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    FileUtils.remove_entry(@dir) if @dir
  end

  test "every nullable school_id table is covered and ownership foreign keys point at earlier tables" do
    connection = ActiveRecord::Base.connection
    nullable = connection.select_values(<<~SQL).sort
      SELECT table_name FROM information_schema.columns
      WHERE table_schema = 'public' AND column_name = 'school_id' AND is_nullable = 'YES'
    SQL
    assert_equal nullable, LegacyOwnershipStamp.present_specs.map(&:table).sort

    order = LegacyOwnershipStamp::TABLES.each_with_index.to_h { |spec, index| [ spec.table, index ] }
    OwnershipValidatePlan.foreign_keys(connection).each do |fk|
      next unless order.key?(fk[:table_name]) && order.key?(fk[:parent]) && fk[:columns].include?("school_id")

      assert_operator order.fetch(fk[:parent]), :<=, order.fetch(fk[:table_name]),
        "#{fk[:name]}: #{fk[:parent]} must be stamped before #{fk[:table_name]}"
    end
  end

  test "a dry run writes nothing and reports what an apply would do" do
    before = snapshot
    result = stamp.run

    assert_equal before, snapshot
    assert_empty Dir.children(@dir), "a dry run writes no ledger"
    assert_equal "dry_run", result[:summary][:mode]
    assert_operator result[:summary][:would_stamp], :>, 20
    applied = stamp(apply: true).run
    assert_equal result[:summary][:would_stamp], applied[:summary][:stamped]
    assert_equal result[:summary][:skipped], applied[:summary][:skipped]
  end

  test "apply stamps legacy rows parent before child with derived keys and leaves updated_at alone" do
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
    assert_equal updated_before, updated_at_snapshot, "update_all never touches updated_at"

    ledger = ledger_lines(result)
    tables = ledger.select { |line| line["status"] == "pending" }.map { |line| line["table"] }
    order = LegacyOwnershipStamp::TABLES.map(&:table)
    assert_equal tables.sort_by { |table| order.index(table) }, tables, "batches run parent before child"
    assert_includes tables, "curricula"
    assert_includes tables, "submission_criterion_results"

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
    foreign_message = Channel.find_by!(cohort_id: Cohort.where(school_id: s[:other].id).select(:id))
    connection.execute(<<~SQL)
      UPDATE workspaces SET school_id = #{s[:other].id} WHERE cohort_id IN (SELECT id FROM cohorts WHERE school_id = #{s[:other].id});
      UPDATE channels SET school_id = #{s[:other].id} WHERE id = #{foreign_message.id};
    SQL
    other_message_id = connection.select_value(<<~SQL)
      INSERT INTO messages (channel_id, author_id, body, school_id, created_at, updated_at)
      VALUES (#{foreign_message.id}, #{s[:outsider].id}, 'hi', #{s[:other].id}, now(), now()) RETURNING id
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
    assert_equal 0, stamp.run[:tables].count { |row| %w[content_reports course_purchases].include?(row[:table]) },
      "before #459 and #456 the tables are skipped"

    # The columns and keys #459 and #456 add.
    connection.execute(<<~SQL)
      ALTER TABLE content_reports ADD COLUMN school_id bigint;
      ALTER TABLE content_reports ADD CONSTRAINT fk_content_reports_school FOREIGN KEY (school_id) REFERENCES schools (id) NOT VALID;
      ALTER TABLE content_reports ADD CONSTRAINT fk_content_reports_message_school FOREIGN KEY (school_id, message_id)
        REFERENCES messages (school_id, id) NOT VALID;
      ALTER TABLE course_purchases ADD COLUMN school_id bigint;
      ALTER TABLE course_purchases ADD CONSTRAINT fk_course_purchases_school FOREIGN KEY (school_id) REFERENCES schools (id) NOT VALID;
    SQL
    result = stamp(apply: true).run
    tables = result[:tables].index_by { |row| row[:table] }

    assert_equal [ 1, nil, 1 ], reports.map { |id| connection.select_value("SELECT school_id FROM content_reports WHERE id = #{id}") }
    assert_equal({ "foreign_parent:messages" => 1 }, tables.fetch("content_reports")[:skipped])
    assert_equal 1, connection.select_value("SELECT school_id FROM course_purchases WHERE id = #{purchase}")
    assert_equal({}, OwnershipValidatePlan.new.blocker_counts)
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
    assert_operator ledger_lines(result).count { |line| line["status"] == "committed" }, :>, 20
    assert_equal 0, stamp.run[:summary][:would_stamp]
  end

  test "rollback restores exactly what the run stamped" do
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
    assert_equal before, snapshot
    assert_equal School::CSG_ID, stamped_by_other.reload.school_id, "rows outside the ledger stay stamped"
    assert_equal updated_before, updated_at_snapshot
    assert_equal 0, unstamp(result, apply: true).run[:summary][:unstamped], "rollback is idempotent"
  end

  test "rollback skips batches without a committed line" do
    result = stamp(apply: true).run
    path = result[:summary][:ledger]
    lines = File.readlines(path)
    curricula_seq = JSON.parse(lines.find { |line| line.include?('"table":"curricula"') })["seq"]
    File.write(path, lines.reject { |line| line.include?("\"status\":\"committed\",\"run_id\":\"#{result[:summary][:run_id]}\",\"seq\":#{curricula_seq}}") }.join)

    output = StringIO.new
    LegacyOwnershipUnstamp.new(ledger_path: path, apply: true, confirm: LegacyOwnershipUnstamp::CONFIRMATION, output: output).run

    assert_equal 1, @seed[:curriculum].reload.school_id, "an unconfirmed batch is reported, never reversed"
    assert_nil @seed[:cohort].reload.school_id
    assert_includes output.string, "unconfirmed_batch"
  end

  test "apply refuses without confirmation, with activation on, or with an existing ledger" do
    assert_raises(LegacyOwnershipStamp::Refused) { LegacyOwnershipStamp.new(apply: true, output: StringIO.new).run }
    existing = File.join(@dir, "existing.jsonl")
    File.write(existing, "")
    assert_raises(LegacyOwnershipStamp::Refused) { stamp(apply: true, ledger_path: existing).run }
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    assert_raises(LegacyOwnershipStamp::Refused) { stamp.run }
    assert_raises(LegacyOwnershipUnstamp::Refused) { LegacyOwnershipUnstamp.new(ledger_path: existing, output: StringIO.new).run }
  ensure
    ENV.delete("ACTIVE_SCHOOL_SLUGS")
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

  private

  def stamp(apply: false, batch_size: LegacyOwnershipStamp::BATCH_SIZE, ledger_path: nil)
    LegacyOwnershipStamp.new(apply: apply, confirm: (LegacyOwnershipStamp::CONFIRMATION if apply), batch_size: batch_size,
      ledger_path: ledger_path || File.join(@dir, "stamp-#{SecureRandom.hex(4)}.jsonl"), output: StringIO.new)
  end

  def unstamp(result, apply: false)
    LegacyOwnershipUnstamp.new(ledger_path: result[:summary][:ledger], apply: apply,
      confirm: (LegacyOwnershipUnstamp::CONFIRMATION if apply), output: StringIO.new)
  end

  def ledger_lines(result) = File.readlines(result[:summary][:ledger]).map { |line| JSON.parse(line) }

  def snapshot
    LegacyOwnershipStamp.present_specs.to_h do |spec|
      columns = [ "id", "school_id", *spec.keys.keys ]
      [ spec.table, ActiveRecord::Base.connection.select_rows(
        "SELECT #{columns.join(', ')} FROM #{spec.table} ORDER BY id"
      ) ]
    end
  end

  def updated_at_snapshot
    LegacyOwnershipStamp.present_specs.select { |spec| ActiveRecord::Base.connection.column_exists?(spec.table, :updated_at) }.to_h do |spec|
      [ spec.table, ActiveRecord::Base.connection.select_rows("SELECT id, updated_at FROM #{spec.table} ORDER BY id") ]
    end
  end
end
