# Boot-time school calendar configuration. Keep Rails' global UTC default.
module SchoolTime
  def self.configure(value = ENV["SCHOOL_TIME_ZONE"].presence || "Pacific/Guam")
    zone = TZInfo::Timezone.get(value)
    { time_zone: zone.identifier, time_zone_label: label(zone) }
  rescue TZInfo::InvalidTimezoneIdentifier
    raise ArgumentError, "Invalid SCHOOL_TIME_ZONE: #{value.inspect}; use an IANA timezone such as Pacific/Guam"
  end

  def self.business_day_location
    zone = Rails.application.config.x.school.time_zone
    zone == "Pacific/Guam" ? "Guam" : zone.split("/").last.tr("_", " ")
  end

  def self.viewer_zone_for(recipient, school_zone:)
    recipient&.time_zone || school_zone
  end

  # Keep legacy payloads unchanged when a saved clock matches the class clock.
  def self.viewer_zone_override(recipient, school_zone:)
    zone = viewer_zone_for(recipient, school_zone: school_zone)
    zone unless zone == school_zone
  end

  def self.staff_learner_zone(learner, staff:, school_zone:)
    learner_zone = viewer_zone_for(learner, school_zone: school_zone)
    staff_zone = viewer_zone_for(staff, school_zone: school_zone)
    learner_zone if learner_zone != school_zone || learner_zone != staff_zone
  end

  def self.format_for_viewer(at, recipient:, class_zone:, legacy_label: false, pattern: "%b %-d at %-I:%M %p")
    paired = format_zone_pair(at, recipient: recipient, class_zone: class_zone, pattern: pattern)
    return paired if paired

    class_time = at.in_time_zone(class_zone).strftime(pattern)
    legacy_label ? "#{class_time} #{label(TZInfo::Timezone.get(class_zone), at: at)}" : class_time
  end

  def self.format_zone_pair(at, recipient:, class_zone:, pattern:)
    viewer_zone = viewer_zone_override(recipient, school_zone: class_zone)
    return unless viewer_zone

    viewer_time = at.in_time_zone(viewer_zone).strftime(pattern)
    class_time = at.in_time_zone(class_zone).strftime(pattern)
    return if viewer_time == class_time

    class_label = class_zone == "America/Chicago" ? "CT" : label(TZInfo::Timezone.get(class_zone), at: at)
    class_label = class_zone.split("/").last.tr("_", " ") if class_label.match?(/\A(?:GMT|UTC)?[+-]/)
    "#{viewer_time} your time · #{class_time} class time (#{class_label})"
  end

  def self.label(zone, at: Time.current)
    return "ChST" if zone.identifier == "Pacific/Guam"

    zone.period_for_utc(at.utc).abbreviation.to_s
  end
end
