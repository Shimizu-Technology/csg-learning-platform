# Shared by the stamp tests in test/services and test/migrations.
module LegacyOwnershipStampTestHelpers
  private

  # The key #466 (20261201110000) adds, unless that migration has merged.
  def add_legacy_workspace_key!(deferrable: true)
    connection = ActiveRecord::Base.connection
    if connection.select_value("SELECT 1 FROM pg_constraint WHERE conname = 'fk_channels_legacy_workspace'")
      return if deferrable

      connection.execute("ALTER TABLE channels ALTER CONSTRAINT fk_channels_legacy_workspace NOT DEFERRABLE")
      return
    end

    connection.execute(<<~SQL)
      ALTER TABLE workspaces ADD COLUMN legacy_school_key boolean GENERATED ALWAYS AS (school_id IS NULL) STORED;
      ALTER TABLE channels ADD COLUMN legacy_workspace_key boolean GENERATED ALWAYS AS (CASE WHEN school_id IS NULL THEN true END) STORED;
      CREATE UNIQUE INDEX idx_workspaces_id_legacy_school ON workspaces (id, legacy_school_key);
      ALTER TABLE channels ADD CONSTRAINT fk_channels_legacy_workspace FOREIGN KEY (workspace_id, legacy_workspace_key)
        REFERENCES workspaces (id, legacy_school_key) #{deferrable ? 'DEFERRABLE INITIALLY IMMEDIATE' : 'NOT DEFERRABLE'} NOT VALID;
    SQL
    [ Workspace, Channel ].each(&:reset_column_information)
  end

  def stamp(apply: false, batch_size: LegacyOwnershipStamp::BATCH_SIZE)
    LegacyOwnershipStamp.new(apply: apply, confirm: (LegacyOwnershipStamp::CONFIRMATION if apply), batch_size: batch_size,
      output: StringIO.new, allow_open_transaction: true)
  end

  def unstamp(result, apply: false, allow_partial: false)
    LegacyOwnershipUnstamp.new(run_id: result[:summary][:run_id], apply: apply, allow_partial: allow_partial,
      confirm: (LegacyOwnershipUnstamp::CONFIRMATION if apply), output: StringIO.new, allow_open_transaction: true)
  end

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
