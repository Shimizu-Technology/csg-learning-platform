class CalendarIcalendar
  def self.serialize(events)
    lines = [ "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Learning Platform//Private Calendar//EN", "CALSCALE:GREGORIAN" ]
    events.each do |event|
      changed = timestamp(event.changed_at)
      lines.concat([
        "BEGIN:VEVENT", "UID:#{event.uid}", "DTSTAMP:#{changed}", "LAST-MODIFIED:#{changed}",
        "DTSTART:#{timestamp(event.starts_at)}", "SUMMARY:#{escape_text(event.title)}", "URL:#{event.url}",
        "END:VEVENT"
      ])
    end
    lines << "END:VCALENDAR"
    lines.map { |line| fold(line) }.join("\r\n") + "\r\n"
  end

  def self.timestamp(time)
    time.utc.strftime("%Y%m%dT%H%M%SZ")
  end
  private_class_method :timestamp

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
