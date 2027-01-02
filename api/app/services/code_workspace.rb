# Shared core for the Wave 1+ coding workspace API modules.
module CodeWorkspace
  WAVES = {
    1 => %w[python ruby javascript].freeze,
    2 => %w[typescript sql web].freeze
  }.freeze

  def self.wave_of(language)
    WAVES.find { |_, languages| languages.include?(language) }&.first
  end

  # Refusal entries are exercises ({ id:, title:, lesson_title: }) and cohorts ({ id:, name: }),
  # plus hidden_cohort_count for cohorts the viewer cannot see.
  Refusal = Data.define(:code, :message, :exercises, :cohorts, :hidden_cohort_count) do
    def initialize(code:, message:, exercises: [], cohorts: [], hidden_cohort_count: 0)
      normalized_code = code.to_s
      unless Refusal::CODES.include?(normalized_code)
        raise ArgumentError, "Unknown refusal code: #{code.inspect}"
      end

      normalized_exercises = Array(exercises).dup
      unless normalized_exercises.all?(Hash)
        raise ArgumentError, "Refusal exercises must be Hash entries"
      end

      normalized_cohorts = Array(cohorts).dup
      unless normalized_cohorts.all?(Hash)
        raise ArgumentError, "Refusal cohorts must be Hash entries"
      end

      super(
        code: normalized_code,
        message: message.to_s,
        exercises: normalized_exercises.freeze,
        cohorts: normalized_cohorts.freeze,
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
