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

  # Recipient preferences can override this once the account stores a time zone.
  def self.viewer_zone_for(_recipient, school_zone:)
    school_zone
  end

  def self.format_for_viewer(at, recipient:, class_zone:, legacy_label: false)
    viewer_zone = viewer_zone_for(recipient, school_zone: class_zone)
    pattern = "%b %-d at %-I:%M %p"
    viewer_time = at.in_time_zone(viewer_zone).strftime(pattern)
    class_time = at.in_time_zone(class_zone).strftime(pattern)
    class_label = label(TZInfo::Timezone.get(class_zone), at: at)
    return "#{viewer_time} your time · #{class_time} class time (#{class_label})" if viewer_time != class_time

    legacy_label ? "#{class_time} #{class_label}" : class_time
  end

  def self.label(zone, at: Time.current)
    return "ChST" if zone.identifier == "Pacific/Guam"

    zone.period_for_utc(at.utc).abbreviation.to_s
  end
end
