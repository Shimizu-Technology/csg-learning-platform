class ConstrainTeachingSpineOwnership < ActiveRecord::Migration[8.1]
  def change
    reversible do |direction|
      direction.up { apply_constraints(:add) }
      direction.down { apply_constraints(:remove) }
    end
  end

  private

  def apply_constraints(operation)
    @operation = operation
    set_timeouts
    %i[curricula cohorts].each do |table|
      foreign_key table, :schools, validate: false, name: "fk_#{table}_school"
    end
    school_edge :cohorts, :curriculum, :curricula
    member_edge :cohorts, :support_instructor

    school_edge :enrollments, :cohort, :cohorts, curriculum: true, deferrable: :immediate
    member_edge :enrollments, :user
    school_edge :cohort_instructor_assignments, :cohort, :cohorts
    member_edge :cohort_instructor_assignments, :user
    member_edge :cohort_instructor_assignments, :edit_granted_by

    school_edge :modules, :curriculum, :curricula
    school_edge :lessons, :module, :modules, curriculum: true
    school_edge :content_blocks, :lesson, :lessons, curriculum: true
    school_edge :content_blocks, :rubric, :rubrics, curriculum: true

    %i[cohort_module_schedules cohort_module_submission_windows].each do |table|
      school_edge table, :cohort, :cohorts, curriculum: true, deferrable: :immediate
      school_edge table, :module, :modules, curriculum: true
    end
    %i[created_by updated_by].each { |actor| member_edge :cohort_module_submission_windows, actor }

    school_edge :module_assignments, :enrollment, :enrollments, curriculum: true, deferrable: :immediate
    school_edge :module_assignments, :module, :modules, curriculum: true
    school_edge :lesson_assignments, :enrollment, :enrollments, curriculum: true, deferrable: :immediate
    school_edge :lesson_assignments, :lesson, :lessons, curriculum: true

    school_edge :rubrics, :curriculum, :curricula
    school_edge :learning_objectives, :curriculum, :curricula
    school_edge :rubric_criteria, :rubric, :rubrics, curriculum: true
    school_edge :rubric_criteria, :learning_objective, :learning_objectives, curriculum: true
    school_edge :objective_alignments, :learning_objective, :learning_objectives, curriculum: true
    school_edge :objective_alignments, :lesson, :lessons, curriculum: true
    school_edge :objective_alignments, :content_block, :content_blocks, curriculum: true

    %i[
      enrollments lessons content_blocks cohort_module_schedules cohort_module_submission_windows
      module_assignments lesson_assignments rubric_criteria objective_alignments
    ].each do |table|
      name = "chk_#{table}_ownership_keys"
      if @operation == :add
        add_check_constraint table, "(school_id IS NULL) = (curriculum_id IS NULL)", name: name, validate: false
      else
        remove_check_constraint table, name: name
      end
    end
  end

  def foreign_key(table, parent, name:, **options)
    if @operation == :add
      add_foreign_key table, parent, name: name, **options
    else
      remove_foreign_key table, name: name
    end
  end

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end

  def school_edge(table, edge, parent, curriculum: false, **options)
    keys = curriculum ? %i[school_id curriculum_id] : %i[school_id]
    foreign_key table, parent, column: [ *keys, :"#{edge}_id" ], primary_key: [ *keys, :id ],
      name: "fk_#{table}_#{edge}_school", validate: false, **options
  end

  def member_edge(table, person)
    foreign_key table, :school_memberships, column: [ :school_id, :"#{person}_id" ],
      primary_key: %i[school_id user_id], name: "fk_#{table}_#{person}_membership", validate: false
  end
end
