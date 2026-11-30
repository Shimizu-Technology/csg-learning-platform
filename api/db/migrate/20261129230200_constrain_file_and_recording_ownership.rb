class ConstrainFileAndRecordingOwnership < ActiveRecord::Migration[8.1]
  def change
    reversible do |direction|
      direction.up { apply_constraints(:add) }
      direction.down { apply_constraints(:remove) }
    end
  end

  private

  def apply_constraints(operation)
    set_timeouts
    operations = []
    add_fk = ->(table, parent, name:, **options) { operations << [ :fk, table, parent, name, options ] }
    school_edge = ->(table, edge, parent, **options) do
      add_fk.call(table, parent, column: [ :school_id, :"#{edge}_id" ], primary_key: %i[school_id id],
        name: "fk_#{table}_#{edge}_school", validate: false, **options)
    end
    member_edge = ->(table, person) do
      add_fk.call(table, :school_memberships, column: [ :school_id, :"#{person}_id" ],
        primary_key: %i[school_id user_id], name: "fk_#{table}_#{person}_membership", validate: false)
    end
    add_check = ->(table, expression, name:) { operations << [ :check, table, expression, name ] }

    add_fk.call(:s3_object_grants, :schools, validate: false, name: "fk_s3_object_grants_school")
    member_edge.call(:s3_object_grants, :actor)
    add_fk.call(:pending_s3_deletions, :schools, validate: false, name: "fk_pending_s3_deletions_school")

    school_edge.call(:curriculum_files, :curriculum, :curricula)
    %i[uploaded_by doc_updated_by].each { |actor| member_edge.call(:curriculum_files, actor) }

    school_edge.call(:curriculum_resources, :curriculum, :curricula)

    school_edge.call(:cohort_files, :cohort, :cohorts)
    add_fk.call(:cohort_files, :cohorts, column: %i[school_id curriculum_id cohort_id],
      primary_key: %i[school_id curriculum_id id], name: "fk_cohort_files_cohort_curriculum_school",
      validate: false, deferrable: :immediate)
    add_fk.call(:cohort_files, :curriculum_files, column: %i[school_id curriculum_id source_curriculum_file_id],
      primary_key: %i[school_id curriculum_id id], name: "fk_cohort_files_source_curriculum_file_school",
      validate: false, deferrable: :immediate)
    add_fk.call(:cohort_files, :cohort_files, column: %i[school_id cohort_id source_file_id],
      primary_key: %i[school_id cohort_id id], name: "fk_cohort_files_source_file_school", validate: false)
    school_edge.call(:cohort_files, :source_cohort_file, :cohort_files)
    %i[student uploaded_by doc_updated_by reviewed_by].each { |person| member_edge.call(:cohort_files, person) }

    school_edge.call(:cohort_file_versions, :cohort_file, :cohort_files)
    member_edge.call(:cohort_file_versions, :uploaded_by)

    school_edge.call(:cohort_doc_revisions, :cohort_file, :cohort_files)
    member_edge.call(:cohort_doc_revisions, :edited_by)

    school_edge.call(:cohort_file_comments, :cohort_file, :cohort_files)
    member_edge.call(:cohort_file_comments, :user)

    school_edge.call(:recordings, :cohort, :cohorts)
    member_edge.call(:recordings, :uploaded_by)

    add_fk.call(:lesson_recordings, :recordings, column: %i[school_id cohort_id recording_id],
      primary_key: %i[school_id cohort_id id], name: "fk_lesson_recordings_recording_school", validate: false)
    add_fk.call(:lesson_recordings, :cohorts, column: %i[school_id curriculum_id cohort_id],
      primary_key: %i[school_id curriculum_id id], name: "fk_lesson_recordings_cohort_school",
      validate: false, deferrable: :immediate)
    add_fk.call(:lesson_recordings, :lessons, column: %i[school_id curriculum_id lesson_id],
      primary_key: %i[school_id curriculum_id id], name: "fk_lesson_recordings_lesson_school",
      validate: false, deferrable: :immediate)

    school_edge.call(:watch_progresses, :recording, :recordings)
    member_edge.call(:watch_progresses, :user)

    add_check.call(:cohort_files,
      "(curriculum_id IS NULL OR school_id IS NOT NULL) AND (school_id IS NULL OR source_curriculum_file_id IS NULL OR curriculum_id IS NOT NULL)",
      name: "chk_cohort_files_source_curriculum_key")
    add_check.call(:lesson_recordings,
      "(school_id IS NULL) = (cohort_id IS NULL) AND (school_id IS NULL) = (curriculum_id IS NULL)",
      name: "chk_lesson_recordings_ownership_keys")

    ordered = operation == :add ? operations : operations.reverse
    ordered.each do |kind, table, target, name, options|
      if kind == :fk
        if operation == :add
          add_foreign_key table, target, name: name, **options
        else
          remove_foreign_key table, name: name
        end
      elsif operation == :add
        add_check_constraint table, target, name: name, validate: false
      else
        remove_check_constraint table, name: name
      end
    end
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
