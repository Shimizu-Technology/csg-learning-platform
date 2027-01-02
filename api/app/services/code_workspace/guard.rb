module CodeWorkspace
  # Stubs — later Wave 1 tickets fill in the guard implementations.
  # Each bang method raises CodeWorkspace::Refused or returns nil; the caller holds the locks in CodeWorkspace::Locks.
  module Guard
    def self.switch_change!(cohort:, language:, to:, actor:, confirmed:)
      nil
    end

    def self.school_switch_change!(school:, language:, to:, actor:, confirmed:)
      nil
    end

    # action: :create, :assign, :move, :clone, :reopen, :add_learner, :restore_access, :renew_access, :enable_checkout
    # :clone never takes languages_on from the request.
    def self.cohort_placement!(cohort:, curriculum:, languages_on:, action:, actor:)
      nil
    end

    # Also accepts the legacy confirm_python_change_to for deploy skew.
    def self.exercise_save!(block:, before:, after:, actor:, confirm_language_change_to: nil, confirm_python_change_to: nil)
      nil
    end

    def self.submission_files!(block:, learner:, cohort:, files:, entry_path:, replacing: nil)
      nil
    end

    def self.text_only_submission!(block:, replaced_submission:)
      nil
    end

    # Returns [[cohort, language], ...] for counted, unswitched cohorts.
    def self.course_rule_gaps(curriculum:)
      []
    end
  end
end
