class AddStudyHelperSettingToContentBlocks < ActiveRecord::Migration[8.1]
  TABLE = :content_blocks
  # Matches ContentBlock.block_types[:exercise] (2) and [:code_challenge] (3).
  EXERCISE_BLOCK_TYPE_VALUES = "2, 3".freeze

  def change
    reversible do |direction|
      direction.up { set_timeouts }
    end

    add_column TABLE, :study_helper_setting, :integer, limit: 2, null: false, default: 0
    add_check_constraint TABLE,
      "study_helper_setting IN (0, 1, 2)",
      name: "chk_content_blocks_study_helper_setting_valid",
      validate: false
    add_check_constraint TABLE,
      "study_helper_setting = 0 OR block_type IN (#{EXERCISE_BLOCK_TYPE_VALUES})",
      name: "chk_content_blocks_study_helper_setting_exercise_only",
      validate: false

    reversible do |direction|
      direction.down { set_timeouts }
    end
  end

  private

  def set_timeouts
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
