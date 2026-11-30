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

  def change
    reversible { |direction| direction.up { set_timeouts } }
    UNIQUE_KEYS.each do |table, keys|
      keys.each do |columns|
        add_index table, columns, name: "idx_#{table}_#{columns.join('_')}", unique: true
      end
    end
    reversible { |direction| direction.down { set_timeouts } }
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
