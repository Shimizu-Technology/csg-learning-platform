require "test_helper"
require Rails.root.join("db/seeds/lesson_video_layout_fixture")

class LessonVideoLayoutTest < ActiveSupport::TestCase
  setup do
    @curriculum = Curriculum.create!(name: "Synthetic video layout curriculum")
    mod = @curriculum.modules.create!(name: "React", position: 0)
    @lesson = LessonVideoLayoutFixture.build!(curriculum_module: mod)
  end

  test "four placed parts retain block identity and the recording is excluded from completion" do
    videos = @lesson.content_blocks.select(&:video?)
    assert_equal 4, videos.length
    assert videos.all? { |video| @lesson.completion_block_ids.include?(video.id) }
    assert_not_includes @lesson.completion_block_ids, @lesson.content_blocks.find_by!(block_type: :recording).id
    assert_equal "stacked", Lesson.new.video_layout
    assert_not @lesson.update(video_layout: "unknown")
  end

  test "marker remapping preserves inline, fenced, and HTML code" do
    marker = %(<div data-lesson-video="41"></div>)
    body = "Sample `#{marker}`

```html
#{marker}
```

<pre><code>#{marker}</code></pre>

#{marker}"
    expected = body.sub(/#{Regexp.escape(marker)}\z/, %(<div data-lesson-video="42"></div>))
    assert_equal expected, LessonVideoMarkers.remap(body, { 41 => 42 })
    drafts = body.gsub('="41"', '="draft-new-1"')
    assert_equal drafts.sub(/<div data-lesson-video="draft-new-1"><\/div>\z/, %(<div data-lesson-video="42"></div>)),
      LessonVideoMarkers.resolve_drafts(drafts, { "new-1" => 42 })
  end

  test "code exclusion spans HTML blocks and ends before the next placement" do
    marker = %(<div data-lesson-video="41"></div>)
    example = "Reading\n\n<div><pre><code>\nSample code\n\n#{marker}\n\n</code></pre></div>"
    body = "#{example}\n\n#{marker}"
    assert_equal "#{example}\n\n<div data-lesson-video=\"42\"></div>", LessonVideoMarkers.remap(body, { 41 => 42 })
    draft_example = example.gsub('="41"', '="draft-new-1"')
    draft_body = "#{draft_example}\n\n<div data-lesson-video=\"draft-new-1\"></div>"
    assert_equal "#{draft_example}\n\n<div data-lesson-video=\"42\"></div>", LessonVideoMarkers.resolve_drafts(draft_body, { "new-1" => 42 })
  end

  test "the curriculum copy rewrites all four placements to the copied videos" do
    copied = AuthoringContentClone.new(source: @curriculum, name: "Video curriculum copy").call
    lesson = copied.modules.sole.lessons.sole
    assert_equal "steps", lesson.video_layout
    videos = lesson.content_blocks.select(&:video?)
    bodies = lesson.content_blocks.select(&:text?)
    assert_equal 4, bodies.length
    assert_empty videos.map(&:id) & @lesson.content_blocks.ids
    bodies.zip(videos).each do |body, video|
      assert_includes body.body, %(<div data-lesson-video="#{video.id}"></div>)
    end
    assert lesson.content_blocks.find_by!(block_type: :recording).optional_extra?
  end

  test "Show under markers in an HTML body remap and resolve, leaving the rest byte-identical" do
    body = [
      "<h2>Render the starting tasks</h2>",
      "<p>Create a TaskList component.</p>",
      %(<div data-lesson-video="41"></div>),
      "<h3>Check the output</h3>",
      "<ul><li>Four tasks show.</li></ul>",
      %(<div data-lesson-video="draft-new-1"></div>),
      "<pre><code>&lt;h2&gt;x&lt;/h2&gt;\n<div data-lesson-video=\"41\"></div></code></pre>"
    ].join("\n")
    remapped = LessonVideoMarkers.remap(body, { 41 => 42 })
    assert_equal body.sub(%(</p>\n<div data-lesson-video="41">), %(</p>\n<div data-lesson-video="42">)), remapped
    resolved = LessonVideoMarkers.resolve_drafts(remapped, { "new-1" => 43 })
    assert_equal remapped.sub(%(="draft-new-1"), %(="43")), resolved
  end

  test "remapping and resolving CRLF placements preserves the rest of the Markdown and HTML bodies" do
    saved = %(<div data-lesson-video="41"></div>)
    draft = %(<div data-lesson-video="draft-new-1"></div>)
    endings = [ "<p>Keep this text.</p>", "" ]
    markdown = [ "## Setup", "", "```html", saved, draft, "```", "", saved, "", draft, "", *endings ]
    html = [ "<h2>Setup</h2>", "<pre>", saved, draft, "</pre>", saved, draft, *endings ]

    [ markdown, html ].each do |lines|
      body = lines.join("\r\n")
      remapped = LessonVideoMarkers.remap(body, { 41 => 42 })
      resolved = LessonVideoMarkers.resolve_drafts(remapped, { "new-1" => 43 })

      expected = lines.dup
      expected[expected.rindex(saved)] = %(<div data-lesson-video="42"></div>)
      assert_equal expected.join("\r\n"), remapped
      expected[expected.rindex(draft)] = %(<div data-lesson-video="43"></div>)
      assert_equal expected.join("\r\n"), resolved
    end
  end
end
