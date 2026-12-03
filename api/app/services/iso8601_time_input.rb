class Iso8601TimeInput
  OFFSET_PATTERN = /(Z|[+-]\d{2}:?\d{2})\z/i
  CALENDAR_TIME_PATTERN = /\A(\d{4})-(\d{2})-(\d{2})T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?(?:Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)\z/i
  private_constant :OFFSET_PATTERN, :CALENDAR_TIME_PATTERN

  def self.explicit_offset?(value)
    value.to_s.strip.match?(OFFSET_PATTERN)
  end

  def self.parse_strict(value)
    match = CALENDAR_TIME_PATTERN.match(value) if value.is_a?(String)
    return unless match && Date.valid_date?(*match.captures.map(&:to_i), Date::GREGORIAN)

    Time.iso8601(value)
  rescue ArgumentError
    nil
  end
end
