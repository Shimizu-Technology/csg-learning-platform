class CreateObserverAcknowledgements < ActiveRecord::Migration[8.1]
  def up
    set_timeouts
    create_table :observer_acknowledgements do |t|
      t.references :school, null: false, foreign_key: true, index: false
      t.references :user, null: false, foreign_key: true
      t.string :version, null: false, limit: 32
      t.datetime :accepted_at, null: false
      t.index [ :school_id, :user_id, :version ], unique: true, name: "idx_observer_acknowledgements_school_user_version"
      t.check_constraint "btrim(version) <> ''", name: "chk_observer_acknowledgements_version_present"
    end
  end

  def down
    set_timeouts
    drop_table :observer_acknowledgements
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
