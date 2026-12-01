module LessonVideoMarkers
  MARKUP = /<!--[\s\S]*?-->|<!--|-->|<div data-lesson-video="(\d+|draft-[\w-]+)"><\/div>|<(?:"[^"]*"|'[^']*'|[^'">])*>/i
  PROTECTED_TAG = /\A<(pre|code|script|style|textarea)(?=\s|>)/i
  CLOSING_TAG = /\A<\/([a-z]+)\s*>\z/i

  def self.resolve_drafts(body, ids)
    rewrite(body) { |id| id.start_with?("draft-") ? ids.fetch(id.delete_prefix("draft-"), 0) : id }
  end

  def self.remap(body, ids)
    rewrite(body) { |id| id.start_with?("draft-") ? id : ids.fetch(id.to_i, id) }
  end

  def self.rewrite(body)
    return body unless body&.include?("data-lesson-video")

    lines = body.lines
    excluded = nil
    Commonmarker.parse(body).walk do |node|
      next unless %i[html_block html_inline].include?(node.type)

      position = node.source_position
      range = (position[:start_line] - 1)...position[:end_line]
      text = lines[range].join
      block = node.type == :html_block
      # Blank lines can split HTML blocks. Inline closing tags can end the
      # exclusion, but only complete markers in HTML blocks can be rewritten.
      unless block
        byte_end = text.bytesize - lines[range.end - 1].bytesize + position[:end_column]
        byte_start = position[:start_column] - 1
        text = text.byteslice(byte_start...byte_end)
      end
      rewritten = text.gsub(MARKUP) do |tag|
        id = Regexp.last_match(1)
        if excluded == :comment
          excluded = nil if tag == "-->"
        elsif excluded
          excluded = nil if tag[CLOSING_TAG, 1]&.downcase == excluded
        elsif tag == "<!--"
          excluded = :comment
        elsif (name = tag[PROTECTED_TAG, 1])
          excluded = name.downcase
        elsif block && id
          next tag.sub(%(="#{id}"), %(="#{yield id}"))
        end
        tag
      end
      lines[range] = rewritten.lines if block
    end
    lines.join
  end
  private_class_method :rewrite
end
