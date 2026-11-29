class ConstrainCurriculumAuthoringOwnership < ActiveRecord::Migration[8.1]
  TYPED_REDIRECT_CHECK = <<~SQL.squish.freeze
    (
      school_id IS NULL
      AND new_module_id IS NULL
      AND new_lesson_id IS NULL
      AND new_content_block_id IS NULL
      AND new_knowledge_check_id IS NULL
    ) OR (
      school_id IS NOT NULL
      AND num_nonnulls(new_module_id, new_lesson_id, new_content_block_id, new_knowledge_check_id) <= 1
      AND (new_module_id IS NULL OR (record_type = 'CurriculumModule' AND new_module_id = new_id))
      AND (new_lesson_id IS NULL OR (record_type = 'Lesson' AND new_lesson_id = new_id))
      AND (new_content_block_id IS NULL OR (record_type = 'ContentBlock' AND new_content_block_id = new_id))
      AND (new_knowledge_check_id IS NULL OR (record_type = 'KnowledgeCheck' AND new_knowledge_check_id = new_id))
    )
  SQL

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

    member_edge :content_blocks, :s3_video_uploaded_by

    school_edge :knowledge_checks, :content_block, :content_blocks, curriculum: true
    school_edge :knowledge_checks, :learning_objective, :learning_objectives, curriculum: true

    school_edge :exercise_check_policies, :content_block, :content_blocks, curriculum: true, on_delete: :cascade
    member_edge :exercise_check_policies, :created_by

    foreign_key :authoring_clones, :schools, validate: false, name: "fk_authoring_clones_school"
    member_edge :authoring_clones, :user

    school_edge :curriculum_copies, :cohort, :cohorts, on_delete: :cascade
    school_edge :curriculum_copies, :source_curriculum, :curricula
    school_edge :curriculum_copies, :copy_curriculum, :curricula, on_delete: :cascade
    member_edge :curriculum_copies, :created_by

    foreign_key :content_redirects, :curriculum_copies,
      column: %i[school_id destination_curriculum_id curriculum_copy_id],
      primary_key: %i[school_id copy_curriculum_id id],
      name: "fk_content_redirects_curriculum_copy_school",
      validate: false,
      on_delete: :cascade
    school_edge :content_redirects, :cohort, :cohorts, on_delete: :cascade

    redirect_target_edge :new_module, :modules
    redirect_target_edge :new_lesson, :lessons
    redirect_target_edge :new_content_block, :content_blocks
    redirect_target_edge :new_knowledge_check, :knowledge_checks

    %i[knowledge_checks exercise_check_policies].each do |table|
      check_constraint table, "(school_id IS NULL) = (curriculum_id IS NULL)",
        name: "chk_#{table}_ownership_keys"
    end
    check_constraint :content_redirects, "(school_id IS NULL) = (destination_curriculum_id IS NULL)",
      name: "chk_content_redirects_ownership_keys"
    check_constraint :content_redirects, TYPED_REDIRECT_CHECK,
      name: "chk_content_redirects_typed_target"
  end

  def foreign_key(table, parent, name:, **options)
    if @operation == :add
      add_foreign_key table, parent, name: name, **options unless foreign_key_exists?(table, name: name)
    else
      remove_foreign_key table, name: name if foreign_key_exists?(table, name: name)
    end
  end

  def check_constraint(table, expression, name:)
    if @operation == :add
      add_check_constraint table, expression, name: name, validate: false unless check_constraint_exists?(table, name: name)
    else
      remove_check_constraint table, name: name if check_constraint_exists?(table, name: name)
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

  def redirect_target_edge(edge, parent)
    foreign_key :content_redirects, parent,
      column: [ :school_id, :destination_curriculum_id, :"#{edge}_id" ],
      primary_key: %i[school_id curriculum_id id],
      name: "fk_content_redirects_#{edge}_school",
      validate: false
  end

  def member_edge(table, person)
    foreign_key table, :school_memberships, column: [ :school_id, :"#{person}_id" ],
      primary_key: %i[school_id user_id], name: "fk_#{table}_#{person}_membership", validate: false
  end
end
