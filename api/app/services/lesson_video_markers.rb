module LessonVideoMarkers
  MARKER = /(<div data-lesson-video=")(\d+)("><\/div>)/

  def self.resolve_drafts(body, ids)
    body&.gsub(/<div data-lesson-video="draft-([\w-]+)"><\/div>/) do
      id = ids.fetch(Regexp.last_match(1), 0)
      %(<div data-lesson-video="#{id}"></div>)
    end
  end

  def self.remap(body, ids)
    body&.gsub(MARKER) do
      before, id, after = Regexp.last_match.captures
      "#{before}#{ids.fetch(id.to_i, id)}#{after}"
    end
  end
end
