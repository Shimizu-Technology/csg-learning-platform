# Validates the reusable fields explicitly. Request data never becomes cohort
# settings, staff assignments, or live event attributes by mass assignment.
class ClassTemplateDefaults
  class Invalid < StandardError; end

  DELIVERIES = %w[program guided self_paced].freeze
  KEY = /\A[a-z][a-z0-9_-]{0,39}\z/
  ANCHOR = /\A(?:start_date|end_date|date:[a-z][a-z0-9_-]{0,39}|phase:[a-z][a-z0-9_-]{0,39}:(?:start|end)|module:[1-9][0-9]*:(?:start|end))\z/
  LINK = %r{
    (?:
      [a-z][a-z0-9+.-]*:// | \bwww\. |
      \b(?:[a-z0-9-]+\.)*zoom\.us/j/ | \bmeet\.google\.com/ |
      \bteams\.microsoft\.com/l/meetup-join\b | \b(?:[a-z0-9-]+\.)*webex\.com/meet\b
    )[^\s<>"']*
  }ix
  MEETINGS = {
    "duration_minutes" => 1..1440, "weeks" => 1..104,
    "max_student_changes" => 0..100, "reschedule_cutoff_hours" => 0..8760
  }.freeze

  def self.strip_links(text)
    text&.gsub(/[ \t]*#{LINK}(?:[ \t]*(?=["']))?/, "")&.strip.presence
  end

  def initialize(attributes, modules:)
    @input = object(attributes, "Defaults")
    @modules = modules.index_by(&:id)
  end

  def call
    attendance = object(@input.fetch("attendance", {}), "Attendance").slice(*AttendanceSettings::COHORT_KEYS).compact
    AttendanceSettings.validate!(attendance)
    {
      "course_delivery" => choice(@input["course_delivery"], DELIVERIES, "Delivery type"),
      "require_end_date" => boolean(@input, "require_end_date", false),
      "end" => binding(@input["end"]),
      "date_inputs" => keyed_rows("date_inputs") { |row| label(row).merge("required" => boolean(row, "required", true)) },
      "modules" => module_rows,
      "phases" => keyed_rows("phases") { |row| phase(row) },
      "roles" => keyed_rows("roles") { |row| role(row) },
      "chat" => keyed_rows("chat") { |row| label(row).merge("visibility" => choice(row["visibility"], %w[cohort staff], "Chat visibility")) },
      "sessions" => rows(@input, "sessions").map { |row| session(row) },
      "meetings" => meetings,
      "attendance" => attendance,
      "reminders" => object(@input.fetch("reminders", {}), "Reminders").slice("learner_nudges").transform_values { |value| boolean_value(value, "Learner reminders") },
      "checklist" => keyed_rows("checklist") { |row| label(row) }
    }
  rescue ArgumentError => error
    raise Invalid, error.message
  end

  private

  def keyed_rows(field)
    result = rows(@input, field).map do |row|
      key = row["key"]
      raise Invalid, "#{field.humanize} needs a stable key" unless key.is_a?(String) && key.match?(KEY)

      yield(row).merge("key" => key)
    end
    raise Invalid, "#{field.humanize} keys must be unique" unless result.pluck("key").uniq.size == result.size

    result
  end

  def module_rows
    submitted = rows(@input, "modules", limit: 500).index_by do |row|
      id = integer(row["module_id"], 1..(2**63 - 1), "Module")
      raise Invalid, "Choose modules from the selected curriculum" unless @modules.key?(id)

      id
    end
    raise Invalid, "A module can only be configured once" if submitted.size != Array(@input["modules"]).size

    @modules.values.map do |mod|
      row = submitted.fetch(mod.id, {})
      {
        "module_id" => mod.id, "name" => mod.name, "assigned" => boolean(row, "assigned", !@input.key?("modules")),
        "release_pattern" => mod.schedule_days, "start" => binding(row["start"]),
        "day_offset" => mod.day_offset
      }
    end
  end

  def role(row)
    label(row).merge("required" => boolean(row, "required", true),
      "title" => string(row["title"], "Staff role title", 120, optional: true)).compact
  end

  def phase(row)
    ids = row.fetch("module_ids", [])
    raise Invalid, "Choose phase modules from the selected curriculum" unless ids.is_a?(Array) && ids.all? { |id| @modules.key?(id) }

    label(row).merge("start" => binding(row["start"]), "end" => binding(row["end"]), "module_ids" => ids.uniq)
  end

  def session(row)
    title = string(row["title"], "Session title", 120)
    description = string(row["description"], "Session description", 2000, optional: true)
    if [ title, description ].compact.any? { |value| value.match?(LINK) }
      raise Invalid, "Leave links out of reusable session text"
    end

    time = row["local_time"]
    raise Invalid, "Choose a session time in HH:MM format" unless time.is_a?(String) && /\A(?:[01]\d|2[0-3]):[0-5]\d\z/.match?(time)

    {
      "event_kind" => choice(row["event_kind"], %w[live_class office_hours], "Session type"),
      "title" => title, "description" => description, "local_time" => time,
      "date" => binding(row["date"]),
      "duration_minutes" => integer(row["duration_minutes"], 1..1440, "Session duration"),
      "recurrence" => choice(row["recurrence"], %w[once weekly], "Session recurrence")
    }
  end

  def meetings
    return if @input["meetings"].nil?

    row = object(@input["meetings"], "Meetings")
    row.slice(*MEETINGS.keys).to_h { |key, value| [ key, integer(value, MEETINGS.fetch(key), key.humanize) ] }
  end

  def binding(value)
    return if value.nil?

    row = object(value, "Date binding")
    anchor = row["anchor"]
    raise Invalid, "Choose a valid date anchor" unless anchor.is_a?(String) && anchor.match?(ANCHOR)

    { "anchor" => anchor, "offset_days" => integer(row.fetch("offset_days", 0), -3650..3650, "Date offset") }
  end

  def rows(input, key, limit: 100)
    value = input.fetch(key, [])
    raise Invalid, "#{key.humanize} must be a list of at most #{limit} items" unless value.is_a?(Array) && value.size <= limit

    value.map { |row| object(row, key.humanize) }
  end

  def object(value, field)
    raise Invalid, "#{field} must be an object" unless value.is_a?(Hash)

    value
  end

  def label(row)
    { "label" => string(row["label"], "Label", 120) }
  end

  def string(value, field, limit, optional: false)
    return if optional && (value.nil? || value == "")

    raise Invalid, "#{field} must be 1–#{limit} characters" unless value.is_a?(String) && value.strip.size.between?(1, limit)

    value.strip
  end

  def choice(value, choices, field)
    raise Invalid, "Choose a valid #{field.downcase}" unless choices.include?(value)

    value
  end

  def integer(value, range, field)
    raise Invalid, "#{field} is outside the allowed range" unless value.is_a?(Integer) && range.cover?(value)

    value
  end

  def boolean(row, field, default)
    boolean_value(row.fetch(field, default), field.humanize)
  end

  def boolean_value(value, field)
    raise Invalid, "#{field} must be on or off" unless [ true, false ].include?(value)

    value
  end
end
