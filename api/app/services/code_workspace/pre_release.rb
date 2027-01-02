module CodeWorkspace
  # Stubs — later Wave 1 tickets fill in pre-release guard logic.
  module PreRelease
    def self.designated_test_course?(curriculum)
      false
    end

    # phase: :move or :before_commit
    def self.validate_copy_move!(locked_source:, copy:, cohort:, phase:)
      nil
    end

    def self.accepted?(school, wave)
      false
    end
  end
end
