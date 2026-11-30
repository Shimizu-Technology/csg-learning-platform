class IndexTeachingSpineOwnership < ActiveRecord::Migration[8.1]
  SCHOOL_KEY = %i[school_id id].freeze
  CURRICULUM_KEY = %i[school_id curriculum_id id].freeze
  UNIQUE_KEYS = {
    curricula: [ SCHOOL_KEY ],
    cohorts: [ SCHOOL_KEY, CURRICULUM_KEY ],
    enrollments: [ SCHOOL_KEY, CURRICULUM_KEY, %i[school_id id user_id], %i[school_id curriculum_id id user_id] ],
    modules: [ CURRICULUM_KEY ],
    lessons: [ CURRICULUM_KEY ],
    content_blocks: [ SCHOOL_KEY, CURRICULUM_KEY ],
    rubrics: [ CURRICULUM_KEY ],
    learning_objectives: [ CURRICULUM_KEY ],
    rubric_criteria: [ %i[school_id rubric_id id] ]
  }.freeze

  def up
    set_timeouts
    UNIQUE_KEYS.each do |table, keys|
      keys.each do |columns|
        add_index table, columns, name: "idx_#{table}_#{columns.join('_')}", unique: true
      end
    end
  end

  def down
    set_timeouts
    assert_no_dependent_foreign_keys!(index_names)
    UNIQUE_KEYS.to_a.reverse_each do |table, keys|
      keys.reverse_each do |columns|
        remove_index table, name: "idx_#{table}_#{columns.join('_')}"
      end
    end
  end

  private

  def index_names
    UNIQUE_KEYS.flat_map { |table, keys| keys.map { |columns| "idx_#{table}_#{columns.join('_')}" } }
  end

  def assert_no_dependent_foreign_keys!(names)
    return if names.empty?

    quoted = names.map { |name| connection.quote(name) }.join(", ")
    dependents = connection.select_values(<<~SQL.squish)
      SELECT DISTINCT con.conname
      FROM pg_constraint con
      JOIN pg_depend dep ON dep.objid = con.oid AND dep.classid = 'pg_constraint'::regclass
      JOIN pg_class idx ON idx.oid = dep.refobjid AND dep.refclassid = 'pg_class'::regclass
      WHERE con.contype = 'f' AND idx.relname IN (#{quoted})
      ORDER BY con.conname
    SQL
    return if dependents.empty?

    raise ActiveRecord::IrreversibleMigration,
      "Cannot roll back #{self.class.name}: foreign keys still depend on these indexes (#{dependents.join(', ')}). " \
      "Roll back newer Wave 2 migrations newest-first (for example VERSION=20261129230200, 20261129230100, 20261129230000, 20261129220200) first."
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
