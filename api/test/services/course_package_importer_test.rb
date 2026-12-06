require "test_helper"
require_relative "../support/course_package_fixture"

class CoursePackageImporterTest < ActiveSupport::TestCase
  include CoursePackageFixture

  test "a revision can make an extra-first lesson required while importing its reading" do
    data = package
    lesson_data = data.fetch("modules").first.fetch("lessons").first
    reading = lesson_data.fetch("blocks").pop
    lesson_data["required"] = false
    curriculum = Curriculum.find(CoursePackageImporter.new(data).call.fetch(:curriculum_id))
    lesson = curriculum.modules.first.lessons.find_by!(title: lesson_data.fetch("title"))
    video = lesson.content_blocks.sole
    video.update!(metadata: video.metadata.merge("optional_extra" => true))

    data["revision"] = "2026-10-05"
    lesson_data["required"] = true
    lesson_data.fetch("blocks") << reading
    CoursePackageImporter.new(data).call

    lesson.reload
    extra, required = lesson.content_blocks.to_a
    assert lesson.required?
    assert extra.optional_extra?
    assert_equal [ required.id ], lesson.completion_block_ids
  end

  test "Mon–Thu package previews and imports the Thursday to Monday boundary" do
    data = package
    mod = data.fetch("modules").first
    mod["schedule_days"] = "mon_thu"
    mod.fetch("lessons").zip([ 3, 7 ]) { |lesson, day| lesson["release_day"] = day }
    importer = CoursePackageImporter.new(data)
    assert_equal 2, importer.preview[:lessons]
    saved = Curriculum.find(importer.call[:curriculum_id]).modules.first
    assert_equal "mon_thu", saved.schedule_days
    assert_equal [ 3, 7 ], saved.lessons.pluck(:release_day)

    mod.fetch("lessons").first["release_day"] = 4
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(data).preview }
  end

  test "preview is read only and imported answers stay separate from body" do
    data = package
    assert_no_difference [ "Curriculum.count", "Lesson.count", "ContentBlock.count" ] do
      assert_equal 2, CoursePackageImporter.new(data).preview[:lessons]
    end
    result = CoursePackageImporter.new(data).call
    curriculum = Curriculum.find(result[:curriculum_id])
    assert curriculum.draft?
    assert_empty curriculum.cohorts
    assert_equal "Fictional practice", curriculum.description
    assert_equal "Learn first", curriculum.modules.first.description
    block = curriculum.modules.first.lessons.last.content_blocks.first
    assert_equal "Staff answer", block.solution
    refute_includes block.body, "Staff answer"
    assert block.submission_type_text_submission?
  end

  test "repeating a package preserves identities and attached video" do
    importer = CoursePackageImporter.new(package)
    first = importer.call
    curriculum = Curriculum.find(first[:curriculum_id])
    block = curriculum.modules.first.lessons.first.content_blocks.first
    block.update!(video_url: "https://example.com/practice.mp4")
    assert_no_difference [ "Curriculum.count", "Lesson.count", "ContentBlock.count" ] do
      assert_equal({ curriculum_id: curriculum.id, unchanged: true }, importer.call)
    end
    assert_equal "https://example.com/practice.mp4", block.reload.video_url
  end

  test "new revision updates an unassigned draft and keeps media" do
    first = CoursePackageImporter.new(package).call
    curriculum = Curriculum.find(first[:curriculum_id])
    video = curriculum.modules.first.lessons.first.content_blocks.first
    video.update!(video_url: "https://example.com/practice.mp4")
    revised = package
    revised["revision"] = "2026-10-05"
    revised["modules"][0]["lessons"][0]["blocks"][1]["body"] = "New explanation"
    assert_no_difference [ "Curriculum.count", "Lesson.count", "ContentBlock.count" ] do
      CoursePackageImporter.new(revised).call
    end
    assert_equal "New explanation", curriculum.modules.first.lessons.first.content_blocks.last.reload.body
    assert_equal "https://example.com/practice.mp4", video.reload.video_url
  end

  test "changed content requires revision and cannot overwrite assigned or active material" do
    first = CoursePackageImporter.new(package).call
    revised = package
    revised["description"] = "Changed"
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(revised).call }
    revised["revision"] = "2026-10-05"
    curriculum = Curriculum.find(first[:curriculum_id])
    curriculum.update!(status: :active)
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(revised).call }
    curriculum.update!(status: :draft)
    Cohort.create!(curriculum: curriculum, name: "Upcoming empty pilot", start_date: Date.current, end_date: Date.current + 20)
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(revised).call }
    assert_equal "Fictional practice", curriculum.reload.description
  end

  test "revision preserves manual lesson edits by rejecting an overwrite" do
    first = CoursePackageImporter.new(package).call
    curriculum = Curriculum.find(first[:curriculum_id])
    block = curriculum.modules.first.lessons.first.content_blocks.last
    block.update!(body: "Staff correction")
    revised = package
    revised["revision"] = "2026-10-05"
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(revised).call }
    assert_equal "Staff correction", block.reload.body
  end

  test "revision rejects manually added or deleted structure and submission settings" do
    mutations = [
      ->(curriculum) { curriculum.modules.first.lessons.create!(title: "Staff empty lesson", lesson_type: :reading, position: 4, release_day: 2) },
      ->(curriculum) { curriculum.modules.first.lessons.last.destroy! },
      ->(curriculum) { curriculum.modules.first.lessons.first.content_blocks.first.destroy! },
      ->(curriculum) { curriculum.modules.first.lessons.last.content_blocks.first.update!(submission_config: { "staff_setting" => true }) }
    ]
    mutations.each_with_index do |mutation, index|
      data = package
      data["key"] = "structure-#{index}"
      first = CoursePackageImporter.new(data).call
      curriculum = Curriculum.find(first[:curriculum_id])
      mutation.call(curriculum)
      data["revision"] = "2026-10-05"
      assert_no_difference [ "Lesson.count", "ContentBlock.count" ] do
        assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(data).call }
      end
    end
  end

  test "imports usable project criteria and preserves rubric identity across a revision" do
    data = package
    data["modules"][0]["lessons"][1]["blocks"][0]["rubric"] = { "title" => "Project", "criteria" => Array.new(12) { |index| { "title" => index.zero? ? "Explain" : "Criterion #{index}", "description" => "Explain a changed-data result" } } }
    first = CoursePackageImporter.new(data).call
    block = Curriculum.find(first[:curriculum_id]).modules.first.lessons.last.content_blocks.first
    rubric_id = block.rubric_id
    assert_equal "Explain", block.rubric.rubric_criteria.first.title
    data["revision"] = "2026-10-05"
    data["modules"][0]["lessons"][1]["blocks"][0]["rubric"]["criteria"][0]["description"] = "Explain two changed-data results"
    assert_no_difference "Rubric.count" do
      CoursePackageImporter.new(data).call
    end
    assert_equal rubric_id, block.reload.rubric_id
    assert_equal 12, block.rubric.rubric_criteria.count
    assert_equal "Explain two changed-data results", block.rubric.rubric_criteria.first.description
    block.rubric.rubric_criteria.first.update!(description: "Staff revision")
    data["revision"] = "2026-10-06"
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(data).call }
  end

  test "invalid nested data creates nothing" do
    invalids = []
    bad = package; bad["modules"][0]["lessons"][0]["release_day"] = 21; invalids << bad
    bad = package; bad["modules"][0]["lessons"] << bad["modules"][0]["lessons"][0].deep_dup; invalids << bad
    bad = package; bad["modules"][0]["lessons"][0]["required"] = "false"; invalids << bad
    bad = package; bad["modules"][0]["lessons"][0]["blocks"][0]["s3_video_key"] = "foreign"; invalids << bad
    bad = package; bad["modules"][0]["lessons"][0]["blocks"] = [ "not an object" ]; invalids << bad
    assert_no_difference [ "Curriculum.count", "Lesson.count", "ContentBlock.count" ] do
      invalids.each { |data| assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(data).call } }
    end
  end

  test "package cannot remove lessons from an existing draft" do
    first = CoursePackageImporter.new(package).call
    revised = package
    revised["revision"] = "2026-10-05"
    revised["modules"][0]["lessons"].pop
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(revised).call }
    assert_equal 2, Curriculum.find(first[:curriculum_id]).modules.first.lessons.count
  end

  test "module_type defaults to workshop and accepts valid overrides" do
    default_import = CoursePackageImporter.new(package).call
    assert Curriculum.find(default_import[:curriculum_id]).modules.first.workshop?

    custom = package
    custom["key"] = "recording-course"
    custom["modules"][0]["module_type"] = "recording"
    custom_import = CoursePackageImporter.new(custom).call
    assert Curriculum.find(custom_import[:curriculum_id]).modules.first.recording?

    invalid = package
    invalid["key"] = "bad-module-type"
    invalid["modules"][0]["module_type"] = "unknown_type"
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(invalid).call }

    nil_type = package
    nil_type["key"] = "nil-module-type"
    nil_type["modules"][0]["module_type"] = nil
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(nil_type).call }
  end

  test "omitted module_type and explicit workshop produce identical digests while transitions respect revisions and manual edits" do
    # 1. Omitted -> explicit "workshop" (at end and in converter key order) at same revision is a no-op
    first = CoursePackageImporter.new(package).call
    curriculum = Curriculum.find(first[:curriculum_id])

    explicit_end = package
    explicit_end["modules"][0]["module_type"] = "workshop"
    assert_equal true, CoursePackageImporter.new(explicit_end).preview[:unchanged]
    assert_equal({ curriculum_id: curriculum.id, unchanged: true }, CoursePackageImporter.new(explicit_end).call)

    explicit_mid = package
    mod = explicit_mid["modules"][0]
    explicit_mid["modules"][0] = {
      "key" => mod["key"],
      "title" => mod["title"],
      "description" => mod["description"],
      "module_type" => "workshop",
      "total_days" => mod["total_days"],
      "schedule_days" => mod["schedule_days"],
      "lessons" => mod["lessons"]
    }
    assert_equal true, CoursePackageImporter.new(explicit_mid).preview[:unchanged]
    assert_equal({ curriculum_id: curriculum.id, unchanged: true }, CoursePackageImporter.new(explicit_mid).call)

    # 2. Explicit "workshop" -> omitted at same revision is a no-op
    ws_pkg = package
    ws_pkg["key"] = "explicit-workshop-first"
    ws_pkg["modules"][0]["module_type"] = "workshop"
    ws_first = CoursePackageImporter.new(ws_pkg).call
    ws_omitted = package
    ws_omitted["key"] = "explicit-workshop-first"
    assert_equal true, CoursePackageImporter.new(ws_omitted).preview[:unchanged]
    assert_equal({ curriculum_id: ws_first[:curriculum_id], unchanged: true }, CoursePackageImporter.new(ws_omitted).call)

    # 3. "recording" -> identical retry is a no-op; same revision omitted fails; newer revision omitted updates to workshop
    rec_pkg = package
    rec_pkg["key"] = "recording-to-default"
    rec_pkg["modules"][0]["module_type"] = "recording"
    rec_first = CoursePackageImporter.new(rec_pkg).call
    rec_curriculum = Curriculum.find(rec_first[:curriculum_id])
    assert rec_curriculum.modules.first.recording?

    assert_equal({ curriculum_id: rec_curriculum.id, unchanged: true }, CoursePackageImporter.new(rec_pkg).call)

    same_rev_omitted = package
    same_rev_omitted["key"] = "recording-to-default"
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(same_rev_omitted).call }

    newer_omitted = package
    newer_omitted["key"] = "recording-to-default"
    newer_omitted["revision"] = "2026-10-05"
    updated = CoursePackageImporter.new(newer_omitted).call
    assert_equal({ curriculum_id: rec_curriculum.id, unchanged: false }, updated)
    assert rec_curriculum.modules.first.reload.workshop?

    # 4. Manual edit conflict preservation when revising module_type
    rec_curriculum.modules.first.update!(module_type: :prework)
    conflict_rev = package
    conflict_rev["key"] = "recording-to-default"
    conflict_rev["revision"] = "2026-10-06"
    conflict_rev["modules"][0]["module_type"] = "recording"
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(conflict_rev).call }
    assert rec_curriculum.modules.first.reload.prework?
  end

  test "rejects app-managed S3 keys, s3 URIs, and HTTP(S) URLs in video and recording block bodies" do
    managed_values = [
      "content_videos/550e8400-e29b-41d4-a716-446655440000/lesson.mp4",
      "content_videos/block_12/20261004120000_clip.mp4",
      "recordings/cohort_4/20261004120000_deadbeef_session.mp4",
      "message_attachments/dm_9/550e8400-e29b-41d4-a716-446655440000/file.png",
      "course_resource_uploads/curriculum_2/token/archive.zip",
      "s3://csg-bucket/content_videos/clip.mp4",
      "https://vimeo.com/123456",
      "http://cdn.example.com/lesson.mp4",
      "Watch at https://example.com/watch?v=1",
      "Watch //user@vimeo.com/123",
      "Watch //[::1]/clip"
    ]

    %w[video recording].each do |block_type|
      managed_values.each do |value|
        bad = package
        bad["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = block_type
        bad["modules"][0]["lessons"][0]["blocks"][0]["body"] = value
        assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(bad).call }
      end

      # Empty placeholders remain valid
      placeholder = package
      placeholder["key"] = "#{block_type}-placeholder"
      placeholder["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = block_type
      placeholder["modules"][0]["lessons"][0]["blocks"][0]["body"] = ""
      assert_equal 2, CoursePackageImporter.new(placeholder).preview[:lessons]
    end

    # Teaching text, exercise, and checkpoint blocks referencing paths or HTTP(S) URLs remain allowed
    text_pkg = package
    text_pkg["key"] = "text-block-paths-and-urls"
    text_pkg["modules"][0]["lessons"][0]["blocks"][1]["body"] = "API endpoint: GET /recordings/123 and docs at https://docs.python.org/3/"
    text_pkg["modules"][0]["lessons"][1]["blocks"][0]["body"] = "Submit your repo at https://github.com/example/starter"
    assert_equal 2, CoursePackageImporter.new(text_pkg).preview[:lessons]
  end

  test "imports video_segments through lesson-editor path in chronological order and preserves idempotency and section credit" do
    data = package
    data["key"] = "recording-sections-package"
    data["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
    data["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Extended Q&A", "start_seconds" => 870, "end_seconds" => 1265, "required" => false },
      { "label" => "Intro to routes", "start_seconds" => 0, "end_seconds" => 312 },
      { "label" => "Controller actions", "start_seconds" => 312, "end_seconds" => 870, "required" => true }
    ]

    expected = [
      { "label" => "Intro to routes", "start_seconds" => 0, "end_seconds" => 312, "required" => true },
      { "label" => "Controller actions", "start_seconds" => 312, "end_seconds" => 870, "required" => true },
      { "label" => "Extended Q&A", "start_seconds" => 870, "end_seconds" => 1265, "required" => false }
    ]

    first = CoursePackageImporter.new(data).call
    curriculum = Curriculum.find(first[:curriculum_id])
    block = curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first

    assert_equal expected, block.metadata["video_segments"]
    assert_equal VideoSegmentSet::CURRENT_VERSION, block.metadata["video_segments_version"]
    assert_equal "staff_authored", block.metadata["video_segments_review_method"]
    assert_equal Date.current.iso8601, block.metadata["video_segments_reviewed_at"]

    # Attach media and verify LessonVideoSections progress credit works on imported ranges with persisted Progress
    block.update!(s3_video_key: "content_videos/550e8400-e29b-41d4-a716-446655440000/session.mp4")
    sections = LessonVideoSections.new(block)
    source = sections.sources.fetch("default")
    learner = User.create!(clerk_id: "section-credit-learner", email: "section-credit-learner@example.com", role: :student)
    progress = Progress.create!(user: learner, content_block: block, status: :in_progress, video_total_watched: 900)
    assert_empty sections.record(progress, source: source, reported: %w[0:312 312:870], reported_total: 900, duration: 1500)
    progress.save!
    assert_equal({ source => %w[0:312 312:870] }, sections.completed(progress.reload))
    assert sections.core_complete?(progress, duration: 1500)

    # Re-importing identical package (or canonicalized order / explicit required: true) is idempotent
    canonical_copy = package
    canonical_copy["key"] = "recording-sections-package"
    canonical_copy["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
    canonical_copy["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = expected
    assert_equal true, CoursePackageImporter.new(canonical_copy).preview[:unchanged]
    assert_no_difference [ "Curriculum.count", "Lesson.count", "ContentBlock.count" ] do
      assert_equal({ curriculum_id: curriculum.id, unchanged: true }, CoursePackageImporter.new(canonical_copy).call)
    end
    assert_equal expected, block.reload.metadata["video_segments"]
    assert_equal({ source => %w[0:312 312:870] }, LessonVideoSections.new(block).completed(progress.reload))

    # Revising a label on an unchanged range keeps the timestamp-pair section ID and persisted learner credit
    revised = canonical_copy.deep_dup
    revised["revision"] = "2026-10-05"
    revised["modules"][0]["lessons"][0]["blocks"][0]["video_segments"][0]["label"] = "Intro to routing"
    assert_equal({ curriculum_id: curriculum.id, unchanged: false }, CoursePackageImporter.new(revised).call)
    assert_equal "Intro to routing", block.reload.metadata["video_segments"].first["label"]
    assert_equal({ source => %w[0:312 312:870] }, LessonVideoSections.new(block).completed(progress.reload))

    # Manual staff edit to video_segments is protected from overwrite by a subsequent package revision
    block.author_video_sections([ { label: "Staff edited section", start_seconds: 0, end_seconds: 200, required: true } ])
    block.save!
    conflict = revised.deep_dup
    conflict["revision"] = "2026-10-06"
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(conflict).call }
    assert_equal "Staff edited section", block.reload.metadata["video_segments"].first["label"]
  end

  test "omitting video_segments preserves sections, explicit empty clears without credit, and credit-bearing ranges cannot be removed or shifted" do
    data = package
    data["key"] = "section-credit-protection"
    data["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
    data["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 60, "required" => true },
      { "label" => "Deep dive", "start_seconds" => 60, "end_seconds" => 180, "required" => true }
    ]

    first = CoursePackageImporter.new(data).call
    curriculum = Curriculum.find(first[:curriculum_id])
    block = curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first
    block.update!(s3_video_key: "content_videos/550e8400-e29b-41d4-a716-446655440000/credit.mp4")

    # Simulate persisted learner Progress surviving on an unassigned draft (enrollment deleted -> enrollment_id nullified)
    learner = User.create!(clerk_id: "orphaned-progress-learner", email: "orphaned-progress@example.com", role: :student)
    cohort = Cohort.create!(curriculum: curriculum, name: "Removed Pilot", start_date: Date.current, end_date: Date.current + 14)
    enrollment = Enrollment.create!(user: learner, cohort: cohort, status: :active)
    sections = LessonVideoSections.new(block)
    source = sections.sources.fetch("default")
    progress = Progress.create!(user: learner, enrollment: enrollment, content_block: block, status: :in_progress, video_total_watched: 70)
    assert_empty sections.record(progress, source: source, reported: %w[0:60], reported_total: 70, duration: 300)
    progress.save!
    enrollment.destroy!
    cohort.destroy!
    assert_nil progress.reload.enrollment_id
    assert_empty curriculum.reload.cohorts

    # 1. Omitting video_segments on a revision preserves existing sections and credit
    omitted = package
    omitted["key"] = "section-credit-protection"
    omitted["revision"] = "2026-10-05"
    omitted["title"] = "Updated title only"
    omitted["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
    assert_equal "Updated title only", CoursePackageImporter.new(omitted).preview[:title]
    assert_equal({ curriculum_id: curriculum.id, unchanged: false }, CoursePackageImporter.new(omitted).call)
    block.reload
    assert_equal [ "Intro", "Deep dive" ], block.metadata["video_segments"].map { |s| s["label"] }
    assert_equal VideoSegmentSet::CURRENT_VERSION, block.metadata["video_segments_version"]
    assert_equal({ source => %w[0:60] }, LessonVideoSections.new(block).completed(progress.reload))

    # 2. Boundary shift (0:60 -> 0:61) on a credited range is rejected in both preview and call
    shifted = data.deep_dup
    shifted["revision"] = "2026-10-06"
    shifted["modules"][0]["lessons"][0]["blocks"][0]["video_segments"][0]["end_seconds"] = 61
    [ -> { CoursePackageImporter.new(shifted).preview }, -> { CoursePackageImporter.new(shifted).call } ].each do |action|
      error = assert_raises(CoursePackageImporter::InvalidPackage, &action)
      assert_includes error.message, "0:60"
      assert_includes error.message, "saved learner credit"
    end
    assert_equal 60, block.reload.metadata["video_segments"].first["end_seconds"]

    # 3. Explicit empty list is rejected while persisted progress references a range
    cleared_blocked = data.deep_dup
    cleared_blocked["revision"] = "2026-10-06"
    cleared_blocked["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = []
    [ -> { CoursePackageImporter.new(cleared_blocked).preview }, -> { CoursePackageImporter.new(cleared_blocked).call } ].each do |action|
      error = assert_raises(CoursePackageImporter::InvalidPackage, &action)
      assert_includes error.message, "0:60"
      assert_includes error.message, "saved learner credit"
    end
    assert_equal 2, block.reload.metadata["video_segments"].size

    # 4. Removing an uncredited range while preserving the credited range succeeds
    drop_uncredited = data.deep_dup
    drop_uncredited["revision"] = "2026-10-06"
    drop_uncredited["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Intro (revised label)", "start_seconds" => 0, "end_seconds" => 60, "required" => true }
    ]
    assert_equal({ curriculum_id: curriculum.id, unchanged: false }, CoursePackageImporter.new(drop_uncredited).call)
    assert_equal [ "Intro (revised label)" ], block.reload.metadata["video_segments"].map { |s| s["label"] }
    assert_equal({ source => %w[0:60] }, LessonVideoSections.new(block).completed(progress.reload))

    # 5. Once no persisted progress references the remaining ranges, explicit empty list clears all four metadata keys
    progress.destroy!
    cleared_allowed = data.deep_dup
    cleared_allowed["revision"] = "2026-10-07"
    cleared_allowed["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = []
    assert_equal({ curriculum_id: curriculum.id, unchanged: false }, CoursePackageImporter.new(cleared_allowed).call)
    block.reload
    CoursePackageImporter::VIDEO_SEGMENT_METADATA_KEYS.each do |meta_key|
      refute block.metadata.key?(meta_key), "Expected #{meta_key} to be cleared"
    end
  end

  test "pre-PR legacy snapshot preserves hand-made sections on omit, rejects overwrite, and upgrades snapshot after safe revision" do
    data = package
    data["key"] = "legacy-snapshot-draft"
    first = CoursePackageImporter.new(data).call
    curriculum = Curriculum.find(first[:curriculum_id])
    video_block = curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first

    # Construct an exact pre-PR snapshot (unversioned SHA256 excluding video_segments)
    legacy_snapshot = CoursePackageImporter.new(data).send(:legacy_curriculum_fingerprint, curriculum)
    refute legacy_snapshot.start_with?(CoursePackageImporter::SNAPSHOT_VERSION_PREFIX)
    curriculum.update!(course_package_content_snapshot: legacy_snapshot)

    # Staff hand-authored sections in the lesson editor on the pre-PR draft
    staff_segments = [
      { "label" => "Staff Intro", "start_seconds" => 0, "end_seconds" => 90, "required" => true }
    ]
    video_block.author_video_sections(staff_segments)
    video_block.save!

    # 1. Incoming revision that tries to overwrite staff-authored sections is rejected in preview and call
    overwrite = data.deep_dup
    overwrite["revision"] = "2026-10-05"
    overwrite["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Package Intro", "start_seconds" => 0, "end_seconds" => 60, "required" => true }
    ]
    [ -> { CoursePackageImporter.new(overwrite).preview }, -> { CoursePackageImporter.new(overwrite).call } ].each do |action|
      error = assert_raises(CoursePackageImporter::InvalidPackage, &action)
      assert_includes error.message, "staff-authored recording sections"
    end
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]

    # Explicit empty list on a legacy draft with hand-made sections is also rejected
    overwrite_clear = data.deep_dup
    overwrite_clear["revision"] = "2026-10-05"
    overwrite_clear["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = []
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(overwrite_clear).call }
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]

    # 2. Safe title-only revision omitting video_segments succeeds, preserves staff sections, and records v2 snapshot
    title_only = data.deep_dup
    title_only["revision"] = "2026-10-05"
    title_only["title"] = "Renamed Legacy Draft"
    assert_equal "Renamed Legacy Draft", CoursePackageImporter.new(title_only).preview[:title]
    assert_equal({ curriculum_id: curriculum.id, unchanged: false }, CoursePackageImporter.new(title_only).call)

    assert_equal "Renamed Legacy Draft", curriculum.reload.name
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]
    assert curriculum.course_package_content_snapshot.start_with?(CoursePackageImporter::SNAPSHOT_VERSION_PREFIX)

    # 3. After snapshot upgrade, subsequent manual section edits are detected and protected
    video_block.author_video_sections([ { label: "Later staff edit", start_seconds: 0, end_seconds: 120, required: true } ])
    video_block.save!
    rev3 = title_only.deep_dup
    rev3["revision"] = "2026-10-06"
    rev3["title"] = "Another rename"
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(rev3).call }
    assert_equal "Later staff edit", video_block.reload.metadata["video_segments"].first["label"]
  end

  test "staff-authored sections on a legacy draft remain protected across two consecutive revisions with no staff edit in between" do
    data = package
    data["key"] = "legacy-two-revision-protection"
    first = CoursePackageImporter.new(data).call
    curriculum = Curriculum.find(first[:curriculum_id])
    video_block = curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first

    # Simulate pre-PR unversioned snapshot and staff-authored 0:90 section with no learner credit
    legacy_snapshot = CoursePackageImporter.new(data).send(:legacy_curriculum_fingerprint, curriculum)
    curriculum.update!(course_package_content_snapshot: legacy_snapshot)
    staff_segments = [
      { "label" => "Staff Intro", "start_seconds" => 0, "end_seconds" => 90, "required" => true }
    ]
    video_block.author_video_sections(staff_segments)
    video_block.save!
    assert_equal 0, Progress.where(content_block_id: video_block.id).count

    # Revision 1: title-only omitting video_segments succeeds, keeps 0:90, and upgrades snapshot to v2:
    rev1 = data.deep_dup
    rev1["revision"] = "2026-10-05"
    rev1["title"] = "Renamed Legacy Draft"
    assert_equal({ curriculum_id: curriculum.id, unchanged: false }, CoursePackageImporter.new(rev1).call)
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]
    assert curriculum.reload.course_package_content_snapshot.start_with?(CoursePackageImporter::SNAPSHOT_VERSION_PREFIX)

    # Revision 2 (no staff edit in between): clearing with [] is rejected in both preview and call
    rev2_clear = rev1.deep_dup
    rev2_clear["revision"] = "2026-10-06"
    rev2_clear["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = []
    [ -> { CoursePackageImporter.new(rev2_clear).preview }, -> { CoursePackageImporter.new(rev2_clear).call } ].each do |action|
      error = assert_raises(CoursePackageImporter::InvalidPackage, &action)
      assert_includes error.message, "staff-authored recording sections"
    end
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]

    # Revision 2 (no staff edit in between): replacing 0:90 with 0:60 is rejected in both preview and call
    rev2_replace = rev1.deep_dup
    rev2_replace["revision"] = "2026-10-06"
    rev2_replace["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [
      { "label" => "Package Intro", "start_seconds" => 0, "end_seconds" => 60, "required" => true }
    ]
    [ -> { CoursePackageImporter.new(rev2_replace).preview }, -> { CoursePackageImporter.new(rev2_replace).call } ].each do |action|
      error = assert_raises(CoursePackageImporter::InvalidPackage, &action)
      assert_includes error.message, "staff-authored recording sections"
    end
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]

    # Revision 2 (no staff edit in between): changing block_type to text is also rejected
    rev2_non_media = rev1.deep_dup
    rev2_non_media["revision"] = "2026-10-06"
    rev2_non_media["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "text"
    [ -> { CoursePackageImporter.new(rev2_non_media).preview }, -> { CoursePackageImporter.new(rev2_non_media).call } ].each do |action|
      error = assert_raises(CoursePackageImporter::InvalidPackage, &action)
      assert_includes error.message, "staff-authored recording sections"
    end
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]

    # Another consecutive title-only revision omitting video_segments succeeds and carries ownership forward
    rev2_safe = rev1.deep_dup
    rev2_safe["revision"] = "2026-10-06"
    rev2_safe["title"] = "Renamed Legacy Draft Twice"
    assert_equal({ curriculum_id: curriculum.id, unchanged: false }, CoursePackageImporter.new(rev2_safe).call)
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]

    # Revision 3 after two safe revisions still rejects replacing staff-authored sections
    rev3_clear = rev2_safe.deep_dup
    rev3_clear["revision"] = "2026-10-07"
    rev3_clear["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = []
    assert_raises(CoursePackageImporter::InvalidPackage) { CoursePackageImporter.new(rev3_clear).call }
    assert_equal staff_segments, video_block.reload.metadata["video_segments"]
  end

  test "importer preserves deterministic source order for tied start_seconds across 17 sections" do
    starts = [ 1, 0 ] + Array.new(15, 1)
    segments = starts.each_with_index.map do |start_seconds, index|
      { "label" => "Section #{index}", "start_seconds" => start_seconds, "end_seconds" => start_seconds + 10, "required" => true }
    end

    data = package
    data["key"] = "tied-start-deterministic-order"
    data["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
    data["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = segments

    result = CoursePackageImporter.new(data).call
    block = Curriculum.find(result[:curriculum_id]).modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first
    expected_labels = [ "Section 1", "Section 0" ] + (2..16).map { |i| "Section #{i}" }
    assert_equal expected_labels, block.metadata["video_segments"].map { |s| s["label"] }
  end

  test "rejects invalid video_segments payloads and continues rejecting media keys and URLs" do
    base = lambda do
      pkg = package
      pkg["key"] = "invalid-video-segments"
      pkg["modules"][0]["lessons"][0]["blocks"][0]["block_type"] = "recording"
      pkg
    end

    invalid_cases = [
      [ "end equals start", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Bad", "start_seconds" => 10, "end_seconds" => 10 } ] }, "Recording section 1 must end after it starts" ],
      [ "end before start", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Bad", "start_seconds" => 20, "end_seconds" => 10 } ] }, "Recording section 1 must end after it starts" ],
      [ "more than 40 sections", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = Array.new(41) { |i| { "label" => "S#{i}", "start_seconds" => i * 10, "end_seconds" => (i * 10) + 5 } } }, "A recording can have at most 40 sections" ],
      [ "missing label", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "   ", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Recording section 1 needs a label" ],
      [ "label too long", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "a" * 121, "start_seconds" => 0, "end_seconds" => 10 } ] }, "Recording section 1 label is too long" ],
      [ "negative start", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Neg", "start_seconds" => -1, "end_seconds" => 10 } ] }, "Recording section 1 start must be a non-negative whole number of seconds" ],
      [ "string timestamp", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Str", "start_seconds" => "00:10", "end_seconds" => 20 } ] }, "Recording section 1 start must be a non-negative whole number of seconds" ],
      [ "non-boolean required", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Req", "start_seconds" => 0, "end_seconds" => 10, "required" => "false" } ] }, "Recording section 1 required must be true or false" ],
      [ "non-video block", ->(p) { p["modules"][0]["lessons"][0]["blocks"][1]["video_segments"] = [ { "label" => "Wrong block", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Recording sections are only allowed on video or recording blocks" ],
      [ "not an array", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = { "label" => "Obj" } }, "Recording sections must be a list of sections with a start and end" ],
      [ "unknown segment key", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Extra", "start_seconds" => 0, "end_seconds" => 10, "extra" => true } ] }, "unknown key(s): extra" ],
      [ "media URL in label", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Watch https://vimeo.com/123", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Media must be attached through the normal upload flow" ],
      [ "protocol-relative URL in label", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Watch //vimeo.com/123", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Media must be attached through the normal upload flow" ],
      [ "protocol-relative URL with userinfo in label", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Watch //user@vimeo.com/123", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Media must be attached through the normal upload flow" ],
      [ "protocol-relative bracketed IPv6 URL in label", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Watch //[::1]/clip", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Media must be attached through the normal upload flow" ],
      [ "managed S3 key after File: in label", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "File:content_videos/550e8400-e29b-41d4-a716-446655440000/lesson.mp4", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Media must be attached through the normal upload flow" ],
      [ "managed cohort_files key after File: in label", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "File:cohort_files/cohort_1/shared/550e8400-e29b-41d4-a716-446655440000/a.pdf", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Media must be attached through the normal upload flow" ],
      [ "NUL character in label", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Intro\u0000Part 1", "start_seconds" => 0, "end_seconds" => 10 } ] }, "Recording section 1 label cannot contain NUL characters" ],
      [ "media key in segment", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments"] = [ { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 10, "s3_video_key" => "uploads/a.mp4" } ] }, "Media must be attached through the normal upload flow" ],
      [ "video_url on block", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_url"] = "https://vimeo.com/123" }, "Media must be attached through the normal upload flow" ],
      [ "video_versions on block", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_versions"] = [] }, "Media must be attached through the normal upload flow" ],
      [ "video_segments_version on block", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["video_segments_version"] = 2 }, "Media must be attached through the normal upload flow" ],
      [ "media_url on block", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["media_url"] = "https://cdn.example.com/a.mp4" }, "Media must be attached through the normal upload flow" ]
    ]

    assert_no_difference [ "Curriculum.count", "Lesson.count", "ContentBlock.count" ] do
      invalid_cases.each do |name, mutate, expected_message|
        bad = base.call
        mutate.call(bad)
        error = assert_raises(CoursePackageImporter::InvalidPackage, "Expected failure for #{name}") do
          CoursePackageImporter.new(bad).call
        end
        assert_includes error.message, expected_message, "Unexpected message for #{name}: #{error.message}"
      end
    end
  end

  test "regression: existing fixture packages without video_segments import unchanged without adding video_segments metadata" do
    first = CoursePackageImporter.new(package).call
    curriculum = Curriculum.find(first[:curriculum_id])
    video_block = curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first

    assert_equal(
      {
        "package_lesson_key" => "lesson-1",
        "package_block_key" => "video",
        "course_package_key" => "python-fundamentals"
      },
      video_block.metadata
    )
    assert_equal true, CoursePackageImporter.new(package).preview[:unchanged]
    assert_equal({ curriculum_id: curriculum.id, unchanged: true }, CoursePackageImporter.new(package).call)
  end

  test "course package declares study_helper per exercise block, skips weakening changes in preview and call, and does not block re-import" do
    School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    SchoolAuditEvent.delete_all

    rev1 = package
    exercise_lesson = rev1["modules"][0]["lessons"][1]
    exercise_lesson["blocks"] << {
      "key" => "challenge",
      "block_type" => "code_challenge",
      "title" => "Challenge",
      "body" => "Solve the challenge.",
      "submission_type" => "text_submission",
      "study_helper" => "no_ai_help"
    }
    exercise_lesson["blocks"] << {
      "key" => "unset-ex",
      "block_type" => "exercise",
      "title" => "Unset exercise",
      "body" => "Default setting.",
      "submission_type" => "text_submission"
    }
    exercise_lesson["blocks"][0]["study_helper"] = "hints_on"

    first_preview = CoursePackageImporter.new(rev1).preview
    assert_equal [], first_preview[:skipped_study_helper_changes]

    result = CoursePackageImporter.new(rev1).call
    curriculum = Curriculum.find(result[:curriculum_id])
    blocks = curriculum.modules.first.lessons.find_by!(title: "E1").content_blocks.index_by { |b| b.metadata["package_block_key"] }

    assert_equal "hints_on", blocks.fetch("answer").study_helper_setting
    assert_equal "no_ai_help", blocks.fetch("challenge").study_helper_setting
    assert_equal "not_set", blocks.fetch("unset-ex").study_helper_setting
    assert_equal 2, SchoolAuditEvent.where(action: "study_helper.block_setting_changed").count

    # Manual study_helper_setting change after import does NOT count as a manual edit blocking revision.
    blocks.fetch("answer").update!(study_helper_setting: :no_ai_help)

    # Rev 2 requests:
    # - answer: hints_on (currently no_ai_help -> MUST skip, keep no_ai_help)
    # - challenge: not_set (currently no_ai_help -> MUST skip, keep no_ai_help)
    # - unset-ex: hints_on (currently not_set -> MUST apply)
    rev2 = rev1.deep_dup
    rev2["revision"] = "2026-10-05"
    rev2_blocks = rev2["modules"][0]["lessons"][1]["blocks"]
    rev2_blocks[0]["study_helper"] = "hints_on"
    rev2_blocks[1]["study_helper"] = "not_set"
    rev2_blocks[2]["study_helper"] = "hints_on"

    rev2_preview = CoursePackageImporter.new(rev2).preview
    assert_equal [
      {
        lesson_key: "exercise-1",
        lesson_title: "E1",
        block_key: "answer",
        block_title: "answer",
        current: "no_ai_help",
        requested: "hints_on"
      },
      {
        lesson_key: "exercise-1",
        lesson_title: "E1",
        block_key: "challenge",
        block_title: "Challenge",
        current: "no_ai_help",
        requested: "not_set"
      }
    ], rev2_preview[:skipped_study_helper_changes]

    CoursePackageImporter.new(rev2).call
    assert_equal "no_ai_help", blocks.fetch("answer").reload.study_helper_setting
    assert_equal "no_ai_help", blocks.fetch("challenge").reload.study_helper_setting
    assert_equal "hints_on", blocks.fetch("unset-ex").reload.study_helper_setting

    # Rev 3 upgrades unset-ex from hints_on -> no_ai_help, omits study_helper on answer (keeps no_ai_help),
    # and requests not_set on a hints_on block (skipped).
    rev3 = rev2.deep_dup
    rev3["revision"] = "2026-10-06"
    rev3_blocks = rev3["modules"][0]["lessons"][1]["blocks"]
    rev3_blocks[0].delete("study_helper")
    rev3_blocks[1].delete("study_helper")
    rev3_blocks[2]["study_helper"] = "no_ai_help"

    assert_equal [], CoursePackageImporter.new(rev3).preview[:skipped_study_helper_changes]
    CoursePackageImporter.new(rev3).call
    assert_equal "no_ai_help", blocks.fetch("answer").reload.study_helper_setting
    assert_equal "no_ai_help", blocks.fetch("challenge").reload.study_helper_setting
    assert_equal "no_ai_help", blocks.fetch("unset-ex").reload.study_helper_setting

    # Also verify hints_on -> not_set is skipped when block is currently hints_on
    blocks.fetch("unset-ex").update!(study_helper_setting: :hints_on)
    rev4 = rev3.deep_dup
    rev4["revision"] = "2026-10-07"
    rev4["modules"][0]["lessons"][1]["blocks"][2]["study_helper"] = "not_set"
    rev4_preview = CoursePackageImporter.new(rev4).preview
    assert_equal 1, rev4_preview[:skipped_study_helper_changes].size
    assert_equal({ current: "hints_on", requested: "not_set" }, rev4_preview[:skipped_study_helper_changes].first.slice(:current, :requested))
    CoursePackageImporter.new(rev4).call
    assert_equal "hints_on", blocks.fetch("unset-ex").reload.study_helper_setting
  end

  test "course package validation rejects study_helper on non-exercise blocks or invalid values" do
    invalid_cases = [
      [ "text block", ->(p) { p["modules"][0]["lessons"][0]["blocks"][1]["study_helper"] = "hints_on" }, "only allowed on exercise or code_challenge blocks" ],
      [ "video block", ->(p) { p["modules"][0]["lessons"][0]["blocks"][0]["study_helper"] = "no_ai_help" }, "only allowed on exercise or code_challenge blocks" ],
      [ "checkpoint block", ->(p) { p["modules"][0]["lessons"][1]["blocks"][0]["block_type"] = "checkpoint"; p["modules"][0]["lessons"][1]["blocks"][0]["study_helper"] = "no_ai_help" }, "only allowed on exercise or code_challenge blocks" ],
      [ "unknown string", ->(p) { p["modules"][0]["lessons"][1]["blocks"][0]["study_helper"] = "enabled" }, "Study helper setting must be one of not_set, hints_on, no_ai_help" ],
      [ "nil value", ->(p) { p["modules"][0]["lessons"][1]["blocks"][0]["study_helper"] = nil }, "Study helper setting must be one of not_set, hints_on, no_ai_help" ],
      [ "integer value", ->(p) { p["modules"][0]["lessons"][1]["blocks"][0]["study_helper"] = 1 }, "Study helper setting must be one of not_set, hints_on, no_ai_help" ]
    ]

    invalid_cases.each do |name, mutate, expected|
      bad = package
      mutate.call(bad)
      error = assert_raises(CoursePackageImporter::InvalidPackage, "Expected failure for #{name}") do
        CoursePackageImporter.new(bad).preview
      end
      assert_includes error.message, expected
    end
  end

  test "a package can set the final-project mark but never clear it, and the owner's mark wins over the package's" do
    School.csg || School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "UTC")
    SchoolAuditEvent.delete_all

    rev1 = package
    exercise_lesson = rev1["modules"][0]["lessons"][1]
    exercise_lesson["blocks"][0]["study_helper_final_project"] = true
    exercise_lesson["blocks"] << { "key" => "stretch", "block_type" => "exercise", "title" => "Stretch", "body" => "Go further." }

    assert_nil CoursePackageImporter.new(rev1).preview[:skipped_final_project_mark]
    curriculum = Curriculum.find(CoursePackageImporter.new(rev1).call.fetch(:curriculum_id))
    blocks = curriculum.modules.first.lessons.find_by!(title: "E1").content_blocks.index_by { |block| block.metadata["package_block_key"] }
    assert blocks.fetch("answer").study_helper_final_project
    refute blocks.fetch("stretch").study_helper_final_project
    assert_equal blocks.fetch("answer"), curriculum.study_helper_final_project_block
    assert_equal [ [ false, true ] ], SchoolAuditEvent.where(action: "study_helper.final_project_marked").map { |event| event.changeset.fetch("study_helper_final_project") }

    # A revision that drops the key keeps the mark.
    rev2 = rev1.deep_dup
    rev2["revision"] = "2026-10-05"
    rev2["modules"][0]["lessons"][1]["blocks"][0].delete("study_helper_final_project")
    CoursePackageImporter.new(rev2).call
    assert blocks.fetch("answer").reload.study_helper_final_project

    # The owner moves the mark; that isn't a manual edit, so the next revision
    # still imports, and the package can't move the mark back.
    StudyHelperFinalProjectMark.new(blocks.fetch("stretch")).call(marked: true)
    rev3 = rev2.deep_dup
    rev3["revision"] = "2026-10-06"
    rev3["modules"][0]["lessons"][1]["blocks"][0]["study_helper_final_project"] = true
    rev3["modules"][0]["lessons"][1]["blocks"][0]["body"] = "Revised prompt."
    assert_equal({
      lesson_key: "exercise-1", lesson_title: "E1", block_key: "answer", block_title: "answer",
      marked_lesson_id: blocks.fetch("stretch").lesson_id, marked_lesson_title: "E1", marked_block_title: "Stretch"
    }, CoursePackageImporter.new(rev3).preview[:skipped_final_project_mark])
    CoursePackageImporter.new(rev3).call
    assert_equal "Revised prompt.", blocks.fetch("answer").reload.body
    refute blocks.fetch("answer").study_helper_final_project
    assert blocks.fetch("stretch").reload.study_helper_final_project
    assert_equal [ blocks.fetch("stretch").id ], ContentBlock.study_helper_final_project_in(curriculum.id).pluck(:id)
  end

  test "course package validation rejects a final-project mark that isn't true, isn't on an exercise, or appears twice" do
    invalid_cases = [
      [ "false", ->(p) { p["modules"][0]["lessons"][1]["blocks"][0]["study_helper_final_project"] = false }, "study_helper_final_project can only be true" ],
      [ "string", ->(p) { p["modules"][0]["lessons"][1]["blocks"][0]["study_helper_final_project"] = "true" }, "study_helper_final_project can only be true" ],
      [ "text block", ->(p) { p["modules"][0]["lessons"][0]["blocks"][1]["study_helper_final_project"] = true }, "only allowed on exercise or code_challenge blocks" ],
      [ "two blocks", lambda { |p|
        p["modules"][0]["lessons"][1]["blocks"][0]["study_helper_final_project"] = true
        p["modules"][0]["lessons"][1]["blocks"] << { "key" => "second", "block_type" => "code_challenge", "study_helper_final_project" => true }
      }, "Only one block can set study_helper_final_project" ]
    ]

    invalid_cases.each do |name, mutate, expected|
      bad = package
      mutate.call(bad)
      error = assert_raises(CoursePackageImporter::InvalidPackage, "Expected failure for #{name}") do
        CoursePackageImporter.new(bad).preview
      end
      assert_includes error.message, expected
    end
  end
end
