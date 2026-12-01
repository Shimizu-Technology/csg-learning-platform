module LessonVideoMarkers
  MARKUP = /<!--[\s\S]*?-->|<(pre|code|script|style|textarea)\b[^>]*>[\s\S]*?(?:<\/\1\s*>|\z)|<div data-lesson-video="(\d+|draft-[\w-]+)"><\/div>|<(?:"[^"]*"|'[^']*'|[^'">])*>/i

  def self.resolve_drafts(body, ids)
    rewrite(body) { |id| id.start_with?("draft-") ? ids.fetch(id.delete_prefix("draft-"), 0) : id }
  end

  def self.remap(body, ids)
    rewrite(body) { |id| id.start_with?("draft-") ? id : ids.fetch(id.to_i, id) }
  end

  def self.rewrite(body)
    return body unless body&.include?("data-lesson-video")

    lines = body.lines
    Commonmarker.parse(body).walk do |node|
      next unless node.type == :html_block

      position = node.source_position
      range = (position[:start_line] - 1)...position[:end_line]
      lines[range] = lines[range].join.gsub(MARKUP) do |match|
        id = Regexp.last_match(2)
        id ? match.sub(%(="#{id}"), %(="#{yield id}")) : match
      end.lines
    end
    lines.join
  end
  private_class_method :rewrite
end
