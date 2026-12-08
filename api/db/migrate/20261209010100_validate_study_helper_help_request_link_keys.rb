# Validates the NOT VALID foreign keys the previous migration added for Ask
# Leon's help-request links, in a separate transaction, under SHARE UPDATE
# EXCLUSIVE on the referencing table and ROW SHARE on the referenced one, so
# concurrent reads and writes aren't blocked during the scan. SET LOCAL keeps
# the timeouts scoped to the migration transaction (Neon transaction-mode
# pooler).
class ValidateStudyHelperHelpRequestLinkKeys < ActiveRecord::Migration[8.1]
  KEYS = {
    study_helper_help_request_links: %w[
      fk_study_helper_help_request_links_school
      fk_study_helper_help_request_links_request
      fk_study_helper_help_request_links_thread
      fk_study_helper_help_request_links_reply
    ],
    study_helper_flags: %w[fk_study_helper_flags_help_request]
  }.freeze

  def up
    execute "SET LOCAL lock_timeout = '2s'"
    execute "SET LOCAL statement_timeout = '30s'"

    KEYS.each do |table, names|
      names.each { |name| validate_foreign_key table, name: name }
    end
  end

  def down
    # Intentional no-op: PostgreSQL can't turn a validated foreign key back
    # into a NOT VALID one without dropping and recreating it, and keeping it
    # validated is safe; rolling back the previous migration drops them.
  end
end
