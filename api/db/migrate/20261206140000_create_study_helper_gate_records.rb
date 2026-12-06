# Study helper gate records and block checks (p1.10). Two new, empty,
# school-owned tables, so their CHECKs are created valid (no rows to scan)
# and the only locks taken on existing tables are the short SHARE ROW
# EXCLUSIVE locks for the new foreign keys, under lock_timeout.
#
# study_helper_gate_records: one row per course (curriculum) and version set
# that passed the launch gate, with the report and the owner's approval time.
# study_helper_block_checks: passing checks per block, fingerprint and version
# set. This ticket writes only the gate's fixture rows (kind gate_fixture,
# tied to their gate record); block checks (kind block_check) come later.
#
# Content keys are composite and school-scoped, ON DELETE CASCADE: a gate
# record or check about deleted content means nothing, and keeping it would
# block deleting a draft block or curriculum. The recorder is set null so the
# staff record outlives the account.
class CreateStudyHelperGateRecords < ActiveRecord::Migration[8.1]
  KINDS = %w[block_check gate_fixture].freeze
  DIGEST_FORMAT = "'^[0-9a-f]{64}$'".freeze

  def up
    set_timeouts

    create_table :study_helper_gate_records do |t|
      t.bigint :school_id, null: false
      t.bigint :curriculum_id, null: false
      t.jsonb :version_set, null: false
      t.string :version_set_digest, limit: 64, null: false
      t.jsonb :report, null: false
      t.datetime :approved_at, null: false
      t.bigint :recorded_by_user_id
      t.timestamps

      t.check_constraint "jsonb_typeof(version_set) = 'object'", name: "chk_study_helper_gate_records_version_set_object"
      t.check_constraint "jsonb_typeof(report) = 'object'", name: "chk_study_helper_gate_records_report_object"
      t.check_constraint "version_set_digest ~ #{DIGEST_FORMAT}", name: "chk_study_helper_gate_records_digest_format"

      t.index [ :curriculum_id, :version_set_digest ], unique: true, name: "idx_study_helper_gate_records_course_version_set"
      t.index [ :school_id, :curriculum_id, :id ], unique: true, name: "idx_study_helper_gate_records_school_curriculum_id"
      t.index :recorded_by_user_id, where: "recorded_by_user_id IS NOT NULL", name: "idx_study_helper_gate_records_recorded_by"
    end

    create_table :study_helper_block_checks do |t|
      t.bigint :school_id, null: false
      t.bigint :curriculum_id, null: false
      t.bigint :content_block_id, null: false
      t.bigint :gate_record_id
      t.string :kind, limit: 16, null: false
      t.string :version_set_digest, limit: 64, null: false
      t.string :fingerprint, limit: 64, null: false
      t.integer :fingerprint_version, limit: 2, null: false
      t.boolean :passed, null: false
      t.jsonb :report, null: false, default: {}
      t.bigint :recorded_by_user_id
      t.datetime :recorded_at, null: false

      t.check_constraint "kind IN (#{KINDS.map { |kind| "'#{kind}'" }.join(', ')})", name: "chk_study_helper_block_checks_kind"
      t.check_constraint "(kind = 'gate_fixture') = (gate_record_id IS NOT NULL)", name: "chk_study_helper_block_checks_gate_record"
      t.check_constraint "jsonb_typeof(report) = 'object'", name: "chk_study_helper_block_checks_report_object"
      t.check_constraint "version_set_digest ~ #{DIGEST_FORMAT}", name: "chk_study_helper_block_checks_digest_format"
      t.check_constraint "fingerprint ~ #{DIGEST_FORMAT}", name: "chk_study_helper_block_checks_fingerprint_format"
      t.check_constraint "fingerprint_version > 0", name: "chk_study_helper_block_checks_fingerprint_version"

      t.index [ :content_block_id, :version_set_digest, :kind, :fingerprint_version, :fingerprint ], unique: true,
        where: "passed", name: "idx_study_helper_block_checks_passing"
      t.index [ :curriculum_id, :version_set_digest ], name: "idx_study_helper_block_checks_course_version_set"
      t.index [ :school_id, :curriculum_id, :content_block_id ], name: "idx_study_helper_block_checks_school_block"
      t.index [ :school_id, :curriculum_id, :gate_record_id ], where: "gate_record_id IS NOT NULL",
        name: "idx_study_helper_block_checks_gate_record"
      t.index :recorded_by_user_id, where: "recorded_by_user_id IS NOT NULL", name: "idx_study_helper_block_checks_recorded_by"
    end

    add_foreign_key :study_helper_gate_records, :schools, name: "fk_study_helper_gate_records_school"
    add_foreign_key :study_helper_gate_records, :curricula, column: [ :school_id, :curriculum_id ],
      primary_key: [ :school_id, :id ], on_delete: :cascade, name: "fk_study_helper_gate_records_curriculum_school"
    add_foreign_key :study_helper_gate_records, :users, column: :recorded_by_user_id, on_delete: :nullify,
      name: "fk_study_helper_gate_records_recorded_by"

    add_foreign_key :study_helper_block_checks, :schools, name: "fk_study_helper_block_checks_school"
    add_foreign_key :study_helper_block_checks, :curricula, column: [ :school_id, :curriculum_id ],
      primary_key: [ :school_id, :id ], on_delete: :cascade, name: "fk_study_helper_block_checks_curriculum_school"
    add_foreign_key :study_helper_block_checks, :content_blocks, column: [ :school_id, :curriculum_id, :content_block_id ],
      primary_key: [ :school_id, :curriculum_id, :id ], on_delete: :cascade, name: "fk_study_helper_block_checks_block_school"
    add_foreign_key :study_helper_block_checks, :study_helper_gate_records, column: [ :school_id, :curriculum_id, :gate_record_id ],
      primary_key: [ :school_id, :curriculum_id, :id ], on_delete: :cascade, name: "fk_study_helper_block_checks_gate_record"
    add_foreign_key :study_helper_block_checks, :users, column: :recorded_by_user_id, on_delete: :nullify,
      name: "fk_study_helper_block_checks_recorded_by"
  end

  def down
    set_timeouts
    drop_table :study_helper_block_checks
    drop_table :study_helper_gate_records
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
