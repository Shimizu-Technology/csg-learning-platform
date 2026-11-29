# Hafa Class wave 1: the school boundary's first tables (structure only).
#
# `schools` holds each school's immutable ID, stable URL slug and IANA time
# zone. Code School of Guam is always school 1 with slug `csg`; the
# `schools_csg_is_id_1` constraint holds that pairing in both directions, and
# the ID sequence starts at 2 so generated IDs never take 1. The CSG row is
# inserted with an explicit ID by the separate, reviewed `schools:bootstrap_csg`
# task. db/schema.rb reproduces the sequence start (see
# config/initializers/schema_sequence_starts.rb).
#
# `school_memberships` is the per-school role and state of a global Clerk
# identity (`users`), one row per school and person.
#
# One DDL transaction: a lock or statement timeout rolls everything back, and
# the deploy can simply be retried. The users foreign key comes last so its
# SHARE ROW EXCLUSIVE lock on users is held for as little time as possible.
#
# This migration writes no rows, and nothing reads these tables for
# authorization yet: `users.role` stays the live CSG role.
class CreateSchoolsAndSchoolMemberships < ActiveRecord::Migration[8.1]
  CSG_ID = 1
  CSG_SLUG = "csg".freeze
  FIRST_GENERATED_ID = 2
  ROLES = %w[student instructor admin].freeze
  STATES = %w[pending active paused revoked].freeze

  def up
    set_timeouts

    create_table :schools do |t|
      t.string :name, null: false
      t.string :slug, null: false
      t.string :time_zone, null: false
      t.timestamps
    end
    execute "ALTER SEQUENCE schools_id_seq START WITH #{FIRST_GENERATED_ID} RESTART WITH #{FIRST_GENERATED_ID}"
    add_index :schools, :slug, unique: true
    add_check_constraint :schools, "btrim(name) <> '' AND char_length(name) <= 120", name: "schools_name_present"
    add_check_constraint :schools, "slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND char_length(slug) BETWEEN 2 AND 63",
      name: "schools_slug_format"
    add_check_constraint :schools, "btrim(time_zone) <> ''", name: "schools_time_zone_present"
    add_check_constraint :schools, "(id = #{CSG_ID}) = (slug = '#{CSG_SLUG}')", name: "schools_csg_is_id_1"

    create_table :school_memberships do |t|
      t.references :school, null: false, foreign_key: true, index: false
      t.references :user, null: false, foreign_key: false
      t.string :role, null: false
      t.string :state, null: false, default: "pending"
      t.timestamps
    end
    add_index :school_memberships, [ :school_id, :user_id ], unique: true
    add_index :school_memberships, [ :school_id, :state, :role ]
    add_check_constraint :school_memberships, "role IN (#{quoted(ROLES)})", name: "school_memberships_role_valid"
    add_check_constraint :school_memberships, "state IN (#{quoted(STATES)})", name: "school_memberships_state_valid"

    add_foreign_key :school_memberships, :users
  end

  # Production rollback is an application rollback that leaves these additive
  # tables in place (docs/SCHOOLS.md). Dropping them needs a maintenance window:
  # removing the users foreign key takes ACCESS EXCLUSIVE on users. Restart the
  # API right after, because User.user_foreign_key_references is memoized per
  # process. Refuses while the tables hold anything a bootstrap cannot recreate.
  def down
    set_timeouts
    execute "LOCK TABLE schools, school_memberships IN ACCESS EXCLUSIVE MODE"

    if select_value("SELECT 1 FROM school_memberships LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "school_memberships has rows; remove them deliberately before rolling back"
    end
    if select_value("SELECT 1 FROM schools WHERE id <> #{CSG_ID} LIMIT 1")
      raise ActiveRecord::IrreversibleMigration, "schools other than CSG exist; remove them deliberately before rolling back"
    end

    drop_table :school_memberships
    drop_table :schools
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '5s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end

  def quoted(values)
    values.map { |value| "'#{value}'" }.join(", ")
  end
end
