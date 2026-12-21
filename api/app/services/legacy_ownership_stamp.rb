# Stamp legacy (NULL school_id) rows with CSG's school ID, parents before
# children, so the NOT VALID ownership constraints can be validated and later
# tightened. Dry run by default; APPLY writes in short, batched transactions
# and records every stamped row in ownership_stamp_entries in the same
# transaction, which LegacyOwnershipUnstamp reverses by run.
#
# A NULL row is stamped only when the stamped row would satisfy every
# ownership foreign key and CHECK on its table. The task reads those from
# pg_constraint, so a constraint added later is checked without code changes.
# Owner edges with no composite key (polymorphic parents, cursors, storage
# keys) are checked explicitly. Rows under another school's parent, rows
# whose parent was skipped, rows whose user has no CSG membership and rows
# that would break a CHECK are reported with the reason and left NULL.
#
# Production safety: one transaction per batch of at most BATCH_SIZE rows,
# with SET LOCAL lock and statement timeouts, one running apply at a time
# (ownership_stamp_runs), no session state (PgBouncer transaction pooling) and
# plain UPDATEs that never touch updated_at. Only NULL school_id rows are
# written. A rerun finds only rows still NULL, so it is resumable and stamps
# nothing new once complete.
class LegacyOwnershipStamp
  class Refused < StandardError; end

  CONFIRMATION = "stamp-legacy-ownership".freeze
  BATCH_SIZE = 1_000
  MAX_BATCH_SIZE = 5_000
  LOCK_TIMEOUT = "2s".freeze
  STATEMENT_TIMEOUT = "30s".freeze
  ADVISORY_LOCK_KEY = 1_983_147_611
  SAMPLE_IDS = 20
  CSG_ID = School::CSG_ID

  Spec = Data.define(:table, :keys, :owners, :polymorphic, :conditions, :storage_key)

  def self.spec(table, keys: {}, owners: {}, polymorphic: {}, conditions: {}, storage_key: nil)
    Spec.new(table: table.to_s, keys: keys.transform_keys(&:to_s), owners: owners.transform_keys(&:to_s).transform_values(&:to_s),
      polymorphic: polymorphic.transform_keys(&:to_s).transform_values(&:to_s), conditions: conditions.transform_keys(&:to_s),
      storage_key: storage_key&.to_s)
  end

  # Native-column derivations of the checked ownership keys. `%{t}` is the row
  # being stamped. They mirror the model callbacks in TeachingSpineOwnership,
  # CurriculumOwnership, LearnerWorkOwnership and the per-model derive methods.
  COHORT_CURRICULUM = "(SELECT stamp_c.curriculum_id FROM cohorts stamp_c WHERE stamp_c.id = %{t}.cohort_id)".freeze
  ENROLLMENT_CURRICULUM = "(SELECT stamp_c.curriculum_id FROM enrollments stamp_e " \
    "JOIN cohorts stamp_c ON stamp_c.id = stamp_e.cohort_id WHERE stamp_e.id = %{t}.enrollment_id)".freeze
  MODULE_CURRICULUM = "(SELECT stamp_m.curriculum_id FROM modules stamp_m WHERE stamp_m.id = %{t}.module_id)".freeze
  LESSON_CURRICULUM = "(SELECT stamp_m.curriculum_id FROM lessons stamp_l " \
    "JOIN modules stamp_m ON stamp_m.id = stamp_l.module_id WHERE stamp_l.id = %{t}.lesson_id)".freeze
  BLOCK_CURRICULUM = "(SELECT stamp_m.curriculum_id FROM content_blocks stamp_b " \
    "JOIN lessons stamp_l ON stamp_l.id = stamp_b.lesson_id JOIN modules stamp_m ON stamp_m.id = stamp_l.module_id " \
    "WHERE stamp_b.id = %{t}.content_block_id)".freeze
  CHECK_CURRICULUM = "(SELECT stamp_m.curriculum_id FROM knowledge_checks stamp_k " \
    "JOIN content_blocks stamp_b ON stamp_b.id = stamp_k.content_block_id JOIN lessons stamp_l ON stamp_l.id = stamp_b.lesson_id " \
    "JOIN modules stamp_m ON stamp_m.id = stamp_l.module_id WHERE stamp_k.id = %{t}.knowledge_check_id)".freeze
  RUBRIC_CURRICULUM = "(SELECT stamp_r.curriculum_id FROM rubrics stamp_r WHERE stamp_r.id = %{t}.rubric_id)".freeze
  RECORDING_COHORT = "(SELECT stamp_rec.cohort_id FROM recordings stamp_rec WHERE stamp_rec.id = %{t}.recording_id)".freeze
  RECORDING_CURRICULUM = "(SELECT stamp_c.curriculum_id FROM recordings stamp_rec " \
    "JOIN cohorts stamp_c ON stamp_c.id = stamp_rec.cohort_id WHERE stamp_rec.id = %{t}.recording_id)".freeze
  # The rubric a legacy submission was graded on: the one rubric its recorded
  # criteria belong to. NULL when it has no criterion results; a submission
  # whose results span rubrics is reported (ambiguous_rubric), not stamped.
  SUBMISSION_RUBRIC = "(SELECT CASE WHEN count(DISTINCT stamp_rc.rubric_id) = 1 THEN min(stamp_rc.rubric_id) END " \
    "FROM submission_criterion_results stamp_scr JOIN rubric_criteria stamp_rc ON stamp_rc.id = stamp_scr.rubric_criterion_id " \
    "WHERE stamp_scr.submission_id = %{t}.id)".freeze
  RESULT_RUBRIC = "(SELECT stamp_rc.rubric_id FROM rubric_criteria stamp_rc WHERE stamp_rc.id = %{t}.rubric_criterion_id)".freeze
  AMBIGUOUS_RUBRIC = "(SELECT count(DISTINCT stamp_rc.rubric_id) FROM submission_criterion_results stamp_scr " \
    "JOIN rubric_criteria stamp_rc ON stamp_rc.id = stamp_scr.rubric_criterion_id WHERE stamp_scr.submission_id = %{t}.id) > 1".freeze

  # Only when the target still exists: detach_content_redirects clears the
  # typed column when a target is deleted, and a stale new_id would break the
  # typed foreign key.
  REDIRECT_TARGETS = {
    "CurriculumModule" => "modules", "Lesson" => "lessons",
    "ContentBlock" => "content_blocks", "KnowledgeCheck" => "knowledge_checks"
  }.freeze

  def self.typed_redirect(record_type)
    "CASE WHEN %{t}.record_type = '#{record_type}' AND EXISTS (SELECT 1 FROM #{REDIRECT_TARGETS.fetch(record_type)} stamp_rt " \
      "WHERE stamp_rt.id = %{t}.new_id) THEN %{t}.new_id END"
  end

  # Parents before children. The order test checks every ownership foreign key
  # points at an earlier (or the same) table; owner edges are listed after
  # their parents too.
  TABLES = [
    # Flag off, a package key is one curriculum across NULL and CSG.
    spec(:curricula, conditions: { package_key_conflict:
      "%{t}.course_package_key IS NOT NULL AND EXISTS (SELECT 1 FROM curricula stamp_pk " \
      "WHERE stamp_pk.course_package_key = %{t}.course_package_key AND stamp_pk.id <> %{t}.id " \
      "AND (stamp_pk.school_id IS NULL OR stamp_pk.school_id = #{School::CSG_ID}))" }),
    spec(:cohorts),
    spec(:modules),
    spec(:rubrics),
    spec(:learning_objectives),
    spec(:curriculum_resources),
    spec(:curriculum_files),
    spec(:lessons, keys: { curriculum_id: MODULE_CURRICULUM }),
    spec(:content_blocks, keys: { curriculum_id: LESSON_CURRICULUM }),
    spec(:rubric_criteria, keys: { curriculum_id: RUBRIC_CURRICULUM }),
    spec(:knowledge_checks, keys: { curriculum_id: BLOCK_CURRICULUM }),
    spec(:objective_alignments, keys: { curriculum_id: LESSON_CURRICULUM }),
    spec(:exercise_check_policies, keys: { curriculum_id: BLOCK_CURRICULUM }),
    spec(:enrollments, keys: { curriculum_id: COHORT_CURRICULUM }),
    spec(:cohort_instructor_assignments),
    spec(:cohort_module_schedules, keys: { curriculum_id: COHORT_CURRICULUM }),
    spec(:cohort_module_submission_windows, keys: { curriculum_id: COHORT_CURRICULUM }),
    spec(:module_assignments, keys: { curriculum_id: ENROLLMENT_CURRICULUM }),
    spec(:lesson_assignments, keys: { curriculum_id: ENROLLMENT_CURRICULUM }),
    spec(:curriculum_copies),
    # MovedContent reads the typed target column once activated.
    spec(:content_redirects, keys: {
      destination_curriculum_id:
        "(SELECT stamp_cc.copy_curriculum_id FROM curriculum_copies stamp_cc WHERE stamp_cc.id = %{t}.curriculum_copy_id)",
      new_module_id: typed_redirect("CurriculumModule"),
      new_lesson_id: typed_redirect("Lesson"),
      new_content_block_id: typed_redirect("ContentBlock"),
      new_knowledge_check_id: typed_redirect("KnowledgeCheck")
    }),
    spec(:authoring_clones, polymorphic: { record_id: :record_type }),
    spec(:cohort_files, keys: { curriculum_id: "CASE WHEN %{t}.source_curriculum_file_id IS NOT NULL THEN #{COHORT_CURRICULUM} END" }),
    spec(:cohort_file_versions),
    spec(:cohort_doc_revisions),
    spec(:cohort_file_comments),
    spec(:recordings),
    spec(:lesson_recordings, keys: { cohort_id: RECORDING_COHORT, curriculum_id: RECORDING_CURRICULUM }),
    spec(:watch_progresses),
    spec(:submissions, keys: { curriculum_id: "COALESCE(#{ENROLLMENT_CURRICULUM}, #{BLOCK_CURRICULUM})", rubric_id: SUBMISSION_RUBRIC },
      conditions: { ambiguous_rubric: AMBIGUOUS_RUBRIC }),
    spec(:submission_criterion_results, keys: { rubric_id: RESULT_RUBRIC }),
    spec(:submission_audit_reviews, keys: { curriculum_id: BLOCK_CURRICULUM }),
    spec(:submission_grade_suggestions, keys: { curriculum_id: ENROLLMENT_CURRICULUM }),
    spec(:feedback_snippets),
    spec(:progresses, keys: { curriculum_id: "COALESCE(#{ENROLLMENT_CURRICULUM}, #{BLOCK_CURRICULUM})" }),
    spec(:knowledge_check_attempts, keys: { curriculum_id: "COALESCE(#{ENROLLMENT_CURRICULUM}, #{CHECK_CURRICULUM})" }),
    spec(:enrollment_restarts),
    spec(:learner_extensions, keys: { curriculum_id: ENROLLMENT_CURRICULUM }),
    spec(:learning_plans),
    spec(:learning_plan_revisions),
    spec(:learner_nudges),
    spec(:help_requests),
    spec(:help_request_replies),
    spec(:interventions),
    spec(:intervention_notes),
    spec(:recovery_plans),
    spec(:recovery_plan_check_ins),
    spec(:office_hours),
    spec(:private_meeting_configs),
    spec(:private_meeting_slots, keys: { cohort_id:
      "(SELECT stamp_pc.cohort_id FROM private_meeting_configs stamp_pc WHERE stamp_pc.id = %{t}.private_meeting_config_id)" }),
    spec(:private_meeting_bookings, owners: { private_meeting_slot_id: :private_meeting_slots }),
    spec(:private_meeting_booking_events),
    spec(:workspaces),
    spec(:workspace_memberships),
    spec(:channels),
    spec(:direct_conversations),
    spec(:agent_posting_tokens),
    spec(:cable_token_nonces),
    spec(:messages, polymorphic: { source_id: :source_type }),
    spec(:channel_read_states, owners: { last_read_message_id: :messages }),
    spec(:direct_conversation_members, owners: { last_read_message_id: :messages }),
    spec(:message_attachments),
    spec(:message_preferences, keys: {
      channel_id: "CASE WHEN %{t}.target_type = 'Channel' THEN %{t}.target_id END",
      direct_conversation_id: "CASE WHEN %{t}.target_type = 'DirectConversation' THEN %{t}.target_id END"
    }),
    spec(:message_reactions),
    spec(:announcements, owners: { cohort_id: :cohorts }),
    # #459 and #456 added these columns; a table is skipped wherever its column is absent.
    spec(:content_reports, owners: { message_id: :messages }),
    spec(:course_purchases, owners: { cohort_id: :cohorts }),
    spec(:course_payment_attempts, owners: { course_purchase_id: :course_purchases }),
    spec(:course_payment_events, owners: { course_purchase_id: :course_purchases }),
    spec(:feature_switch_changes, owners: { cohort_id: :cohorts }),
    spec(:school_settings),
    # Storage keys encode their owner; StorageGrant decides (storage_owner_conflict).
    spec(:pending_s3_deletions, storage_key: :key),
    # Last: a notification can point at any school-owned record.
    spec(:notifications, polymorphic: { notifiable_id: :notifiable_type })
  ].freeze


  # Constraint errors a single row can raise when the classifier missed a
  # case. Anything else (lock or statement timeout included) stops the run.
  ROW_REJECTIONS = [ ActiveRecord::InvalidForeignKey, ActiveRecord::CheckViolation,
                     ActiveRecord::RecordNotUnique, ActiveRecord::NotNullViolation ].freeze

  class BatchRejected < StandardError
    attr_reader :last_id

    def initialize(last_id)
      @last_id = last_id
      super("batch rejected through id #{last_id}")
    end
  end

  def self.specs_by_table = TABLES.index_by(&:table)

  # [type name, table] for every school-owned model a polymorphic column can name.
  def self.polymorphic_tables(connection = ActiveRecord::Base.connection)
    Rails.application.eager_load!
    tables = present_specs(connection).map(&:table).to_set
    ApplicationRecord.descendants.reject(&:abstract_class?).filter_map do |model|
      [ model.base_class.name, model.table_name ] if model == model.base_class && tables.include?(model.table_name)
    end.uniq.sort
  end

  Coupling = Data.define(:name, :child, :fk_column, :deferrable)

  # Incoming foreign keys whose referenced columns include a stored generated
  # column derived from school_id, e.g. #466's fk_channels_legacy_workspace:
  # an unowned channel must reference a workspace whose school_id is still
  # NULL. Stamping (or unstamping) the parent alone breaks such a key, so the
  # parent and its children change together in one transaction with the key
  # deferred. Read from pg_constraint, so nothing changes without the key.
  def self.coupled_children(connection, table)
    couplings(connection).fetch(table, [])
  end

  # {parent table => [Coupling]} from one catalog query.
  def self.couplings(connection)
    rows = connection.select_rows(<<~SQL.squish)
      SELECT con.confrelid::regclass::text, con.conname, con.conrelid::regclass::text, con.condeferrable,
        ARRAY(SELECT att.attname::text FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, position)
          JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = k.attnum ORDER BY k.position),
        ARRAY(SELECT att.attname::text FROM unnest(con.confkey) WITH ORDINALITY AS k(attnum, position)
          JOIN pg_attribute att ON att.attrelid = con.confrelid AND att.attnum = k.attnum ORDER BY k.position)
      FROM pg_constraint con
      WHERE con.contype = 'f' AND con.connamespace = 'public'::regnamespace AND con.conrelid <> con.confrelid
        AND EXISTS (
          SELECT 1 FROM unnest(con.confkey) AS gk(attnum)
          JOIN pg_attribute gatt ON gatt.attrelid = con.confrelid AND gatt.attnum = gk.attnum
          WHERE gatt.attgenerated = 's'
        )
      ORDER BY con.conname
    SQL
    return {} if rows.empty?

    decoder = PG::TextDecoder::Array.new
    tables = present_specs(connection).map(&:table).to_set
    rows.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(parent, name, child, deferrable, columns, parent_columns), map|
      next unless tables.include?(child) && tables.include?(parent)

      pairs = decoder.decode(columns.to_s).zip(decoder.decode(parent_columns.to_s))
      fk_column = pairs.find { |_, parent_column| parent_column == "id" }&.first
      next unless fk_column

      map[parent] << Coupling.new(name: name, child: child, fk_column: fk_column,
        deferrable: ActiveModel::Type::Boolean.new.cast(deferrable))
    end
  end

  # Polymorphic targets that carry no school: neither a school row nor a person
  # makes a CSG stamp wrong.
  NEUTRAL_POLYMORPHIC_TYPES = %w[School User].freeze

  # [type name, table] for school-less models with a cohort_id, e.g.
  # CoursePurchase before #456: their owner is their cohort's school.
  def self.cohort_owned_types(connection = ActiveRecord::Base.connection)
    Rails.application.eager_load!
    ApplicationRecord.descendants.reject(&:abstract_class?).filter_map do |model|
      next unless model == model.base_class && connection.table_exists?(model.table_name)
      next if connection.column_exists?(model.table_name, :school_id) || !connection.column_exists?(model.table_name, :cohort_id)

      [ model.name, model.table_name ]
    end.uniq.sort
  end

  def self.present_specs(connection = ActiveRecord::Base.connection)
    TABLES.select { |spec| connection.table_exists?(spec.table) && connection.column_exists?(spec.table, :school_id) }
  end

  attr_reader :run_id

  # allow_open_transaction exists for the transactional test suite only: an
  # outer transaction turns each batch commit into a savepoint release.
  def initialize(apply: false, confirm: nil, batch_size: BATCH_SIZE, takeover: nil, output: $stdout,
    run_id: nil, allow_open_transaction: false)
    @apply = apply
    @confirm = confirm
    @batch_size = Integer(batch_size)
    @takeover = takeover
    @output = output
    @run_id = run_id || OwnershipStampLedger.new_run_id
    @allow_open_transaction = allow_open_transaction
    @skipped = Hash.new { |hash, key| hash[key] = [] }
    @processed = Set.new
    @coupled_stamped = Hash.new(0)
  end

  def run
    refuse_unless_ready!
    specs = self.class.present_specs(connection)
    missing = TABLES.map(&:table) - specs.map(&:table)
    OwnershipStampLedger.start!(connection, run_id: @run_id, kind: "stamp", takeover: @takeover) if @apply
    @started = true
    emit(event: "start", mode: mode, run_id: @run_id, batch_size: @batch_size, tables: specs.size,
      tables_without_school_id: missing, pending_push_check: LegacyOwnershipStamp.push_settlement_ready? ? "on" : "unavailable_until_465")

    results = specs.map do |spec|
      result = stamp_table(spec)
      @processed << spec.table
      result
    end

    blockers = OwnershipValidatePlan.new(connection: connection).blocker_counts
    results.each do |result|
      result[:validate_blockers] = blockers.fetch(result[:table], {})
      emit(event: "table", **result)
    end
    total = results.sum { |r| r[:stamped] }
    if @apply && OwnershipStampLedger.finish!(connection, run_id: @run_id, status: "finished", row_count: total) != 1
      raise Refused, "Run #{@run_id} lost its slot before finishing (taken over); its committed batches stay recorded under this run"
    end
    summary = {
      event: "summary", mode: mode, run_id: @run_id,
      (@apply ? :stamped : :would_stamp) => total,
      skipped: results.sum { |r| r[:skipped_rows] },
      validate_blockers: blockers.values.sum { |counts| counts.values.sum }
    }
    emit(summary)
    @output.puts(text_table(results)) if @output.respond_to?(:puts)
    { summary: summary, tables: results }
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
    close_interrupted
    emit(event: "interrupted", run_id: @run_id, error: error.class.name,
      detail: "Batch rolled back. Committed batches stay stamped and recorded under this run; rerun to resume.")
    raise Refused, "Batch transaction interrupted (#{error.class.name}). Rerun to resume; run #{@run_id} recorded what it stamped"
  rescue StandardError
    close_interrupted
    raise
  end

  private

  def mode = @apply ? "apply" : "dry_run"

  # #472's helper. APPLY needs it loaded with both methods.
  LEGACY_SCOPE_HELPER = "SchoolOwnership".freeze
  LEGACY_SCOPE_METHODS = %i[legacy_ids_for same_school?].freeze

  # #465's push settlement. Pending pushes with no school must reach its
  # settlement step (which checks the recipient's membership and can retire
  # the push) before any general notification stamp, so the notifications
  # pass leaves them for it (pending_push_unsettled).
  PUSH_SETTLEMENT = "LegacyPushSettlement".freeze
  PUSH_SETTLEMENT_METHODS = %i[pending unsettled].freeze

  class << self
    # Test-only: lets this PR's own tests apply before #472 is merged.
    attr_accessor :skip_legacy_scope_gate_in_tests

    # Test-only: the gate test points the real lookup at probe modules.
    attr_writer :legacy_scope_helper_name

    def legacy_scope_helper_name = @legacy_scope_helper_name || LEGACY_SCOPE_HELPER

    def legacy_scope_ready?
      helper = legacy_scope_helper_name.safe_constantize
      !helper.nil? && LEGACY_SCOPE_METHODS.all? { |method| helper.respond_to?(method) }
    end

    # Test-only: lets this PR's own tests apply before #465 is merged.
    attr_accessor :skip_push_settlement_gate_in_tests

    # Test-only: the settlement test points the lookup at a probe.
    attr_writer :push_settlement_name

    def push_settlement_name = @push_settlement_name || PUSH_SETTLEMENT

    def push_settlement
      settlement = push_settlement_name.safe_constantize
      settlement if settlement && PUSH_SETTLEMENT_METHODS.all? { |method| settlement.respond_to?(method) }
    end

    def push_settlement_ready? = !push_settlement.nil?

    # IDs among `ids` that #465's settlement still has to decide: pending
    # pushes with no school and no retirement reason. Without #465 loaded,
    # nothing can be identified (the APPLY gate refuses; the dry run says so).
    def unsettled_pending_push_ids(ids)
      settlement = push_settlement
      return [] if settlement.nil? || ids.empty?

      settlement.unsettled(settlement.pending).where(id: ids).pluck(:id)
    end
  end

  def legacy_scope_ready?
    return true if Rails.env.test? && LegacyOwnershipStamp.skip_legacy_scope_gate_in_tests

    LegacyOwnershipStamp.legacy_scope_ready?
  end

  def push_settlement_ready?
    return true if Rails.env.test? && LegacyOwnershipStamp.skip_push_settlement_gate_in_tests

    LegacyOwnershipStamp.push_settlement_ready?
  end

  def connection = ActiveRecord::Base.connection

  def close_interrupted
    return unless @apply && @started && !connection.transaction_open?

    OwnershipStampLedger.finish!(connection, run_id: @run_id, status: "interrupted",
      row_count: OwnershipStampEntry.where(run_id: @run_id).count)
  rescue ActiveRecord::ActiveRecordError
    nil # The run row stays "running"; TAKEOVER_RUN releases it.
  end

  def refuse_unless_ready!
    raise Refused, "APPLY requires CONFIRM=#{CONFIRMATION}" if @apply && @confirm != CONFIRMATION
    raise Refused, "BATCH_SIZE must be between 1 and #{MAX_BATCH_SIZE}" unless @batch_size.between?(1, MAX_BATCH_SIZE)
    raise Refused, "ACTIVE_SCHOOL_SLUGS must be empty" if SchoolContext.enabled?
    raise Refused, "School 1 must exist with slug csg (run schools:bootstrap_csg)" unless School.csg&.slug == School::CSG_SLUG
    if @apply && connection.transaction_open? && !@allow_open_transaction
      raise Refused, "Run APPLY outside any transaction so each batch commits on its own"
    end
    raise Refused, "Run the ledger migration (20261201130000) before applying" if @apply && !OwnershipStampLedger.ready?(connection)
    if @apply && !legacy_scope_ready?
      raise Refused, "APPLY needs PR #472 (SchoolOwnership: NULL and CSG as one legacy scope with the flag off). " \
        "Without it the flag-off app breaks on stamped and NULL rows side by side; merge and deploy #472 first"
    end
    if @apply && !push_settlement_ready?
      raise Refused, "APPLY needs PR #465 (LegacyPushSettlement). The stamp leaves unsettled pending pushes for its " \
        "settlement and cannot find them without it; merge and deploy #465 first"
    end
    fixed = all_couplings.values.flatten.reject(&:deferrable)
    raise Refused, "Cannot stamp parent and child together: #{fixed.map(&:name).join(', ')} is not DEFERRABLE" if fixed.any?
  end

  # A table whose rows reference rows of the same table (message threads,
  # cohort file sources) runs passes until nothing changes: an apply until a
  # pass stamps nothing, a dry run until its skipped set stops growing.
  def stamp_table(spec)
    before = ownership_counts(spec.table)
    # Rows inserted after this point wait for the next run, so passes end
    # even while flag-off writes keep adding rows.
    @high_water = in_batch_transaction(read_only: true) do
      connection.select_value("SELECT COALESCE(max(id), 0) FROM #{quote_table(spec.table)}").to_i
    end
    self_ref = self_referencing?(spec)
    stamped = 0
    previous = []
    pass = nil
    # Terminates: an apply pass continues only after stamping a row, and a dry
    # run only while its skipped set grows.
    loop do
      @pass_skipped = previous
      @skipped[spec.table] = []
      pass = stamp_pass(spec)
      stamped = @apply ? stamped + pass[:stamped] : pass[:stamped]
      break unless self_ref
      break if @apply ? pass[:stamped].zero? : pass[:skipped_ids].to_set == previous.to_set

      previous = pass[:skipped_ids]
    end
    @pass_skipped = nil
    @skipped[spec.table] = pass[:skipped_ids]

    after = @apply ? ownership_counts(spec.table) : before
    # Rows an apply stamped earlier together with their parent (coupled keys).
    coupled = @coupled_stamped[spec.table]
    stamped += coupled
    {
      table: spec.table,
      legacy_null: before[:null] + coupled,
      already_csg: before[:csg] - coupled,
      other_school: before[:other],
      stamped: stamped,
      skipped_rows: pass[:skipped_ids].size,
      remaining_null: @apply ? after[:null] : before[:null] - stamped,
      coupled_with_parent: coupled,
      keys: spec.keys.keys,
      skipped: pass[:reasons].sort.to_h,
      skipped_sample_ids: pass[:samples].sort.to_h
    }
  end

  def stamp_pass(spec)
    stamped = 0
    skipped_ids = []
    reasons = Hash.new(0)
    samples = Hash.new { |hash, key| hash[key] = [] }
    after_id = 0
    single_until = nil

    loop do
      limit = single_until && after_id < single_until ? 1 : @batch_size
      batch = begin
        in_batch_transaction { process_batch(spec, after_id, limit) }
      rescue BatchRejected => rejected
        # The batch rolled back and released its locks. Retry its rows one
        # per transaction so one bad row cannot hold or block the rest.
        single_until = rejected.last_id
        next
      end
      break if batch.nil?

      after_id = batch[:last_id]
      stamped += batch[:stamped].size
      batch[:skipped].each do |id, row_reasons|
        skipped_ids << id
        @skipped[spec.table] << id unless @apply
        row_reasons.each do |reason|
          reasons[reason] += 1
          samples[reason] << id if samples[reason].size < SAMPLE_IDS
        end
      end
    end
    { stamped: stamped, skipped_ids: skipped_ids, reasons: reasons, samples: samples }
  end

  # A read-only batch is rolled back, not committed: inside a caller's
  # transaction that undoes its SET LOCAL timeouts instead of leaving them on
  # the caller's later statements. Write batches commit.
  def in_batch_transaction(read_only: !@apply, &block)
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      connection.execute("SET TRANSACTION READ ONLY") if read_only && connection.open_transactions == 1
      connection.execute("SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'")
      connection.execute("SET LOCAL statement_timeout = '#{STATEMENT_TIMEOUT}'")
      result = block.call
      raise ActiveRecord::Rollback if read_only
    end
    result
  end

  def process_batch(spec, after_id, limit)
    OwnershipStampLedger.assert_running!(@run_id) if @apply
    rows = connection.select_rows(classify_sql(spec, after_id, limit))
    return nil if rows.empty?

    stampable = []
    skipped = {}
    rows.each do |id, reasons|
      id = id.to_i
      reasons = decode_array(reasons).uniq
      reasons.empty? ? stampable << id : skipped[id] = reasons
    end
    storage_conflicts(spec, stampable).each do |id, reason|
      stampable.delete(id)
      skipped[id] = [ reason ]
    end
    if spec.table == "notifications"
      LegacyOwnershipStamp.unsettled_pending_push_ids(stampable).each do |id|
        stampable.delete(id)
        skipped[id] = [ "pending_push_unsettled" ]
      end
    end

    last_id = rows.last.first.to_i
    children = couple_children(spec, stampable, skipped)
    if @apply && stampable.any?
      begin
        ActiveRecord::Base.transaction(requires_new: true) do
          defer(children.keys)
          update_rows(spec, stampable)
          children.each { |coupling, ids| update_rows(self.class.specs_by_table.fetch(coupling.child), ids) if ids.any? }
          check_now(children.keys)
        end
      rescue *ROW_REJECTIONS => error
        raise BatchRejected, last_id if limit > 1

        stampable.each { |id| skipped[id] = [ "update_rejected:#{constraint_name(error) || error.class.name.demodulize}" ] }
        stampable = []
        children = {}
      end
      if stampable.any?
        record_entries(spec, stampable)
        children.each do |coupling, ids|
          next if ids.empty?

          record_entries(self.class.specs_by_table.fetch(coupling.child), ids)
          @coupled_stamped[coupling.child] += ids.size
        end
      end
    end
    { last_id: last_id, stamped: stampable, skipped: skipped }
  end

  # For each coupled key, classify the parent batch's NULL children as if the
  # stampable parents were already CSG. A parent with any child that could not
  # stamp stays NULL with it (coupled_child_blocked). A dry run classifies the
  # same way, so its parent counts match the apply; the children themselves
  # are counted in their own table's pass.
  def couple_children(spec, stampable, skipped)
    couplings = coupled_children_of(spec.table)
    return {} if couplings.empty? || stampable.empty?

    couplings.to_h do |coupling|
      child_spec = self.class.specs_by_table.fetch(coupling.child)
      @assume = { spec.table => stampable.dup }
      rows = begin
        connection.select_rows(classify_sql(child_spec, nil, nil,
          filter: "#{quote_column(coupling.fk_column)} = ANY(#{int_array(stampable)})", extra: coupling.fk_column))
      ensure
        @assume = nil
      end
      blocked = rows.reject { |_, reasons, _| decode_array(reasons).empty? }.map { |_, _, parent| parent.to_i }.uniq
      blocked.each do |parent_id|
        stampable.delete(parent_id)
        skipped[parent_id] = [ "coupled_child_blocked:#{coupling.child}" ]
      end
      ids = rows.select { |_, reasons, parent| decode_array(reasons).empty? && stampable.include?(parent.to_i) }.map { |id, _, _| id.to_i }
      [ coupling, ids ]
    end
  end

  def coupled_children_of(table) = all_couplings.fetch(table, [])

  # pg_constraint is read once per run, not once per batch.
  def foreign_keys_of(table)
    @foreign_keys ||= OwnershipValidatePlan.foreign_keys(connection).group_by { |fk| fk[:table_name] }
    @foreign_keys.fetch(table, [])
  end

  def checks_of(table)
    @checks ||= OwnershipValidatePlan.checks(connection).group_by { |check| check[:table_name] }
    @checks.fetch(table, [])
  end

  def all_couplings
    @all_couplings ||= self.class.couplings(connection)
  end

  # Transaction-scoped: pooler-safe, and released at the batch commit.
  def defer(couplings) = set_constraints(couplings, "DEFERRED")

  # Check the deferred keys before the savepoint closes, so a violation is a
  # batch rejection here rather than a failed COMMIT later.
  def check_now(couplings) = set_constraints(couplings, "IMMEDIATE")

  def set_constraints(couplings, mode)
    return if couplings.empty?
    raise ArgumentError, mode unless %w[DEFERRED IMMEDIATE].include?(mode)

    connection.execute("SET CONSTRAINTS #{couplings.map { |c| quote_column(c.name) }.join(', ')} #{mode}")
  end

  def update_rows(spec, ids)
    sets = [ "school_id = #{CSG_ID}" ] + spec.keys.map { |column, expr| "#{quote_column(column)} = #{bind(expr, 'stamp_src')}" }
    count = connection.update(<<~SQL.squish)
      UPDATE #{quote_table(spec.table)} AS stamp_src SET #{sets.join(', ')}
      WHERE stamp_src.id = ANY(#{int_array(ids)}) AND stamp_src.school_id IS NULL
    SQL
    raise ActiveRecord::StatementInvalid, "#{spec.table}: expected #{ids.size} rows, updated #{count}" unless count == ids.size
  end

  # Same transaction as the UPDATE: a committed stamp always has its record.
  def record_entries(spec, ids)
    now = Time.current
    OwnershipStampEntry.insert_all!(ids.map do |id|
      { run_id: @run_id, table_name: spec.table, row_id: id, key_columns: spec.keys.keys, stamped_at: now }
    end)
  end

  def classify_sql(spec, after_id, limit, filter: nil, extra: nil)
    columns = connection.columns(spec.table).map(&:name)
    overrides = { "school_id" => "#{CSG_ID}::bigint" }
    spec.keys.each { |column, expr| overrides[column] = bind(expr, "stamp_src") }
    projection = columns.map { |column| overrides[column] ? "#{overrides[column]} AS #{quote_column(column)}" : "stamp_src.#{quote_column(column)}" }
    partial = spec.keys.keys.map { |column| "stamp_src.#{quote_column(column)} IS NOT NULL" }.join(" OR ").presence || "FALSE"
    reasons = [ "CASE WHEN stamp_prop.stamp__partial THEN 'partially_keyed' END" ] +
      spec.conditions.map { |reason, expr| "CASE WHEN #{bind(expr, 'stamp_prop')} THEN #{quote(reason)} END" } +
      foreign_key_reasons(spec, overrides.keys) + owner_reasons(spec) + check_reasons(spec)
    range = filter || "id > #{Integer(after_id)} AND id <= #{Integer(@high_water)}"

    <<~SQL.squish
      WITH stamp_cand AS MATERIALIZED (
        SELECT * FROM #{quote_table(spec.table)}
        WHERE school_id IS NULL AND #{range}
        ORDER BY id #{"LIMIT #{Integer(limit)}" if limit}
        #{'FOR UPDATE' if @apply}
      ), stamp_prop AS MATERIALIZED (
        SELECT #{projection.join(', ')}, (#{partial}) AS stamp__partial FROM stamp_cand stamp_src
      )
      SELECT stamp_prop.id, array_remove(ARRAY[#{reasons.join(', ')}]::text[], NULL)#{", stamp_prop.#{quote_column(extra)}" if extra}
      FROM stamp_prop ORDER BY stamp_prop.id
    SQL
  end

  # Every foreign key whose columns the stamp changes must still hold. A
  # MATCH SIMPLE key with a NULL column is not checked, as in Postgres.
  def foreign_key_reasons(spec, changed)
    foreign_keys_of(spec.table).filter_map do |fk|
      next if (fk[:columns] & changed).empty?
      next if fk[:parent] == "schools" && fk[:columns] == [ "school_id" ]

      pairs = fk[:columns].zip(fk[:parent_columns])
      not_null = pairs.map { |child, _| "stamp_prop.#{quote_column(child)} IS NOT NULL" }.join(" AND ")
      match = pairs.map { |child, parent| "#{parent_value(fk[:parent], parent)} = stamp_prop.#{quote_column(child)}" }.join(" AND ")
      "CASE WHEN #{not_null} AND NOT EXISTS (SELECT 1 FROM #{quote_table(fk[:parent])} stamp_par WHERE #{match}) " \
        "THEN #{fk_reason(fk, pairs)} END"
    end
  end

  def fk_reason(fk, pairs)
    return quote("missing_csg_membership:#{fk[:columns].last}") if fk[:parent] == "school_memberships"

    id_column = pairs.find { |_, parent| parent == "id" }&.first
    return quote("key_mismatch:#{fk[:name]}") unless id_column

    "COALESCE((#{parent_state_sql(fk[:parent], "stamp_prop.#{quote_column(id_column)}", "key_mismatch:#{fk[:name]}")}), " \
      "#{quote("missing_parent:#{fk[:parent]}")})"
  end

  def owner_reasons(spec)
    direct = spec.owners.filter_map do |column, parent|
      next unless connection.column_exists?(spec.table, column) && school_owned?(parent)

      "CASE WHEN stamp_prop.#{quote_column(column)} IS NOT NULL THEN " \
        "(#{parent_state_sql(parent, "stamp_prop.#{quote_column(column)}", nil)}) END"
    end
    polymorphic = spec.polymorphic.flat_map do |id_column, type_column|
      type_sql = "stamp_prop.#{quote_column(type_column)}"
      id_sql = "stamp_prop.#{quote_column(id_column)}"
      school = "CASE WHEN #{type_sql} = 'School' AND #{id_sql} <> #{CSG_ID} THEN #{quote('foreign_parent:schools')} END"
      arms = polymorphic_tables.map do |type, parent|
        "CASE WHEN #{type_sql} = #{quote(type)} AND #{id_sql} IS NOT NULL THEN (#{parent_state_sql(parent, id_sql, nil)}) END"
      end
      cohort_arms = cohort_owned_types.map do |type, table|
        cohort_id = "(SELECT stamp_co.cohort_id FROM #{quote_table(table)} stamp_co WHERE stamp_co.id = #{id_sql})"
        "CASE WHEN #{type_sql} = #{quote(type)} AND #{id_sql} IS NOT NULL THEN (#{parent_state_sql('cohorts', cohort_id, nil)}) END"
      end
      known = (polymorphic_tables.map(&:first) + cohort_owned_types.map(&:first) + NEUTRAL_POLYMORPHIC_TYPES).uniq
      unknown = "CASE WHEN #{type_sql} IS NOT NULL AND #{type_sql} NOT IN (#{known.map { |type| quote(type) }.join(', ')}) " \
        "THEN 'polymorphic_owner_unknown:' || #{type_sql} END"
      [ school, *arms, *cohort_arms, unknown ]
    end
    direct + polymorphic
  end

  def check_reasons(spec)
    checks_of(spec.table).map do |check|
      "CASE WHEN NOT (#{check[:expression]}) THEN #{quote("check:#{check[:name]}")} END"
    end
  end

  # Storage keys encode their owner. A key is stamped only if StorageGrant
  # would let CSG delete it and its encoded parent, when it still exists, is
  # CSG after this run (a parent left NULL may belong to another school).
  STORAGE_PARENTS = [
    [ %r{\A(?:recordings|cohort_files|cohort_file_uploads)/cohort_(\d+)/}, "Cohort" ],
    [ %r{\A(?:curriculum_files|curriculum_file_uploads|course_resources|course_resource_uploads)/curriculum_(\d+)/}, "Curriculum" ],
    [ %r{\Acontent_videos/block_(\d+)/}, "ContentBlock" ]
  ].freeze

  def storage_conflicts(spec, ids)
    return {} unless spec.storage_key && ids.any?

    model = spec.table.classify.safe_constantize || PendingS3Deletion
    model.where(id: ids).pluck(:id, spec.storage_key).each_with_object({}) do |(id, key), conflicts|
      if !StorageGrant.deletion_allowed_for_school?(key, school_id: CSG_ID)
        conflicts[id] = "storage_owner_conflict"
      elsif !storage_parent_csg?(key)
        conflicts[id] = "storage_owner_unresolved"
      end
    end
  end

  def storage_parent_csg?(key)
    pattern, class_name = STORAGE_PARENTS.find { |regex, _| regex.match?(key) }
    return true unless pattern

    model = class_name.constantize
    parent_id = pattern.match(key)[1].to_i
    row = model.where(id: parent_id).pick(:id, :school_id)
    return true if row.nil? # The owner was deleted; StorageGrant already checked grants and references.

    school = row.last
    return school == CSG_ID unless school.nil?

    !@apply && !@skipped[model.table_name].include?(parent_id)
  end

  # Why a referenced parent blocks the stamp: NULL means it does not.
  def parent_state_sql(parent, id_sql, otherwise)
    school = effective_school(parent)
    fallback = otherwise ? quote(otherwise) : "NULL"
    "SELECT CASE WHEN #{school} IS NULL THEN #{quote("parent_unstamped:#{parent}")} " \
      "WHEN #{school} <> #{CSG_ID} THEN #{quote("foreign_parent:#{parent}")} ELSE #{fallback} END " \
      "FROM #{quote_table(parent)} stamp_par WHERE stamp_par.id = #{id_sql}"
  end

  # The parent's value after this run. An apply reads tables it has reached
  # (including the current one) as stored. Otherwise a NULL row is legacy CSG
  # unless this run skipped it, and its derived keys are what the stamp would
  # write; a row already stamped keeps its stored keys.
  def parent_value(parent, column)
    return "stamp_par.#{quote_column(column)}" if parent == "school_memberships"
    return effective_school(parent) if column == "school_id"

    expr = self.class.specs_by_table[parent]&.keys&.fetch(column, nil)
    return "stamp_par.#{quote_column(column)}" if expr.nil? || stored?(parent)

    "CASE WHEN stamp_par.school_id IS NULL THEN #{bind(expr, 'stamp_par')} ELSE stamp_par.#{quote_column(column)} END"
  end

  def effective_school(parent)
    assumed = @assume&.dig(parent)
    if stored?(parent)
      return "stamp_par.school_id" unless assumed&.any?

      return "COALESCE(stamp_par.school_id, CASE WHEN stamp_par.id = ANY(#{int_array(assumed)}) THEN #{CSG_ID} END)"
    end

    skipped = @skipped[parent]
    skipped |= @pass_skipped if parent == @current_table && @pass_skipped
    guard = skipped.empty? ? "TRUE" : "NOT (stamp_par.id = ANY(#{int_array(skipped)}))"
    "COALESCE(stamp_par.school_id, CASE WHEN #{guard} THEN #{CSG_ID} END)"
  end

  def stored?(parent)
    @apply && (@processed.include?(parent) || parent == @current_table)
  end

  def self_referencing?(spec)
    @current_table = spec.table
    foreign_keys_of(spec.table).any? { |fk| fk[:parent] == spec.table } ||
      spec.owners.value?(spec.table)
  end

  def polymorphic_tables
    @polymorphic_tables ||= self.class.polymorphic_tables(connection)
  end

  def cohort_owned_types
    @cohort_owned_types ||= self.class.cohort_owned_types(connection)
  end

  def school_owned?(table)
    connection.table_exists?(table) && connection.column_exists?(table, :school_id)
  end

  def ownership_counts(table)
    row = in_batch_transaction(read_only: true) { ownership_count_row(table) }
    { null: row["null_count"].to_i, csg: row["csg_count"].to_i, other: row["other_count"].to_i }
  end

  def ownership_count_row(table)
    connection.select_one(<<~SQL.squish)
      SELECT count(*) FILTER (WHERE school_id IS NULL) AS null_count,
        count(*) FILTER (WHERE school_id = #{CSG_ID}) AS csg_count,
        count(*) FILTER (WHERE school_id <> #{CSG_ID}) AS other_count
      FROM #{quote_table(table)}
    SQL
  end

  def text_table(results)
    header = format("%-34s %8s %8s %8s %8s %8s %8s", "table", "null", "csg", "other", @apply ? "stamped" : "would", "skipped", "blockers")
    lines = results.map do |r|
      format("%-34s %8d %8d %8d %8d %8d %8d", r[:table], r[:legacy_null], r[:already_csg], r[:other_school], r[:stamped],
        r[:skipped_rows], r[:validate_blockers].values.sum)
    end
    ([ header ] + lines).join("\n")
  end

  def emit(payload) = @output.puts(JSON.generate(payload))

  def bind(expr, table_alias) = expr.gsub("%{t}", table_alias)

  def quote(value) = connection.quote(value)

  def quote_table(table) = connection.quote_table_name(table)

  def quote_column(column) = connection.quote_column_name(column)

  def int_array(ids) = "ARRAY[#{ids.map { |id| Integer(id) }.join(',')}]::bigint[]"

  def decode_array(value)
    return value if value.is_a?(Array)

    PG::TextDecoder::Array.new.decode(value.to_s)
  end

  def constraint_name(error)
    error.cause.respond_to?(:result) && error.cause.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
  end
end
