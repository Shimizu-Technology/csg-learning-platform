class AddFileAndRecordingOwnershipSchema < ActiveRecord::Migration[8.1]
  SCHOOL_OWNED_TABLES = %i[
    cohort_files cohort_file_versions cohort_doc_revisions cohort_file_comments
    curriculum_files curriculum_resources recordings lesson_recordings
    watch_progresses pending_s3_deletions
  ].freeze
  PURPOSES = %w[
    cohort_file_upload cohort_file_version_upload curriculum_file_upload
    curriculum_resource_upload recording_upload recording_multipart_upload
    content_video_upload content_video_multipart_upload
    lesson_video_new lesson_video_new_multipart
    message_attachment_upload
  ].freeze
  MULTIPART_PURPOSES = %w[
    recording_multipart_upload content_video_multipart_upload lesson_video_new_multipart
  ].freeze
  STATES = %w[issued completing uploaded completed cancelled aborted].freeze
  PARENT_TYPES = %w[
    Cohort CohortFile CohortFileVersion Curriculum CurriculumFile
    CurriculumResource Lesson ContentBlock Channel DirectConversation
  ].freeze

  def change
    reversible { |direction| direction.up { set_timeouts } }

    create_table :s3_object_grants do |t|
      t.bigint :school_id, null: false
      t.bigint :actor_id, null: false
      t.string :s3_key, limit: 1024, null: false
      t.string :purpose, limit: 64, null: false
      t.string :parent_type, limit: 64, null: false
      t.bigint :parent_id, null: false
      t.string :multipart_upload_id, limit: 255
      t.string :multipart_nonce
      t.string :completion_attempt_token
      t.datetime :attach_until
      t.string :content_type, limit: 160
      t.bigint :max_size
      t.string :state, limit: 20, null: false, default: "issued"
      t.datetime :expires_at, null: false
      t.datetime :completed_at
      t.datetime :aborted_at
      t.timestamps

      t.index :s3_key, unique: true, name: "index_s3_object_grants_on_s3_key"
      t.index %i[school_id id], unique: true, name: "idx_s3_object_grants_school_id_id"
      t.index %i[school_id actor_id id], unique: true, name: "idx_s3_object_grants_school_id_actor_id_id"
      t.index %i[school_id parent_type parent_id], name: "idx_s3_object_grants_school_parent"
      t.index %i[state expires_at], name: "idx_s3_object_grants_state_expires_at"
    end

    add_check_constraint :s3_object_grants, "purpose IN (#{sql_list(PURPOSES)})",
      name: "chk_s3_object_grants_purpose_valid"
    add_check_constraint :s3_object_grants, "state IN (#{sql_list(STATES)})",
      name: "chk_s3_object_grants_state_valid"
    add_check_constraint :s3_object_grants, "parent_type IN (#{sql_list(PARENT_TYPES)})",
      name: "chk_s3_object_grants_parent_type_valid"
    add_check_constraint :s3_object_grants,
      "(purpose IN (#{sql_list(MULTIPART_PURPOSES)})) = (multipart_upload_id IS NOT NULL)",
      name: "chk_s3_object_grants_multipart_binding"

    SCHOOL_OWNED_TABLES.each { |table| add_column table, :school_id, :bigint }
    add_column :cohort_files, :curriculum_id, :bigint
    add_column :lesson_recordings, :cohort_id, :bigint
    add_column :lesson_recordings, :curriculum_id, :bigint

    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end

  def sql_list(values)
    values.map { |value| connection.quote(value) }.join(", ")
  end
end
