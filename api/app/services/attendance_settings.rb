module AttendanceSettings
  THRESHOLD = "attendance_absence_threshold".freeze
  LATES = "attendance_lates_per_absence".freeze
  NOTIFY_OBSERVERS = "attendance_notify_observers".freeze
  DEFAULT_THRESHOLD = 3
  SCHOOL_KEYS = [ THRESHOLD, NOTIFY_OBSERVERS ].freeze
  COHORT_KEYS = [ THRESHOLD, LATES ].freeze

  module_function

  def threshold(cohort, school_setting)
    value = cohort.settings.to_h[THRESHOLD]
    valid_threshold?(value) ? value : school_threshold(school_setting)
  end

  def school_threshold(school_setting)
    value = school_setting&.features&.fetch(THRESHOLD, nil)
    valid_threshold?(value) ? value : DEFAULT_THRESHOLD
  end

  def lates_per_absence(cohort)
    value = cohort.settings.to_h[LATES]
    value if valid_lates?(value)
  end

  def notify_observers?(school_setting)
    school_setting&.features&.fetch(NOTIFY_OBSERVERS, nil) == true
  end

  def valid_threshold?(value)
    value.is_a?(Integer) && (1..20).cover?(value)
  end

  def valid_lates?(value)
    value.is_a?(Integer) && value.positive?
  end

  def validate!(values)
    if !values[THRESHOLD].nil? && !valid_threshold?(values[THRESHOLD])
      raise ArgumentError, "Attendance absence threshold must be a whole number from 1 to 20"
    end
    if !values[LATES].nil? && !valid_lates?(values[LATES])
      raise ArgumentError, "Lates per absence must be a positive whole number"
    end
    if values.key?(NOTIFY_OBSERVERS) && ![ true, false ].include?(values[NOTIFY_OBSERVERS])
      raise ArgumentError, "Notify observers of attendance escalations must be on or off"
    end
  end
end
