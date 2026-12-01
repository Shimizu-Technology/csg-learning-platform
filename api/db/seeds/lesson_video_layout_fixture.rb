# Opt-in synthetic lesson for a disposable development or test database.
module LessonVideoLayoutFixture
  def self.build!(curriculum_module:)
    data = JSON.parse(Rails.root.join("../fixtures/lesson-video-layout.json").read)
    Lesson.transaction do
      lesson = curriculum_module.all_lessons.create!(title: data.fetch("title"), lesson_type: :video, video_layout: "steps")
      lesson.content_blocks.create!(block_type: :recording, position: 4, title: data.dig("extra", "title"), video_url: "https://example.test/recording",
        metadata: { optional_extra: true })
      data.fetch("parts").each_with_index do |part, index|
        video = lesson.content_blocks.create!(block_type: :video, position: index, title: part.fetch("title"), video_url: "https://example.test/video/#{index + 1}")
        lesson.content_blocks.create!(block_type: :text, position: index + 5, title: part.fetch("section"),
          body: "## #{part.fetch('section')}\n\n<div data-lesson-video=\"#{video.id}\"></div>\n\n#{part.fetch('instructions')}")
      end
      lesson.ensure_required_teaching_content!
      lesson
    end
  end
end
