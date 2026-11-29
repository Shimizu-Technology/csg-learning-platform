# Hafa Class wave 1: the school boundary's first tables (structure only).
#
# `schools` holds each school's immutable ID, stable URL slug and IANA time
# zone. Code School of Guam is always school 1 with slug `csg`; the
# `schools_csg_is_id_1` constraint holds that pairing in both directions so no
# other school can take ID 1 and CSG can never be recreated under another ID.
#
# `school_memberships` is the per-school role and state of a global Clerk
# identity (`users`), one row per school and person.
#
# This migration writes no rows. The CSG row comes from the separate, reviewed
# `schools:bootstrap_csg` task, and nothing reads these tables for
# authorization yet: `users.role` stays the live CSG role.
class CreateSchoolsAndSchoolMemberships < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  CSG_ID = 1
  CSG_SLUG = "csg".freeze
  ROLES = %w[student instructor admin].freeze
  STATES = %w[pending active paused revoked].freeze

  def up
    with_lock_timeout do
      unless table_exists?(:schools)
        create_table :schools do |t|
          t.string :name, null: false
          t.string :slug, null: false
          t.string :time_zone, null: false
          t.timestamps
        end
        add_index :schools, :slug, unique: true
        add_check_constraint :schools, "btrim(name) <> '' AND char_length(name) <= 120", name: "schools_name_present"
        add_check_constraint :schools, "slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND char_length(slug) BETWEEN 2 AND 63",
          name: "schools_slug_format"
        add_check_constraint :schools, "btrim(time_zone) <> ''", name: "schools_time_zone_present"
        add_check_constraint :schools, "(id = #{CSG_ID}) = (slug = '#{CSG_SLUG}')", name: "schools_csg_is_id_1"
      end
    end

    # The users foreign key takes a brief lock on users; the new table is empty.
    with_lock_timeout do
      unless table_exists?(:school_memberships)
        create_table :school_memberships do |t|
          t.references :school, null: false, foreign_key: true, index: false
          t.references :user, null: false, foreign_key: true
          t.string :role, null: false
          t.string :state, null: false, default: "pending"
          t.timestamps
        end
        add_index :school_memberships, [ :school_id, :user_id ], unique: true
        add_index :school_memberships, [ :school_id, :state, :role ]
        add_check_constraint :school_memberships, "role IN (#{quoted(ROLES)})", name: "school_memberships_role_valid"
        add_check_constraint :school_memberships, "state IN (#{quoted(STATES)})", name: "school_memberships_state_valid"
      end
    end
  end

  # Rolls back only while the tables hold nothing a bootstrap cannot recreate:
  # no memberships and no school other than CSG.
  def down
    with_lock_timeout do
      if table_exists?(:school_memberships) && select_value("SELECT 1 FROM school_memberships LIMIT 1")
        raise ActiveRecord::IrreversibleMigration, "school_memberships has rows; remove them deliberately before rolling back"
      end
      if table_exists?(:schools) && select_value("SELECT 1 FROM schools WHERE id <> #{CSG_ID} LIMIT 1")
        raise ActiveRecord::IrreversibleMigration, "schools other than CSG exist; remove them deliberately before rolling back"
      end

      drop_table :school_memberships if table_exists?(:school_memberships)
      drop_table :schools if table_exists?(:schools)
    end
  end

  private

  def quoted(values)
    values.map { |value| "'#{value}'" }.join(", ")
  end

  def with_lock_timeout
    transaction do
      execute "SET LOCAL lock_timeout = '5s'"
      yield
    end
  end
end
