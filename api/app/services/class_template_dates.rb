# Resolve calendar days before converting session wall times to instants.
# References can depend on other dates; a missing or cyclic anchor stays unset.
class ClassTemplateDates
  def initialize(defaults:, dates:, modules:, zone:)
    @defaults = defaults
    @dates = dates
    @modules = modules
    @zone = ActiveSupport::TimeZone[zone]
    @module_defaults = defaults.fetch("modules").index_by { |row| row.fetch("module_id").to_s }
    @phases = defaults.fetch("phases").index_by { |row| row.fetch("key") }
    @resolved = dates.except("end_date").dup
    @resolving = Set.new
    discard_inverted_phases
  end

  def resolve(anchor)
    return @resolved[anchor] if @resolved.key?(anchor)
    return unless @resolving.add?(anchor)

    begin
      @resolved[anchor] = calculate(anchor)
    ensure
      @resolving.delete(anchor)
    end
  end

  def rebase(binding)
    return unless binding

    date = resolve(binding.fetch("anchor"))
    date + binding.fetch("offset_days") if date
  end

  def session_time(date, wall_time)
    return unless date

    hour, minute = wall_time.split(":").map(&:to_i)
    self.class.session_time(@zone, date, hour, minute)
  end

  def self.session_time(zone, date, hour, minute, second = 0)
    local = zone.local(date.year, date.month, date.day, hour, minute, second)
    # A nonexistent wall time needs staff review instead of silently shifting it.
    local if local.to_date == date && local.hour == hour && local.min == minute
  end

  private

  def calculate(anchor)
    return cohort_end if anchor == "end_date"

    kind, key, edge = anchor.split(":")
    case kind
    when "module"
      module_date(key, edge)
    when "phase"
      rebase(@phases.dig(key, edge))
    end
  end

  def cohort_end
    value = @dates["end_date"] || rebase(@defaults["end"])
    value if value && value >= @dates.fetch("start_date")
  end

  def discard_inverted_phases
    invalid_anchors = @phases.flat_map do |key, phase|
      next [] unless phase["end"]

      start_anchor = "phase:#{key}:start"
      end_anchor = "phase:#{key}:end"
      start = resolve(start_anchor)
      finish = resolve(end_anchor)
      start && finish && start > finish ? [ start_anchor, end_anchor ] : []
    end
    return if invalid_anchors.empty?

    # Recompute derived dates so nothing can inherit an invalid phase edge.
    @resolved = @dates.except("end_date").merge(invalid_anchors.index_with(nil))
  end

  def module_date(key, edge)
    mod = @modules[key]
    row = @module_defaults[key]
    return unless mod && row&.fetch("assigned") && row["release_pattern"] == mod.schedule_days

    if edge == "end"
      start = resolve("module:#{key}:start")
      last_release = mod.lessons.map(&:release_day).max
      start + mod.calendar_offset_for(last_release) if start && last_release
    else
      date = row["start"] ? rebase(row["start"]) : @dates.fetch("start_date") + row.fetch("day_offset")
      mod.next_start_date_on_or_after(date) if date
    end
  end
end
