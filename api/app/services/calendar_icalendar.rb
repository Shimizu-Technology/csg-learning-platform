class CalendarIcalendar
  # A recent epoch leaves headroom in iCalendar's signed 32-bit sequence field.
  REVISION_EPOCH = Time.utc(2020).to_i
  MAX_SEQUENCE = 2_147_483_647

  def self.serialize(events)
    lines = [ "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Learning Platform//Private Calendar//EN", "CALSCALE:GREGORIAN" ]
    events.each do |event|
      changed = timestamp(event.changed_at)
      lines.concat([
        "BEGIN:VEVENT", "UID:#{event.uid}", "DTSTAMP:#{changed}", "LAST-MODIFIED:#{changed}",
        "SEQUENCE:#{(event.changed_at.to_i - REVISION_EPOCH).clamp(0, MAX_SEQUENCE)}",
        "DTSTART:#{timestamp(event.starts_at)}"
      ])
      lines << "DTEND:#{timestamp(event.ends_at)}" if event.ends_at
      lines.concat([ "SUMMARY:#{escape_text(summary(event.title))}", "URL:#{event.url}", "END:VEVENT" ])
    end
    lines << "END:VCALENDAR"
    lines.map { |line| fold(line) }.join("\r\n") + "\r\n"
  end

  def self.timestamp(time)
    time.utc.strftime("%Y%m%dT%H%M%SZ")
  end
  private_class_method :timestamp

  def self.summary(title)
    # Session titles are editable and sometimes contain pasted meeting links.
    title.gsub(%r{https?://[^\s<>"']+}i, "").strip.presence || "Calendar event"
  end
  private_class_method :summary

  def self.escape_text(value)
    value.gsub(/\r\n?|\n|[\\;,]/) { |char| char.include?("\r") || char == "\n" ? "\\n" : "\\#{char}" }
      .delete("\x00-\x08\x0B\x0C\x0E-\x1F\x7F")
  end
  private_class_method :escape_text

  def self.fold(line)
    return line if line.bytesize <= 75

    folded = +""
    column = 0
    line.each_char do |char|
      if column + char.bytesize > 75
        folded << "\r\n "
        column = 1
      end
      folded << char
      column += char.bytesize
    end
    folded
  end
  private_class_method :fold
end
