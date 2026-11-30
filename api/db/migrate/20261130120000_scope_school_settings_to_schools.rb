class ScopeSchoolSettingsToSchools < ActiveRecord::Migration[8.1]
  CSG_ID = 1

  def up
    set_timeouts

    add_reference :school_settings, :school, index: false
    add_index :school_settings, :school_id, unique: true, where: "school_id IS NOT NULL"
    add_foreign_key :school_settings, :schools, validate: false

    # Reserve the singleton ID for legacy readers and CSG. No generated row
    # can take it, including on fresh databases loaded from schema.rb.
    remove_check_constraint :school_settings, name: "school_settings_singleton"
    add_check_constraint :school_settings,
      "(id = 1 AND (school_id IS NULL OR school_id = #{CSG_ID})) OR " \
      "(id <> 1 AND school_id IS NOT NULL AND school_id <> #{CSG_ID})",
      name: "school_settings_csg_singleton"
    execute "ALTER SEQUENCE school_settings_id_seq START WITH 2 RESTART WITH 2"

    add_reference :feature_switch_changes, :school, index: false
    add_index :feature_switch_changes, [ :school_id, :created_at, :id ],
      name: "idx_feature_switch_changes_school_history", where: "school_id IS NOT NULL"
    add_foreign_key :feature_switch_changes, :schools, validate: false
    stamp_csg_ownership
  end

  def down
    set_timeouts
    execute "LOCK TABLE school_settings, feature_switch_changes IN ACCESS EXCLUSIVE MODE"
    csg_id = connection.quote(CSG_ID)
    if select_value("SELECT 1 FROM school_settings WHERE id <> 1 LIMIT 1") ||
        select_value("SELECT 1 FROM feature_switch_changes WHERE school_id <> #{csg_id} LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "Non-CSG settings or audit rows exist; preserve them before rolling back newest-first"
    end

    remove_foreign_key :feature_switch_changes, :schools
    remove_reference :feature_switch_changes, :school, index: false
    remove_foreign_key :school_settings, :schools
    remove_check_constraint :school_settings, name: "school_settings_csg_singleton"
    add_check_constraint :school_settings, "id = 1", name: "school_settings_singleton"
    remove_reference :school_settings, :school, index: false
    execute "ALTER SEQUENCE school_settings_id_seq START WITH 1 RESTART WITH 1"
  end

  private

  def stamp_csg_ownership
    csg_id = select_value("SELECT id FROM schools WHERE id = #{CSG_ID} AND slug = 'csg'")
    counts = { school_settings: 0, feature_switch_changes: 0 }
    if csg_id
      quoted_id = connection.quote(csg_id)
      counts[:school_settings] = connection.update(
        "UPDATE school_settings SET school_id = #{quoted_id} WHERE id = 1 AND school_id IS NULL")
      counts[:feature_switch_changes] = connection.update(
        "UPDATE feature_switch_changes SET school_id = #{quoted_id} WHERE school_id IS NULL")
    end
    counts.each { |table, count| say "Stamped #{count} #{table} row(s) for CSG" }
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
