# Shared core for the Wave 1+ coding workspace API modules.
module CodeWorkspace
  WAVES = {
    1 => %w[python ruby javascript].freeze,
    2 => %w[typescript sql web].freeze
  }.freeze

  def self.wave_of(language)
    WAVES.find { |_, languages| languages.include?(language) }&.first
  end

  Refusal = Data.define(:code, :message, :exercises, :cohorts, :hidden_cohort_count) do
    def initialize(code:, message:, exercises: [], cohorts: [], hidden_cohort_count: 0)
      super(
        code: code.to_s,
        message: message.to_s,
        exercises: Array(exercises).freeze,
        cohorts: Array(cohorts).freeze,
        hidden_cohort_count: hidden_cohort_count.to_i
      )
    end

    def to_response_body
      {
        error: code,
        message: message,
        exercises: exercises,
        cohorts: cohorts,
        hidden_cohort_count: hidden_cohort_count
      }
    end
  end

  Refusal.const_set(:CODES, %w[
    workspace_not_released
    workspace_pre_release
    workspace_started
    workspace_school_off_blocked
    workspace_course_rule
    workspace_make_new_exercise
    workspace_open_on_web
    workspace_pending_staff
    workspace_save_from_old_tab
    workspace_files_mismatch
  ].freeze)

  class Refused < StandardError
    attr_reader :refusal

    def initialize(refusal)
      @refusal = refusal
      super(refusal.message)
    end
  end
end
