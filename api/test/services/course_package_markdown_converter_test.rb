require "test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

class CoursePackageMarkdownConverterTest < ActiveSupport::TestCase
  test "constants stay in exact parity with CoursePackageImporter and models" do
    assert_equal CoursePackageImporter::MAX_BYTES, CoursePackageMarkdownConverter::MAX_BYTES
    assert_equal CoursePackageImporter::IDENTIFIER, CoursePackageMarkdownConverter::IDENTIFIER
    assert_equal CoursePackageImporter::TEXT_LIMIT, CoursePackageMarkdownConverter::TEXT_LIMIT
    assert_equal CoursePackageImporter::MEDIA_BODY_URI_PATTERN, CoursePackageMarkdownConverter::MEDIA_BODY_URI_PATTERN
    assert_equal CoursePackageImporter::MEDIA_BODY_S3_KEY_PATTERN, CoursePackageMarkdownConverter::MEDIA_BODY_S3_KEY_PATTERN
    assert_equal CoursePackageImporter::MEDIA_BLOCK_TYPES, CoursePackageMarkdownConverter::MEDIA_BLOCK_TYPES
    assert_equal CoursePackageImporter::ALLOWED_VIDEO_BLOCK_KEYS, CoursePackageMarkdownConverter::ALLOWED_VIDEO_KEYS
    assert_equal CoursePackageImporter::VIDEO_SEGMENT_KEYS, CoursePackageMarkdownConverter::VIDEO_SEGMENT_KEYS
    assert_equal CurriculumModule::SCHEDULE_PATTERNS, CoursePackageMarkdownConverter::SCHEDULE_PATTERNS
    assert_equal CurriculumModule.module_types.keys.sort, CoursePackageMarkdownConverter::MODULE_TYPES.sort
    assert_equal Lesson.lesson_types.keys.sort, CoursePackageMarkdownConverter::LESSON_TYPES.sort
    assert_equal ContentBlock.block_types.keys.sort, CoursePackageMarkdownConverter::BLOCK_TYPES.sort
  end

  test "full round-trip converts markdown repo and imports cleanly via CoursePackageImporter" do
    with_sample_repo do |dir|
      json = CoursePackageMarkdownConverter.new(dir).to_json
      parsed = JSON.parse(json)

      preview = CoursePackageImporter.new(parsed).preview
      assert_equal "python-fundamentals", preview[:key]
      assert_equal "2026-10-04", preview[:revision]
      assert_equal 2, preview[:modules]
      assert_equal 4, preview[:lessons]
      assert_equal 7, preview[:blocks]
      assert_equal "draft", preview[:status]
      assert_equal false, preview[:assigned]

      first_import = CoursePackageImporter.new(parsed).call
      assert_equal false, first_import[:unchanged]

      curriculum = Curriculum.find(first_import[:curriculum_id])
      assert curriculum.draft?
      assert_equal "Python Fundamentals", curriculum.name
      assert_equal 3, curriculum.total_weeks

      core_mod, project_mod = curriculum.modules.ordered.to_a
      assert core_mod.workshop?
      assert project_mod.recording?

      # Multi-block lesson: video placeholder + text + exercise with inline solution
      intro_lesson = core_mod.lessons.ordered.first
      assert_equal "video", intro_lesson.lesson_type
      video_block, text_block, exercise_block = intro_lesson.content_blocks.ordered.to_a
      assert_equal "video", video_block.block_type
      assert_equal "", video_block.body
      assert_nil video_block.video_url
      assert_nil video_block.s3_video_key

      assert_equal "text", text_block.block_type
      assert_equal "Predict what happens", text_block.title
      assert_includes text_block.body, "<!-- block key=fake type=text -->"
      assert_includes text_block.body, "<!-- solution -->"

      assert_equal "exercise", exercise_block.block_type
      assert_equal "hello.py", exercise_block.filename
      assert exercise_block.submission_type_text_submission?
      assert_equal "Explain what prints when `name` changes.", exercise_block.body
      assert_equal "Line 2 reassigns `name` before printing.", exercise_block.solution
      refute_includes exercise_block.body, "Line 2 reassigns"

      # Single-block lesson with convention-based private solution file
      ex_lesson = core_mod.lessons.ordered.second
      ex_block = ex_lesson.content_blocks.ordered.first
      assert_equal "exercise", ex_block.block_type
      assert_equal "sum.py", ex_block.filename
      assert_equal "Write a function `add(a, b)`.", ex_block.body
      assert_equal "def add(a, b):\n    return a + b", ex_block.solution
      refute_includes ex_block.body, "return a + b"

      # Checkpoint single-block lesson
      cp_lesson = core_mod.lessons.ordered.third
      cp_block = cp_lesson.content_blocks.ordered.first
      assert_equal "checkpoint", cp_block.block_type
      assert cp_block.submission_type_manual_complete?

      # Project lesson with rubric + explicit solution_file
      proj_lesson = project_mod.lessons.ordered.first
      assert_equal "project", proj_lesson.lesson_type
      proj_video, proj_brief = proj_lesson.content_blocks.ordered.to_a
      assert_equal "video", proj_video.block_type
      assert_equal "exercise", proj_brief.block_type
      assert proj_brief.submission_type_repo_and_live_url_submission?
      assert_equal "Budget Tracker Rubric", proj_brief.rubric.title
      assert_equal 2, proj_brief.rubric.rubric_criteria.count
      assert_equal "Accurate totals", proj_brief.rubric.rubric_criteria.first.title
      assert_equal "Private instructor grading guide.", proj_brief.solution
      refute_includes proj_brief.body, "Private instructor grading guide."

      # Deterministic output & idempotent re-import
      second_json = CoursePackageMarkdownConverter.new(dir).to_json
      assert_equal json, second_json
      second_import = CoursePackageImporter.new(JSON.parse(second_json)).call
      assert_equal({ curriculum_id: curriculum.id, unchanged: true }, second_import)
    end
  end

  test "supports root-level modules, lessons subdirectory, multiline YAML block markers, and CRLF normalization" do
    Dir.mktmpdir do |dir|
      write_repo_file(dir, "course.yaml", <<~YAML)
        key: crlf-course
        revision: 2026-11-01
        title: CRLF Course
        total_weeks: 1
        module_type: prework
      YAML

      write_repo_file(dir, "01-start/module.yaml", <<~YAML)
        key: start
        title: Getting Started
        total_days: 7
        schedule_days: weekdays
      YAML

      lesson_lf = <<~MD
        ---
        key: setup
        title: Setup
        lesson_type: project
        release_day: 0
        required: true
        ---

        <!-- block
        key: brief
        block_type: exercise
        submission_type: repo_url_submission
        rubric:
          title: Setup Rubric
          criteria:
            - title: Repo ready
              description: Initialized with README.
        -->
        Create your starter repo.

        <!-- solution -->
        Verify git log has at least one commit.
        <!-- endsolution -->
      MD

      write_repo_file(dir, "01-start/lessons/01-setup.md", lesson_lf)
      lf_json = CoursePackageMarkdownConverter.new(dir).to_json

      write_repo_file(dir, "01-start/lessons/01-setup.md", lesson_lf.gsub("\n", "\r\n"))
      crlf_json = CoursePackageMarkdownConverter.new(dir).to_json

      assert_equal lf_json, crlf_json
      parsed = JSON.parse(crlf_json)
      assert_equal "2026-11-01", parsed["revision"]
      assert_equal "prework", parsed.dig("modules", 0, "module_type")
      assert_equal "Create your starter repo.", parsed.dig("modules", 0, "lessons", 0, "blocks", 0, "body")
      assert_equal "Verify git log has at least one commit.", parsed.dig("modules", 0, "lessons", 0, "blocks", 0, "solution")

      result = CoursePackageImporter.new(parsed).call
      assert Curriculum.find(result[:curriculum_id]).modules.first.prework?
    end
  end

  test "supports private solution file per lesson/block under solutions directory without leaking into body" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-multi.md", <<~MD)
        ---
        key: multi-ex
        title: Two Exercises
        lesson_type: exercise
        release_day: 0
        required: true
        ---

        <!-- block key=part-a type=exercise submission_type=text_submission -->
        Solve part A.

        <!-- block key=part-b type=exercise submission_type=text_submission -->
        Solve part B.
      MD
      write_repo_file(dir, "solutions/multi-ex/part-a.md", "Secret answer A\n")
      write_repo_file(dir, "solutions/multi-ex/part-b.md", "Secret answer B\n")

      package = CoursePackageMarkdownConverter.new(dir).call
      blocks = package.dig("modules", 0, "lessons", 0, "blocks")
      assert_equal "Solve part A.", blocks[0]["body"]
      assert_equal "Secret answer A", blocks[0]["solution"]
      refute_includes blocks[0]["body"], "Secret answer A"

      assert_equal "Solve part B.", blocks[1]["body"]
      assert_equal "Secret answer B", blocks[1]["solution"]
      refute_includes blocks[1]["body"], "Secret answer B"
    end
  end

  test "rejects missing frontmatter and invalid YAML with file and line diagnostics" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-broken.md", "# No frontmatter here\n")

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "modules/01-core/01-broken.md:1"
      assert_includes error.message, "Missing YAML frontmatter"
    end
  end

  test "rejects duplicate keys across modules, lessons, and blocks" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-a.md", minimal_lesson(key: "same-lesson"))
      write_repo_file(dir, "modules/01-core/02-b.md", minimal_lesson(key: "same-lesson"))

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Duplicate lesson key 'same-lesson'"
      assert_includes error.message, "modules/01-core/02-b.md"
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-dup-block.md", <<~MD)
        ---
        key: dup-blocks
        title: Dup Blocks
        lesson_type: reading
        release_day: 0
        required: true
        ---

        <!-- block key=intro type=text -->
        First

        <!-- block key=intro type=text -->
        Second
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Duplicate block key 'intro'"
    end
  end

  test "converts a Mon–Thu package without accepting a Friday release" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir, schedule_days: "mon_thu", total_days: 14)
      write_repo_file(dir, "modules/01-core/01-thu.md", minimal_lesson(key: "thu", release_day: 3))
      write_repo_file(dir, "modules/01-core/02-mon.md", minimal_lesson(key: "mon", release_day: 7))
      mod = CoursePackageMarkdownConverter.new(dir).call.fetch("modules").first
      assert_equal "mon_thu", mod["schedule_days"]
      assert_equal [ 3, 7 ], mod.fetch("lessons").pluck("release_day")

      write_repo_file(dir, "modules/01-core/03-fri.md", minimal_lesson(key: "fri", release_day: 4))
      error = assert_raises(CoursePackageMarkdownConverter::Error) { CoursePackageMarkdownConverter.new(dir).call }
      assert_includes error.message, "Invalid release_day 4 for schedule_days 'mon_thu'"
    end
  end

  test "rejects invalid release_day for module schedule_days and non-boolean required" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir, schedule_days: "weekdays")
      write_repo_file(dir, "modules/01-core/01-sat.md", minimal_lesson(key: "sat", release_day: 5))

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "modules/01-core/01-sat.md:1"
      assert_includes error.message, "Invalid release_day 5 for schedule_days 'weekdays'"
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-req.md", <<~MD)
        ---
        key: bad-req
        title: Bad Required
        lesson_type: reading
        release_day: 0
        required: "false"
        ---
        Body
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "must be true or false"
    end
  end

  test "rejects over-limit blocks, lessons, body length, and rubric criteria" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      blocks_md = (1..21).map { |i| "<!-- block key=b-#{i} type=text -->\nText #{i}\n" }.join("\n")
      write_repo_file(dir, "modules/01-core/01-too-many.md", <<~MD)
        ---
        key: too-many-blocks
        title: Too Many Blocks
        lesson_type: reading
        release_day: 0
        required: true
        ---

        #{blocks_md}
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "between 1 and 20 blocks"
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      (1..251).each do |i|
        write_repo_file(dir, format("modules/01-core/%03d-lesson.md", i), minimal_lesson(key: "lesson-#{i}"))
      end

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "between 1 and 250 lessons"
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      criteria = (1..13).map { |i| "    - title: C#{i}\n      description: Desc #{i}" }.join("\n")
      write_repo_file(dir, "modules/01-core/01-rubric.md", <<~MD)
        ---
        key: bad-rubric
        title: Bad Rubric
        lesson_type: project
        release_day: 0
        required: true
        rubric:
          title: Too Big
          criteria:
        #{criteria}
        ---
        Build it.
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "between 1 and 12 criteria"
    end
  end

  test "rejects media URLs, S3 keys, conflicting solutions, and content outside markers" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-media-key.md", <<~MD)
        ---
        key: media-key
        title: Media Key
        lesson_type: video
        release_day: 0
        required: true
        ---

        <!-- block key=clip type=video video_url="https://example.com/v.mp4" -->
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Media must be attached through the normal upload flow"
      assert_includes error.message, "modules/01-core/01-media-key.md:9"
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-media-body.md", <<~MD)
        ---
        key: media-body
        title: Media Body
        lesson_type: video
        release_day: 0
        required: true
        ---

        <!-- block key=clip type=video -->
        https://vimeo.com/123456
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Media must be attached through the normal upload flow"
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-conflict.md", <<~MD)
        ---
        key: conflict
        title: Conflict
        lesson_type: exercise
        release_day: 0
        required: true
        ---
        Prompt

        <!-- solution -->
        Inline answer
      MD
      write_repo_file(dir, "solutions/conflict.md", "File answer\n")

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Conflicting solution sources"
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-after-sol.md", <<~MD)
        ---
        key: after-sol
        title: After Solution
        lesson_type: exercise
        release_day: 0
        required: true
        ---
        Prompt

        <!-- solution -->
        Secret
        <!-- endsolution -->

        Accidental text after solution
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Unexpected content after <!-- endsolution -->"
    end
  end

  test "prevents path traversal and symlinks escaping source directory" do
    Dir.mktmpdir do |parent|
      secret_file = File.join(parent, "secret.txt")
      File.write(secret_file, "TOP SECRET\n")

      repo_dir = File.join(parent, "course")
      write_minimal_course(repo_dir)
      write_repo_file(repo_dir, "modules/01-core/01-traversal.md", <<~MD)
        ---
        key: traversal
        title: Traversal
        lesson_type: exercise
        release_day: 0
        required: true
        solution_file: ../secret.txt
        ---
        Prompt
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(repo_dir).call
      end
      assert_includes error.message, "escapes source directory"

      # Symlink escaping source directory
      FileUtils.mkdir_p(File.join(repo_dir, "solutions"))
      File.symlink(secret_file, File.join(repo_dir, "solutions", "linked.md"))
      write_repo_file(repo_dir, "modules/01-core/01-traversal.md", <<~MD)
        ---
        key: traversal
        title: Traversal
        lesson_type: exercise
        release_day: 0
        required: true
        solution_file: solutions/linked.md
        ---
        Prompt
      MD

      sym_error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(repo_dir).call
      end
      assert_includes sym_error.message, "escapes source directory"
    end
  end

  test "CLI converts, dry-runs, verifies, and exits non-zero on invalid input" do
    cli = Rails.root.join("..", "scripts", "course-package-convert").to_s
    assert File.executable?(cli), "Expected #{cli} to be executable"

    with_sample_repo do |dir|
      Dir.mktmpdir do |out_dir|
        output_file = File.join(out_dir, "package.json")

        stdout, stderr, status = Open3.capture3(RbConfig.ruby, cli, dir, "-o", output_file)
        assert status.success?, "CLI failed: #{stderr}\n#{stdout}"
        assert File.file?(output_file)
        assert_includes stderr, "Wrote #{output_file}"

        parsed = JSON.parse(File.read(output_file))
        assert_equal "python-fundamentals", parsed["key"]
        assert_equal CoursePackageMarkdownConverter.new(dir).to_json, File.read(output_file)

        dry_stdout, dry_stderr, dry_status = Open3.capture3(RbConfig.ruby, cli, dir, "--dry-run")
        assert dry_status.success?, "Dry-run failed: #{dry_stderr}"
        assert_includes dry_stdout, "Valid course package: python-fundamentals"
        assert_includes dry_stdout, "Modules: 2, Lessons: 4, Blocks: 7"
        assert_includes dry_stdout, "Verified with CoursePackageImporter: no (pass --verify to run)"

        unused_output = File.join(out_dir, "dry-run-unused.json")
        verify_stdout, verify_stderr, verify_status = Open3.capture3(
          RbConfig.ruby, cli, dir, "--dry-run", "--verify", "-o", unused_output
        )
        assert verify_status.success?, "Dry-run --verify failed: #{verify_stderr}\n#{verify_stdout}"
        assert_includes verify_stdout, "Valid course package: python-fundamentals"
        assert_includes verify_stdout, "Verified with CoursePackageImporter: yes"
        refute File.exist?(unused_output), "Dry-run --verify must not create the -o output file"

        existing_output = File.join(out_dir, "existing.json")
        File.write(existing_output, "ORIGINAL_SENTINEL\n")
        existing_stdout, existing_stderr, existing_status = Open3.capture3(
          RbConfig.ruby, cli, dir, "--dry-run", "--verify", "-o", existing_output
        )
        assert existing_status.success?, "Dry-run --verify with existing output failed: #{existing_stderr}\n#{existing_stdout}"
        assert_includes existing_stdout, "Verified with CoursePackageImporter: yes"
        assert_equal "ORIGINAL_SENTINEL\n", File.read(existing_output), "Dry-run --verify must not modify an existing -o output file"
      end
    end

    Dir.mktmpdir do |empty_dir|
      _stdout, stderr, status = Open3.capture3(RbConfig.ruby, cli, empty_dir, "--dry-run")
      refute status.success?
      assert_includes stderr, "Missing course.yml"
    end
  end

  test "rejects unclosed backtick, unclosed tilde, and mismatched code fences before solution markers" do
    cases = [
      [
        "01-unclosed-backtick.md",
        9,
        <<~MD
          ---
          key: unclosed-backtick
          title: Unclosed Backtick
          lesson_type: exercise
          release_day: 0
          required: true
          ---

          ```python
          print("oops")

          <!-- solution -->
          Secret staff answer that must not leak
        MD
      ],
      [
        "02-unclosed-tilde.md",
        9,
        <<~MD
          ---
          key: unclosed-tilde
          title: Unclosed Tilde
          lesson_type: exercise
          release_day: 0
          required: true
          ---

          ~~~ruby
          puts "oops"

          <!-- solution -->
          Secret staff answer that must not leak
        MD
      ],
      [
        "03-mismatched-tilde.md",
        9,
        <<~MD
          ---
          key: mismatched-tilde
          title: Mismatched Tilde
          lesson_type: exercise
          release_day: 0
          required: true
          ---

          ~~~~markdown
          Example
          ~~~

          <!-- solution -->
          Secret staff answer that must not leak
        MD
      ]
    ]

    cases.each do |filename, expected_line, markdown|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/#{filename}", markdown)

        error = assert_raises(CoursePackageMarkdownConverter::Error) do
          CoursePackageMarkdownConverter.new(dir).call
        end
        assert_includes error.message, "modules/01-core/#{filename}:#{expected_line}"
        assert_includes error.message, "Unterminated fenced code block"
      end
    end
  end

  test "rejects app-managed S3 key patterns in video and recording block bodies" do
    managed_bodies = [
      "content_videos/550e8400-e29b-41d4-a716-446655440000/lesson.mp4",
      "content_videos/block_42/20261004120000_clip.mp4",
      "recordings/cohort_7/20261004120000_deadbeef_session.mp4",
      "message_attachments/channel_3/550e8400-e29b-41d4-a716-446655440000/file.png",
      "course_resource_uploads/curriculum_5/token/pack.zip",
      "Watch `content_videos/block_1/20261004120000_clip.mp4` here",
      "See /recordings/cohort_1/20261004120000_abcd1234_demo.mp4"
    ]

    %w[video recording].each do |block_type|
      managed_bodies.each do |managed_body|
        Dir.mktmpdir do |dir|
          write_minimal_course(dir)
          write_repo_file(dir, "modules/01-core/01-managed.md", <<~MD)
            ---
            key: managed-media
            title: Managed Media
            lesson_type: video
            release_day: 0
            required: true
            ---

            <!-- block key=clip type=#{block_type} -->
            #{managed_body}
          MD

          error = assert_raises(CoursePackageMarkdownConverter::Error) do
            CoursePackageMarkdownConverter.new(dir).call
          end
          assert_includes error.message, "Media must be attached through the normal upload flow"
        end
      end
    end
  end

  test "writes output atomically with 0600 permissions and without following symlinks" do
    Dir.mktmpdir do |dir|
      output_path = File.join(dir, "private-package.json")
      CoursePackageMarkdownConverter.write_atomically(output_path, "{\"secret\":true}\n")

      assert File.file?(output_path)
      assert_equal 0o600, File.stat(output_path).mode & 0o777
      assert_equal "{\"secret\":true}\n", File.read(output_path)
      assert_equal [ "private-package.json" ], Dir.children(dir)

      # Pre-existing symlink at target path must not be followed
      victim = File.join(dir, "victim.txt")
      File.write(victim, "ORIGINAL_VICTIM")
      symlink_target = File.join(dir, "linked-output.json")
      File.symlink(victim, symlink_target)

      CoursePackageMarkdownConverter.write_atomically(symlink_target, "{\"replaced\":true}\n")
      assert_equal "ORIGINAL_VICTIM", File.read(victim)
      refute File.symlink?(symlink_target)
      assert_equal 0o600, File.stat(symlink_target).mode & 0o777
      assert_equal "{\"replaced\":true}\n", File.read(symlink_target)
    end
  end

  test "preserves leading indentation in bodies and solutions and checks length after trimming blank lines" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-indented.md", <<~MD)
        ---
        key: indented-lesson
        title: Indented Code
        lesson_type: exercise
        release_day: 0
        required: true
        ---


            def starter():
                return 1


        <!-- solution -->


            def starter():
                return 42


      MD

      write_repo_file(dir, "modules/01-core/02-file-sol.md", <<~MD)
        ---
        key: indented-file-sol
        title: Indented File Solution
        lesson_type: exercise
        release_day: 0
        required: true
        ---

            x = 10
            print(x)
      MD
      write_repo_file(dir, "solutions/indented-file-sol.md", "\n\n    x = 20\n        # indented comment\n\n")

      package = CoursePackageMarkdownConverter.new(dir).call
      lessons = package.dig("modules", 0, "lessons")

      first_block = lessons[0].dig("blocks", 0)
      assert_equal "    def starter():\n        return 1", first_block["body"]
      assert_equal "    def starter():\n        return 42", first_block["solution"]

      second_block = lessons[1].dig("blocks", 0)
      assert_equal "    x = 10\n    print(x)", second_block["body"]
      assert_equal "    x = 20\n        # indented comment", second_block["solution"]
    end

    # Exact 100,000-char body surrounded by blank lines passes; 100,001 emitted chars fails
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      exact_body = "    " + ("a" * (CoursePackageMarkdownConverter::TEXT_LIMIT - 4))
      write_repo_file(dir, "modules/01-core/01-exact.md", "---\nkey: exact\ntitle: Exact\nlesson_type: reading\nrelease_day: 0\nrequired: true\n---\n\n\n#{exact_body}\n\n\n")

      package = CoursePackageMarkdownConverter.new(dir).call
      assert_equal exact_body, package.dig("modules", 0, "lessons", 0, "blocks", 0, "body")
      assert_equal CoursePackageMarkdownConverter::TEXT_LIMIT, package.dig("modules", 0, "lessons", 0, "blocks", 0, "body").length

      over_body = "    " + ("a" * (CoursePackageMarkdownConverter::TEXT_LIMIT - 3))
      write_repo_file(dir, "modules/01-core/01-exact.md", "---\nkey: exact\ntitle: Exact\nlesson_type: reading\nrelease_day: 0\nrequired: true\n---\n\n#{over_body}\n")

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "exceeds maximum length"
    end
  end

  test "reports clean path:line diagnostics for YAML aliases and clean CLI stderr for malformed flags" do
    Dir.mktmpdir do |dir|
      write_repo_file(dir, "course.yml", <<~YAML)
        key: &course_key alias-course
        revision: "2026-10-04"
        title: *course_key
        total_weeks: 1
      YAML

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "course.yml:1"
      assert_includes error.message, "YAML aliases are not allowed"
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-alias.md", <<~MD)
        ---
        key: &k alias-lesson
        title: *k
        lesson_type: reading
        release_day: 0
        required: true
        ---
        Body
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "modules/01-core/01-alias.md:2"
      assert_includes error.message, "YAML aliases are not allowed"
    end

    cli = Rails.root.join("..", "scripts", "course-package-convert").to_s
    [ [ "--dry-run=yes", "." ], [ "--compact=true", "." ], [ "--unknown-flag", "." ] ].each do |args|
      _stdout, stderr, status = Open3.capture3(RbConfig.ruby, cli, *args)
      refute status.success?
      assert_equal 2, status.exitstatus
      assert_includes stderr, "Error:"
      assert_includes stderr, "Usage: scripts/course-package-convert"
      refute_includes stderr, "OptionParser::"
      refute_includes stderr, ".rb:"
    end
  end

  test "disambiguates convention-based solutions across modules with module-scoped paths and rejects ambiguous unscoped fallback" do
    # 1. Module-scoped convention paths resolve cleanly for both multi-block and single-block lessons sharing a lesson_key
    Dir.mktmpdir do |dir|
      write_repo_file(dir, "course.yml", <<~YAML)
        key: multi-mod-course
        revision: "2026-10-04"
        title: Multi Module Course
        total_weeks: 2
      YAML

      write_repo_file(dir, "modules/01-alpha/module.yml", <<~YAML)
        key: alpha
        title: Alpha
        total_days: 7
        schedule_days: daily
      YAML
      write_repo_file(dir, "modules/01-alpha/01-intro.md", minimal_lesson(key: "intro"))
      write_repo_file(dir, "modules/01-alpha/02-lab.md", <<~MD)
        ---
        key: lab
        title: Alpha Lab
        lesson_type: exercise
        release_day: 1
        required: true
        ---

        <!-- block key=part-a type=exercise -->
        Alpha part A
      MD

      write_repo_file(dir, "modules/02-beta/module.yml", <<~YAML)
        key: beta
        title: Beta
        total_days: 7
        schedule_days: daily
      YAML
      write_repo_file(dir, "modules/02-beta/01-intro.md", minimal_lesson(key: "intro"))
      write_repo_file(dir, "modules/02-beta/02-lab.md", <<~MD)
        ---
        key: lab
        title: Beta Lab
        lesson_type: exercise
        release_day: 1
        required: true
        ---

        <!-- block key=part-a type=exercise -->
        Beta part A
      MD

      write_repo_file(dir, "solutions/alpha/intro.md", "Alpha intro answer\n")
      write_repo_file(dir, "solutions/beta/intro.md", "Beta intro answer\n")
      write_repo_file(dir, "solutions/alpha/lab/part-a.md", "Alpha lab answer\n")
      write_repo_file(dir, "solutions/beta/lab/part-a.md", "Beta lab answer\n")

      package = CoursePackageMarkdownConverter.new(dir).call
      assert_equal "Alpha intro answer", package.dig("modules", 0, "lessons", 0, "blocks", 0, "solution")
      assert_equal "Alpha lab answer", package.dig("modules", 0, "lessons", 1, "blocks", 0, "solution")
      assert_equal "Beta intro answer", package.dig("modules", 1, "lessons", 0, "blocks", 0, "solution")
      assert_equal "Beta lab answer", package.dig("modules", 1, "lessons", 1, "blocks", 0, "solution")
    end

    # 2. Unscoped convention file when multiple modules define the same lesson_key is rejected
    Dir.mktmpdir do |dir|
      write_repo_file(dir, "course.yml", <<~YAML)
        key: ambiguous-sol-course
        revision: "2026-10-04"
        title: Ambiguous Solution Course
        total_weeks: 2
      YAML

      write_repo_file(dir, "modules/01-alpha/module.yml", <<~YAML)
        key: alpha
        title: Alpha
        total_days: 7
        schedule_days: daily
      YAML
      write_repo_file(dir, "modules/01-alpha/01-intro.md", minimal_lesson(key: "intro"))

      write_repo_file(dir, "modules/02-beta/module.yml", <<~YAML)
        key: beta
        title: Beta
        total_days: 7
        schedule_days: daily
      YAML
      write_repo_file(dir, "modules/02-beta/01-intro.md", minimal_lesson(key: "intro"))

      write_repo_file(dir, "solutions/intro/main.md", "Shared answer that could collide\n")

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Ambiguous convention solution"
      assert_includes error.message, "solutions/alpha/intro"
      assert_includes error.message, "solution_file"
    end
  end

  test "keeps markers inside fences indented under ordered and bullet list items literal" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-ordered-list-fence.md", <<~MD)
        ---
        key: ordered-fence
        title: Ordered List Fence
        lesson_type: exercise
        release_day: 0
        required: true
        ---

        10. Show how inline solution markers look in Markdown:

            ```markdown
            <!-- block key=fake type=text -->
            <!-- solution -->
            Example answer inside list-item fence
            <!-- endsolution -->
            ```

            Keep this learner text after the fence in the learner body.

        <!-- solution -->
        Real staff solution for ordered-fence.
      MD

      write_repo_file(dir, "modules/01-core/02-list-fence-no-real-sol.md", <<~MD)
        ---
        key: ordered-fence-no-sol
        title: Ordered List Fence Without Solution
        lesson_type: reading
        release_day: 0
        required: true
        ---

        10. Example without a real solution below:

            ```markdown
            <!-- solution -->
            Not a real solution
            ```

        Learner closing paragraph must stay in body.

        - Bullet item with fence:

          ~~~markdown
          <!-- solution -->
          ~~~

        Top-level indented code block with literal backticks does not open a fence:

            ```not-a-fence
            still indented code
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      lessons = package.dig("modules", 0, "lessons")

      first_block = lessons[0].dig("blocks", 0)
      assert_includes first_block["body"], "<!-- solution -->"
      assert_includes first_block["body"], "<!-- block key=fake type=text -->"
      assert_includes first_block["body"], "Keep this learner text after the fence in the learner body."
      assert_equal "Real staff solution for ordered-fence.", first_block["solution"]
      refute_includes first_block["body"], "Real staff solution for ordered-fence."

      second_block = lessons[1].dig("blocks", 0)
      assert_includes second_block["body"], "<!-- solution -->"
      assert_includes second_block["body"], "Learner closing paragraph must stay in body."
      assert_nil second_block["solution"]
    end

    # Unclosed fence inside a 10. ordered-list item is still rejected as unterminated
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-unclosed-list-fence.md", <<~MD)
        ---
        key: unclosed-list-fence
        title: Unclosed List Fence
        lesson_type: exercise
        release_day: 0
        required: true
        ---

        10. Forgot to close fence:

            ```markdown
            <!-- solution -->
            Secret that must not leak
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Unterminated fenced code block"
    end
  end

  test "rejects explicit solution_file that points to a discovered lesson file" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-exercise.md", <<~MD)
        ---
        key: ex-one
        title: Exercise One
        lesson_type: exercise
        release_day: 0
        required: true
        solution_file: modules/01-core/02-answer-lesson.md
        ---
        Solve this.
      MD
      write_repo_file(dir, "modules/01-core/02-answer-lesson.md", minimal_lesson(key: "answer-lesson"))

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "solution_file cannot reference a discovered lesson file"
      assert_includes error.message, "modules/01-core/02-answer-lesson.md"

      # Symlink pointing to a discovered lesson file is also caught via canonical path
      FileUtils.mkdir_p(File.join(dir, "solutions"))
      File.symlink(
        File.join(dir, "modules/01-core/02-answer-lesson.md"),
        File.join(dir, "solutions/alias-to-lesson.md")
      )
      write_repo_file(dir, "modules/01-core/01-exercise.md", <<~MD)
        ---
        key: ex-one
        title: Exercise One
        lesson_type: exercise
        release_day: 0
        required: true
        solution_file: solutions/alias-to-lesson.md
        ---
        Solve this.
      MD

      sym_error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes sym_error.message, "solution_file cannot reference a discovered lesson file"

      # Explicit solution_file outside lesson discovery remains valid
      write_repo_file(dir, "private/ex-one-answer.md", "Private external solution\n")
      write_repo_file(dir, "modules/01-core/01-exercise.md", <<~MD)
        ---
        key: ex-one
        title: Exercise One
        lesson_type: exercise
        release_day: 0
        required: true
        solution_file: private/ex-one-answer.md
        ---
        Solve this.
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      assert_equal "Private external solution", package.dig("modules", 0, "lessons", 0, "blocks", 0, "solution")
    end
  end

  test "rejects distinct explicit solution_file and convention-based solution file while allowing either alone" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-ex.md", <<~MD)
        ---
        key: dual-sol
        title: Dual Solution
        lesson_type: exercise
        release_day: 0
        required: true
        solution_file: solutions/custom-answer.md
        ---
        Prompt
      MD
      write_repo_file(dir, "solutions/custom-answer.md", "Explicit answer\n")
      write_repo_file(dir, "solutions/dual-sol.md", "Convention answer\n")

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "Conflicting solution sources (solution_file and solutions_dir)"

      # Explicit solution_file pointing to the exact same file as convention path is allowed
      write_repo_file(dir, "modules/01-core/01-ex.md", <<~MD)
        ---
        key: dual-sol
        title: Dual Solution
        lesson_type: exercise
        release_day: 0
        required: true
        solution_file: solutions/dual-sol.md
        ---
        Prompt
      MD
      same_pkg = CoursePackageMarkdownConverter.new(dir).call
      assert_equal "Convention answer", same_pkg.dig("modules", 0, "lessons", 0, "blocks", 0, "solution")

      # Explicit-only works when convention file does not exist
      File.unlink(File.join(dir, "solutions/dual-sol.md"))
      write_repo_file(dir, "modules/01-core/01-ex.md", <<~MD)
        ---
        key: dual-sol
        title: Dual Solution
        lesson_type: exercise
        release_day: 0
        required: true
        solution_file: solutions/custom-answer.md
        ---
        Prompt
      MD
      explicit_pkg = CoursePackageMarkdownConverter.new(dir).call
      assert_equal "Explicit answer", explicit_pkg.dig("modules", 0, "lessons", 0, "blocks", 0, "solution")
    end
  end

  test "dispatches inline YAML vs key=value block attributes by first separator even when quoted values contain = or :" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-inline-attrs.md", <<~MD)
        ---
        key: inline-attrs
        title: Inline Attrs
        lesson_type: reading
        release_day: 0
        required: true
        ---

        <!-- block key: intro, type: text, title: "a=b" -->
        YAML inline block with equals in title.

        <!-- block key=summary type=text title="part: 2" -->
        KV inline block with colon in title.
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      blocks = package.dig("modules", 0, "lessons", 0, "blocks")
      assert_equal 2, blocks.size

      assert_equal "intro", blocks[0]["key"]
      assert_equal "text", blocks[0]["block_type"]
      assert_equal "a=b", blocks[0]["title"]

      assert_equal "summary", blocks[1]["key"]
      assert_equal "text", blocks[1]["block_type"]
      assert_equal "part: 2", blocks[1]["title"]
    end
  end

  test "PKG-01 round-trip converts synthetic fixture with 4 sections, imports into DB, and rejects invalid variant" do
    valid_dir = Rails.root.join("test", "fixtures", "files", "course_packages", "pkg_01_valid").to_s
    invalid_dir = Rails.root.join("test", "fixtures", "files", "course_packages", "pkg_01_invalid").to_s

    expected_segments = [
      { "label" => "Route table overview", "start_seconds" => 0, "end_seconds" => 312, "required" => true },
      { "label" => "Controller actions and params", "start_seconds" => 312, "end_seconds" => 870, "required" => true },
      { "label" => "Extended Q&A tangent", "start_seconds" => 870, "end_seconds" => 1265, "required" => false },
      { "label" => "Live debugging walkthrough", "start_seconds" => 3730, "end_seconds" => 4500, "required" => true }
    ]

    # Convert via Ruby service and standalone CLI (ensures zero Rails runtime coupling)
    json = CoursePackageMarkdownConverter.new(valid_dir).to_json
    cli = Rails.root.join("..", "scripts", "course-package-convert").to_s
    cli_stdout, cli_stderr, cli_status = Open3.capture3(RbConfig.ruby, cli, valid_dir)
    assert cli_status.success?, "Standalone CLI failed: #{cli_stderr}"
    assert_equal json, cli_stdout

    parsed = JSON.parse(json)
    recording_json_block = parsed.dig("modules", 0, "lessons", 0, "blocks", 0)
    assert_equal "recording", recording_json_block["block_type"]
    assert_equal "", recording_json_block["body"]
    assert_equal expected_segments, recording_json_block["video_segments"]

    # Import into DB and confirm exact lesson-editor metadata contract
    first_import = CoursePackageImporter.new(parsed).call
    assert_equal false, first_import[:unchanged]
    curriculum = Curriculum.find(first_import[:curriculum_id])
    saved_block = curriculum.modules.ordered.first.lessons.ordered.first.content_blocks.ordered.first

    assert_equal "recording", saved_block.block_type
    assert_equal "", saved_block.body
    assert_equal expected_segments, saved_block.metadata["video_segments"]
    assert_equal VideoSegmentSet::CURRENT_VERSION, saved_block.metadata["video_segments_version"]
    assert_equal "staff_authored", saved_block.metadata["video_segments_review_method"]
    assert_equal Date.current.iso8601, saved_block.metadata["video_segments_reviewed_at"]

    # Section IDs (start:end timestamp pairs) work with LessonVideoSections and stay identical on re-import
    saved_block.update!(s3_video_key: "content_videos/550e8400-e29b-41d4-a716-446655440000/routing.mp4")
    sections_before = LessonVideoSections.new(saved_block)
    assert sections_before.core?
    reimport = CoursePackageImporter.new(parsed).call
    assert_equal({ curriculum_id: curriculum.id, unchanged: true }, reimport)
    assert_equal expected_segments, saved_block.reload.metadata["video_segments"]

    # Invalid PKG-01 variant fails explicitly with file path, line number, and section number
    error = assert_raises(CoursePackageMarkdownConverter::Error) do
      CoursePackageMarkdownConverter.new(invalid_dir).call
    end
    assert_includes error.message, "modules/01-routing/01-routing-basics.md:11"
    assert_includes error.message, "Recording section 2 must end after it starts"
  end

  test "parses markdown recording sections across bullet styles, separators, h:mm:ss, single-block lessons, chronological sorting, overlaps, and YAML metadata" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)

      # Single-block video lesson with out-of-order sections, overlapping ranges, * bullets, em-dash, spaces, and case-insensitive (Optional)
      write_repo_file(dir, "modules/01-core/01-single-video.md", <<~MD)
        ---
        key: single-video
        title: Single Video Lesson
        lesson_type: video
        release_day: 0
        required: true
        ---

        * 1:05:00 — 1:12:30 Wrap-up Q&A (Optional)
        - 0:00 - 5:12 Intro - part 1
        + 05:12–14:30 Core deep dive
        - 05:12–14:30 Side note on same footage (OPTIONAL)
      MD

      # Multi-block lesson using YAML video_segments on a video block while keeping prose in adjacent text block
      write_repo_file(dir, "modules/01-core/02-yaml-sections.md", <<~MD)
        ---
        key: yaml-sections
        title: YAML Sections Lesson
        lesson_type: video
        release_day: 1
        required: true
        blocks:
          clip:
            video_segments:
              - label: Second part
                start_seconds: 300
                end_seconds: 600
                required: false
              - label: First part
                start_seconds: 0
                end_seconds: 300
        ---

        <!-- block key=clip type=video -->

        <!-- block key=reading type=text -->
        - 00:00–05:00 Timestamp list inside a text block stays literal prose.
      MD

      # Existing video block without sections emits no video_segments key
      write_repo_file(dir, "modules/01-core/03-placeholder.md", <<~MD)
        ---
        key: placeholder
        title: Empty Video Placeholder
        lesson_type: video
        release_day: 2
        required: true
        ---

        <!-- block key=clip type=video -->
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      lessons = package.dig("modules", 0, "lessons")

      single_block = lessons[0].dig("blocks", 0)
      assert_equal "video", single_block["block_type"]
      assert_equal "", single_block["body"]
      assert_equal [
        { "label" => "Intro - part 1", "start_seconds" => 0, "end_seconds" => 312, "required" => true },
        { "label" => "Core deep dive", "start_seconds" => 312, "end_seconds" => 870, "required" => true },
        { "label" => "Side note on same footage", "start_seconds" => 312, "end_seconds" => 870, "required" => false },
        { "label" => "Wrap-up Q&A", "start_seconds" => 3900, "end_seconds" => 4350, "required" => false }
      ], single_block["video_segments"]

      yaml_clip, yaml_text = lessons[1].fetch("blocks")
      assert_equal [
        { "label" => "First part", "start_seconds" => 0, "end_seconds" => 300, "required" => true },
        { "label" => "Second part", "start_seconds" => 300, "end_seconds" => 600, "required" => false }
      ], yaml_clip["video_segments"]
      refute yaml_text.key?("video_segments")
      assert_equal "- 00:00–05:00 Timestamp list inside a text block stays literal prose.", yaml_text["body"]

      placeholder_clip = lessons[2].dig("blocks", 0)
      refute placeholder_clip.key?("video_segments")
      assert_equal "", placeholder_clip["body"]

      # Verify full package passes CoursePackageImporter validation
      assert_equal 3, CoursePackageImporter.new(package).preview[:lessons]
    end
  end

  test "rejects invalid recording sections with file path, line number, and section number without silent drops" do
    cases = [
      [
        "end equals start",
        "- 00:00–05:00 Intro\n- 05:00–05:00 Zero length",
        11,
        "Recording section 2 must end after it starts"
      ],
      [
        "end before start",
        "- 10:00–09:59 Backwards",
        10,
        "Recording section 1 must end after it starts"
      ],
      [
        "missing label",
        "- 00:00–05:00",
        10,
        "Recording section 1 needs a label"
      ],
      [
        "optional tag without label",
        "- 00:00–05:00 (optional)",
        10,
        "Recording section 1 needs a label"
      ],
      [
        "label over 120 chars",
        "- 00:00–05:00 #{'a' * 121}",
        10,
        "Recording section 1 label is too long"
      ],
      [
        "bad seconds 99",
        "- 00:99–05:00 Bad seconds",
        10,
        'Invalid timestamp "00:99" in recording section 1'
      ],
      [
        "bad hours minutes >= 60",
        "- 1:60:00–2:00:00 Bad minutes",
        10,
        'Invalid timestamp "1:60:00" in recording section 1'
      ],
      [
        "standalone letter O typo in timestamp",
        "- 05:OO–10:OO Demo",
        10,
        'Invalid timestamp "05:OO" in recording section 1'
      ],
      [
        "two-space nested timestamp bullet inside section list",
        "- 00:00–05:00 Intro\n  - 01:00–02:00 Nested",
        11,
        "Nested recording section 2 is not supported"
      ],
      [
        "lone nested timestamp bullet",
        "  - 00:00–01:00 Nested",
        10,
        "Nested recording section 1 is not supported"
      ],
      [
        "missing bullet prefix on timestamp line",
        "00:00–05:00 Forgot bullet",
        10,
        "Invalid recording section 1"
      ],
      [
        "section resumed after trailing prose line",
        "- 00:00–05:00 Intro\nTrailing note\n- 05:00–10:00 Resumed",
        12,
        "Recording section 2 cannot appear after trailing text"
      ],
      [
        "more than 40 sections",
        (0...41).map { |i| format("- %02d:00–%02d:30 Section %d", i, i, i + 1) }.join("\n"),
        50,
        "A recording can have at most 40 sections"
      ],
      [
        "media URL hidden inside section label",
        "- 00:00–05:00 Watch https://vimeo.com/12345",
        10,
        "Media must be attached through the normal upload flow"
      ],
      [
        "protocol-relative URL hidden inside section label",
        "- 00:00–05:00 Watch //vimeo.com/123",
        10,
        "Media must be attached through the normal upload flow"
      ],
      [
        "protocol-relative URL with userinfo hidden inside section label",
        "- 00:00–05:00 Watch //user@vimeo.com/123",
        10,
        "Media must be attached through the normal upload flow"
      ],
      [
        "protocol-relative bracketed IPv6 URL hidden inside section label",
        "- 00:00–05:00 Watch //[::1]/clip",
        10,
        "Media must be attached through the normal upload flow"
      ],
      [
        "standalone missing space before label on bullet",
        "- 0:00–1:00Intro",
        10,
        'Invalid timestamp "1:00Intro" in recording section 1'
      ],
      [
        "managed S3 key right after File: in section label",
        "- 00:00–05:00 File:content_videos/550e8400-e29b-41d4-a716-446655440000/lesson.mp4",
        10,
        "Media must be attached through the normal upload flow"
      ],
      [
        "NUL character inside section label",
        "- 00:00–05:00 Bad\u0000Label",
        10,
        "Recording section 1 label cannot contain NUL characters"
      ],
      [
        "trailing NUL character at end of Markdown section line",
        "- 00:00–05:00 Intro\u0000",
        10,
        "Recording section 1 label cannot contain NUL characters"
      ],
      [
        "standalone NUL-only line inside section list",
        "- 00:00–05:00 Intro\n\u0000",
        11,
        "Recording section 2 label cannot contain NUL characters"
      ]
    ]

    cases.each do |description, block_body, expected_line, expected_fragment|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/01-bad-sections.md", <<~MD)
          ---
          key: bad-sections
          title: Bad Sections
          lesson_type: video
          release_day: 0
          required: true
          ---

          <!-- block key=recording type=recording -->
          #{block_body}
        MD

        error = assert_raises(CoursePackageMarkdownConverter::Error, "Expected failure for #{description}") do
          CoursePackageMarkdownConverter.new(dir).call
        end
        assert_includes error.message, "modules/01-core/01-bad-sections.md:#{expected_line}", "Wrong line for #{description}: #{error.message}"
        assert_includes error.message, expected_fragment, "Wrong message for #{description}: #{error.message}"
      end
    end
  end

  test "rejects video_segments on non-video blocks, conflicting section sources, and disallowed video media keys" do
    # Non-video block with YAML video_segments
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-text-segments.md", <<~MD)
        ---
        key: text-segments
        title: Text Segments
        lesson_type: reading
        release_day: 0
        required: true
        video_segments:
          - label: Intro
            start_seconds: 0
            end_seconds: 60
        ---
        Reading body.
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "modules/01-core/01-text-segments.md"
      assert_includes error.message, "Recording sections are only allowed on video or recording blocks"
    end

    # Conflicting YAML video_segments and inline section list
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-conflict-segments.md", <<~MD)
        ---
        key: conflict-segments
        title: Conflict Segments
        lesson_type: video
        release_day: 0
        required: true
        blocks:
          recording:
            video_segments:
              - label: From YAML
                start_seconds: 0
                end_seconds: 60
        ---

        <!-- block key=recording type=recording -->
        - 00:00–01:00 From Markdown
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "cannot specify both 'video_segments' metadata and an inline recording section list"
    end

    # Other video/s3/media keys remain rejected
    %w[video_url s3_video_key video_versions video_segments_version media_url].each do |bad_key|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/01-bad-key.md", <<~MD)
          ---
          key: bad-key
          title: Bad Key
          lesson_type: video
          release_day: 0
          required: true
          ---

          <!-- block key=recording type=recording #{bad_key}="forbidden" -->
        MD

        error = assert_raises(CoursePackageMarkdownConverter::Error) do
          CoursePackageMarkdownConverter.new(dir).call
        end
        assert_includes error.message, "Media must be attached through the normal upload flow"
      end
    end
  end

  test "keeps ordinary prose, schedule bullets, and am/pm ranges in recording blocks as body text and supports CRLF section lists" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-prose-recording.md", <<~MD)
        ---
        key: prose-recording
        title: Recording With Ordinary Prose
        lesson_type: video
        release_day: 0
        required: true
        blocks:
          literal-range:
            block_type: recording
            body: "- 0:00–1:00 Kept as literal body text"
        ---

        <!-- block key=agenda type=recording -->
        - 0:00–oops Demo
        - 10:30 — break
        - 10:30 - Lunch
        - 1:00–2:00pm office hours
        - 1:00–2:00 PM office hours
        - Budget and timing

        <!-- block key=note type=video -->
        10:30 is when we pause.

        <!-- block key=valid-range type=recording -->
        - 0:00–1:00 Intro
        - 1:00–2:00 Amazon demo

        <!-- block key=literal-range type=recording -->
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      agenda_block, note_block, valid_range_block, literal_range_block = package.dig("modules", 0, "lessons", 0, "blocks")
      refute agenda_block.key?("video_segments")
      assert_equal(
        "- 0:00–oops Demo\n- 10:30 — break\n- 10:30 - Lunch\n- 1:00–2:00pm office hours\n- 1:00–2:00 PM office hours\n- Budget and timing",
        agenda_block["body"]
      )
      refute note_block.key?("video_segments")
      assert_equal "10:30 is when we pause.", note_block["body"]
      assert_equal "", valid_range_block["body"]
      assert_equal [
        { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 60, "required" => true },
        { "label" => "Amazon demo", "start_seconds" => 60, "end_seconds" => 120, "required" => true }
      ], valid_range_block["video_segments"]
      refute literal_range_block.key?("video_segments")
      assert_equal "- 0:00–1:00 Kept as literal body text", literal_range_block["body"]
      assert_equal 1, CoursePackageImporter.new(package).preview[:lessons]
    end

    # CRLF section list produces byte-identical JSON to LF and accurate line numbers on errors
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      lesson_lf = <<~MD
        ---
        key: crlf-sections
        title: CRLF Sections
        lesson_type: video
        release_day: 0
        required: true
        ---

        <!-- block key=recording type=recording -->
        - 00:00–05:12 Intro
        + 05:12–10:00 Walkthrough (optional)
      MD

      write_repo_file(dir, "modules/01-core/01-crlf.md", lesson_lf)
      lf_json = CoursePackageMarkdownConverter.new(dir).to_json

      write_repo_file(dir, "modules/01-core/01-crlf.md", lesson_lf.gsub("\n", "\r\n"))
      crlf_json = CoursePackageMarkdownConverter.new(dir).to_json

      assert_equal lf_json, crlf_json
      parsed = JSON.parse(crlf_json)
      assert_equal [
        { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 312, "required" => true },
        { "label" => "Walkthrough", "start_seconds" => 312, "end_seconds" => 600, "required" => false }
      ], parsed.dig("modules", 0, "lessons", 0, "blocks", 0, "video_segments")
      assert_equal "", parsed.dig("modules", 0, "lessons", 0, "blocks", 0, "body")

      bad_crlf = lesson_lf.sub("+ 05:12–10:00 Walkthrough (optional)", "  - 05:12–10:00 Nested").gsub("\n", "\r\n")
      write_repo_file(dir, "modules/01-core/01-crlf.md", bad_crlf)
      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "modules/01-core/01-crlf.md:11"
      assert_includes error.message, "Nested recording section 2"
    end
  end

  test "rejects YAML sexagesimal clock strings and non-decimal seconds in structured video_segments" do
    cases = [
      [
        "frontmatter unquoted MM:SS sexagesimal",
        <<~MD,
          ---
          key: yaml-sexagesimal
          title: YAML Sexagesimal
          lesson_type: video
          release_day: 0
          required: true
          video_segments:
            - label: Intro
              start_seconds: 0
              end_seconds: 05:12
          ---
        MD
        10
      ],
      [
        "multi-block frontmatter blocks map sexagesimal",
        <<~MD,
          ---
          key: yaml-blocks-sexagesimal
          title: YAML Blocks Sexagesimal
          lesson_type: video
          release_day: 0
          required: true
          blocks:
            recording:
              video_segments:
                - label: Intro
                  start_seconds: 0
                  end_seconds: 05:12
          ---

          <!-- block key=recording type=recording -->
        MD
        12
      ],
      [
        "multiline block marker octal literal",
        <<~MD,
          ---
          key: yaml-octal
          title: YAML Octal
          lesson_type: video
          release_day: 0
          required: true
          ---

          <!-- block
          key: recording
          block_type: recording
          video_segments:
            - label: Intro
              start_seconds: 0
              end_seconds: 010
          -->
        MD
        15
      ],
      [
        "quoted clock string in YAML",
        <<~MD,
          ---
          key: yaml-quoted-clock
          title: YAML Quoted Clock
          lesson_type: video
          release_day: 0
          required: true
          video_segments:
            - label: Intro
              start_seconds: 0
              end_seconds: "05:12"
          ---
        MD
        10
      ],
      [
        "underscore integer literal in YAML",
        <<~MD,
          ---
          key: yaml-underscore
          title: YAML Underscore
          lesson_type: video
          release_day: 0
          required: true
          video_segments:
            - label: Intro
              start_seconds: 0
              end_seconds: 1_000
          ---
        MD
        10
      ]
    ]

    cases.each do |description, markdown, expected_line|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/01-bad-yaml.md", markdown)

        error = assert_raises(CoursePackageMarkdownConverter::Error, "Expected failure for #{description}") do
          CoursePackageMarkdownConverter.new(dir).call
        end
        assert_includes error.message, "modules/01-core/01-bad-yaml.md:#{expected_line}", "Wrong line for #{description}: #{error.message}"
        assert_includes error.message, "plain decimal seconds"
        assert_includes error.message, "Markdown bullet list syntax"
      end
    end
  end

  test "rejects protocol-relative URLs, File: S3 keys, and NUL in YAML video_segments labels" do
    [
      [ "Watch //vimeo.com/123", "Media must be attached through the normal upload flow" ],
      [ "Watch //user@vimeo.com/123", "Media must be attached through the normal upload flow" ],
      [ "Watch //[::1]/clip", "Media must be attached through the normal upload flow" ],
      [ "File:recordings/cohort_4/20261004120000_deadbeef_session.mp4", "Media must be attached through the normal upload flow" ],
      [ "Intro\\u0000Part", "Recording section 1 label cannot contain NUL characters" ]
    ].each do |label_yaml, expected_message|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/01-bad-label.md", <<~MD)
          ---
          key: bad-yaml-label
          title: Bad YAML Label
          lesson_type: video
          release_day: 0
          required: true
          video_segments:
            - label: "#{label_yaml}"
              start_seconds: 0
              end_seconds: 60
          ---
        MD

        error = assert_raises(CoursePackageMarkdownConverter::Error) do
          CoursePackageMarkdownConverter.new(dir).call
        end
        assert_includes error.message, expected_message
      end
    end
  end

  test "converter preserves deterministic source order for tied start_seconds across 17 sections" do
    starts = [ 1, 0 ] + Array.new(15, 1)
    lines = starts.each_with_index.map do |start_seconds, index|
      format("- 00:%02d–00:%02d Section %d", start_seconds, start_seconds + 10, index)
    end.join("\n")

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-tied-starts.md", <<~MD)
        ---
        key: tied-starts
        title: Tied Starts
        lesson_type: video
        release_day: 0
        required: true
        ---

        <!-- block key=recording type=recording -->
        #{lines}
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      segments = package.dig("modules", 0, "lessons", 0, "blocks", 0, "video_segments")
      expected_labels = [ "Section 1", "Section 0" ] + (2..16).map { |i| "Section #{i}" }
      assert_equal expected_labels, segments.map { |s| s["label"] }
    end
  end

  test "preserves intro and trailing prose around recording sections and rejects sections resumed after trailing prose" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)

      write_repo_file(dir, "modules/01-core/01-prose-and-sections.md", <<~MD)
        ---
        key: prose-and-sections
        title: Prose and Sections
        lesson_type: video
        release_day: 0
        required: true
        ---

        <!-- block key=intro-only type=recording -->
        Watch this session before starting the lab.

        - Clone the starter repo first
        - 1:00–2:00pm office hours

        - 00:00–05:12 Intro
        - 05:12–14:30 Walkthrough

        <!-- block key=trailing-only type=video -->
        - 00:00–03:00 Setup
        - 03:00–08:00 Demo

        Pause here and run the test suite.
        - Check the controller logs
        - 1:00–2:00 PM office hours

        <!-- block key=both-sides type=recording -->
        Watch this session.

        - 00:00–02:00 Overview
        - 02:00–06:00 Q&A (optional)

        After watching, open the exercise below.
      MD

      write_repo_file(dir, "modules/01-core/02-single-block-intro.md", <<~MD)
        ---
        key: single-block-intro
        title: Single Block Intro
        lesson_type: video
        release_day: 1
        required: true
        ---

        Watch this session.

        - 00:00–04:00 Part one
        - 04:00–09:00 Part two
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      lessons = package.dig("modules", 0, "lessons")
      intro_block, trailing_block, both_block = lessons[0].fetch("blocks")

      assert_equal(
        "Watch this session before starting the lab.\n\n- Clone the starter repo first\n- 1:00–2:00pm office hours",
        intro_block["body"]
      )
      assert_equal [
        { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 312, "required" => true },
        { "label" => "Walkthrough", "start_seconds" => 312, "end_seconds" => 870, "required" => true }
      ], intro_block["video_segments"]

      assert_equal(
        "Pause here and run the test suite.\n- Check the controller logs\n- 1:00–2:00 PM office hours",
        trailing_block["body"]
      )
      assert_equal [
        { "label" => "Setup", "start_seconds" => 0, "end_seconds" => 180, "required" => true },
        { "label" => "Demo", "start_seconds" => 180, "end_seconds" => 480, "required" => true }
      ], trailing_block["video_segments"]

      assert_equal "Watch this session.\n\nAfter watching, open the exercise below.", both_block["body"]
      assert_equal [
        { "label" => "Overview", "start_seconds" => 0, "end_seconds" => 120, "required" => true },
        { "label" => "Q&A", "start_seconds" => 120, "end_seconds" => 360, "required" => false }
      ], both_block["video_segments"]

      single_block = lessons[1].dig("blocks", 0)
      assert_equal "Watch this session.", single_block["body"]
      assert_equal [
        { "label" => "Part one", "start_seconds" => 0, "end_seconds" => 240, "required" => true },
        { "label" => "Part two", "start_seconds" => 240, "end_seconds" => 540, "required" => true }
      ], single_block["video_segments"]

      assert_equal 2, CoursePackageImporter.new(package).preview[:lessons]
    end

    # A range bullet appearing again after trailing prose or trailing non-range bullets fails with file, line, and section
    [
      [
        "range after trailing paragraph",
        <<~MD,
          Watch this session.

          - 00:00–05:00 Intro
          - 05:00–10:00 Walkthrough

          Remember to commit your work.

          - 10:00–15:00 Late section
        MD
        17,
        "Recording section 3 cannot appear after trailing text"
      ],
      [
        "range after trailing non-range bullet",
        <<~MD,
          - 00:00–05:00 Intro
          - Remember to commit your work
          - 05:00–10:00 Late section
        MD
        12,
        "Recording section 2 cannot appear after trailing text"
      ]
    ].each do |description, block_body, expected_line, expected_fragment|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/01-resumed-sections.md", <<~MD)
          ---
          key: resumed-sections
          title: Resumed Sections
          lesson_type: video
          release_day: 0
          required: true
          ---

          <!-- block key=recording type=recording -->
          #{block_body.chomp}
        MD

        error = assert_raises(CoursePackageMarkdownConverter::Error, "Expected failure for #{description}") do
          CoursePackageMarkdownConverter.new(dir).call
        end
        assert_includes error.message, "modules/01-core/01-resumed-sections.md:#{expected_line}", "Wrong line for #{description}: #{error.message}"
        assert_includes error.message, expected_fragment, "Wrong message for #{description}: #{error.message}"
      end
    end
  end

  test "excludes fenced code blocks from recording section detection and parsing while importing real sections outside fences" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-fenced-sections.md", <<~MD)
        ---
        key: fenced-sections
        title: Fenced Sections
        lesson_type: video
        release_day: 0
        required: true
        blocks:
          yaml-plus-fence:
            video_segments:
              - label: From YAML
                start_seconds: 0
                end_seconds: 60
        ---

        <!-- block key=backtick-only type=recording -->
        Example timestamp list:

        ```markdown
        - 00:00–00:30 Example
        ```

        <!-- block key=tilde-only type=video -->
        ~~~markdown
        - 00:00–00:30 Example inside tildes
        ~~~

        <!-- block key=fence-before-and-after type=recording -->
        Format reference:

        ````markdown
        ```
        - 00:00–00:30 Example inside four-backtick fence
        ```
        ````

        - 00:00–05:00 Real intro
        - 05:00–12:00 Real demo

        ~~~text
        - 12:00–15:00 Trailing example inside fence
        ~~~

        <!-- block key=yaml-plus-fence type=recording -->
        ```markdown
        - 00:00–00:30 Example does not conflict with YAML video_segments
        ```
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      backtick_only, tilde_only, fence_with_real, yaml_plus_fence = package.dig("modules", 0, "lessons", 0, "blocks")

      refute backtick_only.key?("video_segments")
      assert_equal "Example timestamp list:\n\n```markdown\n- 00:00–00:30 Example\n```", backtick_only["body"]

      refute tilde_only.key?("video_segments")
      assert_equal "~~~markdown\n- 00:00–00:30 Example inside tildes\n~~~", tilde_only["body"]

      assert_equal [
        { "label" => "Real intro", "start_seconds" => 0, "end_seconds" => 300, "required" => true },
        { "label" => "Real demo", "start_seconds" => 300, "end_seconds" => 720, "required" => true }
      ], fence_with_real["video_segments"]
      assert_equal(
        "Format reference:\n\n````markdown\n```\n- 00:00–00:30 Example inside four-backtick fence\n```\n````\n\n~~~text\n- 12:00–15:00 Trailing example inside fence\n~~~",
        fence_with_real["body"]
      )

      assert_equal [
        { "label" => "From YAML", "start_seconds" => 0, "end_seconds" => 60, "required" => true }
      ], yaml_plus_fence["video_segments"]
      assert_equal "```markdown\n- 00:00–00:30 Example does not conflict with YAML video_segments\n```", yaml_plus_fence["body"]

      assert_equal 1, CoursePackageImporter.new(package).preview[:lessons]
    end

    # A real section after a trailing fenced code block is still rejected with file, line, and section
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-section-after-fence.md", <<~MD)
        ---
        key: section-after-fence
        title: Section After Fence
        lesson_type: video
        release_day: 0
        required: true
        ---

        <!-- block key=recording type=recording -->
        - 00:00–05:00 Intro

        ```markdown
        - 00:00–00:30 Example
        ```

        - 05:00–10:00 Resumed after fence
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) do
        CoursePackageMarkdownConverter.new(dir).call
      end
      assert_includes error.message, "modules/01-core/01-section-after-fence.md:16"
      assert_includes error.message, "Recording section 2 cannot appear after trailing text"
    end
  end

  test "supports blank lines between sections, wrapped labels, intro bullet fences, opposite fence markers, and prose homework ranges" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-section-edge-cases.md", <<~MD)
        ---
        key: section-edge-cases
        title: Section Edge Cases
        lesson_type: video
        release_day: 0
        required: true
        ---

        <!-- block key=blank-lines-and-homework type=recording -->
        Watch the walkthrough carefully.

        - 00:00–05:00 Intro

        - 05:00–10:00 Walkthrough


        - 10:00–15:00 Wrap-up (optional)

        - Rewatch 00:30–01:00 and write down the command.

        <!-- block key=wrapped-labels type=video -->
        Overview notes.

        - 00:00–05:00 Intro to routes
          and controller actions
        - 05:00–10:00 Live debugging
          with Q&A (optional)

        Open the lab when done.

        <!-- block key=intro-bullet-fence type=recording -->
        - Setup checklist:

          ```markdown
          - 00:00–00:30 Example inside intro bullet
          ```

        - 00:00–05:00 Real intro
        - 05:00–10:00 Real demo

        <!-- block key=opposite-fences type=recording -->
        Backtick fence containing tildes:

        ```markdown
        ~~~
        - 00:00–00:30 Fake inside backtick fence
        ~~~
        ```

        - 00:00–05:00 First real section
        - 05:00–10:00 Second real section

        ~~~markdown
        ```
        - 10:00–15:00 Fake inside tilde fence
        ```
        ~~~

        <!-- block key=preserve-blanks-and-unattached-fence type=recording -->
        - Intro checklist item


        - 00:00–05:00 Core demo

        ```ruby
        puts "top-level trailing fence"
        ```
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      blank_lines_block, wrapped_block, intro_bullet_block, opposite_fences_block, blank_preserve_block =
        package.dig("modules", 0, "lessons", 0, "blocks")

      assert_equal [
        { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 300, "required" => true },
        { "label" => "Walkthrough", "start_seconds" => 300, "end_seconds" => 600, "required" => true },
        { "label" => "Wrap-up", "start_seconds" => 600, "end_seconds" => 900, "required" => false }
      ], blank_lines_block["video_segments"]
      assert_equal(
        "Watch the walkthrough carefully.\n\n- Rewatch 00:30–01:00 and write down the command.",
        blank_lines_block["body"]
      )

      assert_equal [
        { "label" => "Intro to routes and controller actions", "start_seconds" => 0, "end_seconds" => 300, "required" => true },
        { "label" => "Live debugging with Q&A", "start_seconds" => 300, "end_seconds" => 600, "required" => false }
      ], wrapped_block["video_segments"]
      assert_equal "Overview notes.\n\nOpen the lab when done.", wrapped_block["body"]

      assert_equal [
        { "label" => "Real intro", "start_seconds" => 0, "end_seconds" => 300, "required" => true },
        { "label" => "Real demo", "start_seconds" => 300, "end_seconds" => 600, "required" => true }
      ], intro_bullet_block["video_segments"]
      assert_equal(
        "- Setup checklist:\n\n  ```markdown\n  - 00:00–00:30 Example inside intro bullet\n  ```",
        intro_bullet_block["body"]
      )

      assert_equal [
        { "label" => "First real section", "start_seconds" => 0, "end_seconds" => 300, "required" => true },
        { "label" => "Second real section", "start_seconds" => 300, "end_seconds" => 600, "required" => true }
      ], opposite_fences_block["video_segments"]
      assert_equal(
        "Backtick fence containing tildes:\n\n```markdown\n~~~\n- 00:00–00:30 Fake inside backtick fence\n~~~\n```\n\n~~~markdown\n```\n- 10:00–15:00 Fake inside tilde fence\n```\n~~~",
        opposite_fences_block["body"]
      )

      assert_equal [
        { "label" => "Core demo", "start_seconds" => 0, "end_seconds" => 300, "required" => true }
      ], blank_preserve_block["video_segments"]
      assert_equal(
        "- Intro checklist item\n\n\n```ruby\nputs \"top-level trailing fence\"\n```",
        blank_preserve_block["body"]
      )

      assert_equal 1, CoursePackageImporter.new(package).preview[:lessons]
    end
  end

  test "keeps non-intent prose bullets in every state and accepts non-nested fences after indented intro bullets" do
    prose_examples = [
      "- 10:30 — break",
      "- 10:00 to 11:00 lab",
      "- v1:2 upgrade",
      "- v1:2–v2:0 upgrade",
      "- 1:00–2:00pm office hours",
      "- 1:00–2:00 PM office hours",
      "- Rewatch 00:30–01:00 and write down the command.",
      "- Budget and timing",
      "10:30 is when we pause."
    ]
    expected_segments = [
      { "label" => "Intro", "start_seconds" => 0, "end_seconds" => 60, "required" => true }
    ]

    prose_examples.each_with_index do |example, index|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/01-prose-states-#{index}.md", <<~MD)
          ---
          key: prose-states-#{index}
          title: Prose States #{index}
          lesson_type: video
          release_day: 0
          required: true
          ---

          <!-- block key=before-list type=recording -->
          #{example}

          - 0:00–1:00 Intro

          <!-- block key=immediately-after-list type=recording -->
          - 0:00–1:00 Intro
          #{example}

          <!-- block key=after-trailing-prose type=recording -->
          - 0:00–1:00 Intro

          Trailing note.
          #{example}
        MD

        package = CoursePackageMarkdownConverter.new(dir).call
        before_block, immediate_block, trailing_block = package.dig("modules", 0, "lessons", 0, "blocks")

        assert_equal expected_segments, before_block["video_segments"], "Wrong segments (before) for #{example.inspect}"
        assert_equal example, before_block["body"], "Wrong body (before) for #{example.inspect}"

        assert_equal expected_segments, immediate_block["video_segments"], "Wrong segments (immediately after list) for #{example.inspect}"
        assert_equal example, immediate_block["body"], "Wrong body (immediately after list) for #{example.inspect}"

        assert_equal expected_segments, trailing_block["video_segments"], "Wrong segments (after trailing prose) for #{example.inspect}"
        assert_equal "Trailing note.\n#{example}", trailing_block["body"], "Wrong body (after trailing prose) for #{example.inspect}"
      end
    end

    # Column-0 fence after an indented intro bullet and fence shallower than open section item are accepted
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-non-nested-fences.md", <<~MD)
        ---
        key: non-nested-fences
        title: Non Nested Fences
        lesson_type: video
        release_day: 0
        required: true
        ---

        <!-- block key=col0-after-indented-intro type=recording -->
          - Indented intro bullet

        - 0:00–1:00 Intro

        ```ruby
        puts "column 0 fence"
        ```

        <!-- block key=shallower-than-wider-section type=recording -->
        - Intro bullet

        -   0:00–1:00 Intro

          ```ruby
          puts "shallower than section content column"
          ```

        <!-- block key=col0-after-aside type=recording -->
        - 0:00–1:00 Intro
          > Aside

        ```ruby
        puts "column 0 fence after aside"
        ```
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      col0_block, shallower_block, col0_after_aside_block = package.dig("modules", 0, "lessons", 0, "blocks")

      assert_equal expected_segments, col0_block["video_segments"]
      assert_equal "  - Indented intro bullet\n\n```ruby\nputs \"column 0 fence\"\n```", col0_block["body"]

      assert_equal expected_segments, shallower_block["video_segments"]
      assert_equal "- Intro bullet\n\n  ```ruby\n  puts \"shallower than section content column\"\n  ```", shallower_block["body"]

      assert_equal expected_segments, col0_after_aside_block["video_segments"]
      assert_equal "  > Aside\n\n```ruby\nputs \"column 0 fence after aside\"\n```", col0_after_aside_block["body"]

      assert_equal 1, CoursePackageImporter.new(package).preview[:lessons]
    end
  end

  test "rejects malformed final range typos, fences nested under timestamp items, and NUL bytes in preserved text" do
    cases = [
      [
        "malformed final range with uppercase O for zero immediately after section list",
        "- 0:00–1:00 Intro\n- 05:OO–10:OO Demo",
        11,
        'Invalid timestamp "05:OO" in recording section 2'
      ],
      [
        "malformed final range with lowercase o for zero immediately after section list",
        "- 0:00–1:00 Intro\n- 05:oo–10:oo Demo",
        11,
        'Invalid timestamp "05:oo" in recording section 2'
      ],
      [
        "missing space before label immediately after section list",
        "- 0:00–1:00 Intro\n- 0:00–1:00Intro",
        11,
        'Invalid timestamp "1:00Intro" in recording section 2'
      ],
      [
        "malformed final range with uppercase O after trailing prose",
        "- 0:00–1:00 Intro\n\nTrailing prose.\n\n- 05:OO–10:OO Demo",
        14,
        "Recording section 2 cannot appear after trailing text"
      ],
      [
        "missing space before label after trailing prose",
        "- 0:00–1:00 Intro\n\nTrailing prose.\n\n- 0:00–1:00Intro",
        14,
        "Recording section 2 cannot appear after trailing text"
      ],
      [
        "valid section after trailing prose",
        "- 0:00–1:00 Intro\n\nTrailing prose.\n\n- 0:00–1:00 Intro",
        14,
        "Recording section 2 cannot appear after trailing text"
      ],
      [
        "fence nested directly under a timestamp item",
        "- 00:00–05:00 Intro\n  ```ruby\n  puts 1\n  ```",
        11,
        "move the code block outside the section list, or into the block's body:"
      ],
      [
        "fence nested under a timestamp item between two timestamp items",
        "- 00:00–05:00 Intro\n\n  ```ruby\n  puts 1\n  ```\n\n- 05:00–10:00 Next",
        12,
        "move the code block outside the section list, or into the block's body:"
      ],
      [
        "blockquote indented under a timestamp item followed by a nested fence after blank line",
        "- 00:00–05:00 Intro\n  > Aside\n\n  ```ruby\n  puts 1\n  ```",
        13,
        "move the code block outside the section list, or into the block's body:"
      ],
      [
        "blockquote indented under a timestamp item followed immediately by a nested fence",
        "- 00:00–05:00 Intro\n  > Aside\n  ```ruby\n  puts 1\n  ```",
        12,
        "move the code block outside the section list, or into the block's body:"
      ],
      [
        "NUL byte in intro prose before recording sections",
        "Watch\u0000 this first.\n\n- 00:00–05:00 Intro",
        10,
        "Block body cannot contain NUL characters"
      ],
      [
        "NUL byte in first trailing prose line after recording sections",
        "- 00:00–05:00 Intro\n\nTrailing\u0000 note.",
        12,
        "Block body cannot contain NUL characters"
      ],
      [
        "NUL byte in subsequent trailing prose line after recording sections",
        "- 00:00–05:00 Intro\n\nTrailing line 1.\nTrailing\u0000 line 2.",
        13,
        "Block body cannot contain NUL characters"
      ],
      [
        "NUL byte inside intro fenced code block",
        "```markdown\n- 00:00–05:00 Bad\u0000Fence\n```\n\n- 00:00–05:00 Intro",
        11,
        "Block body cannot contain NUL characters"
      ],
      [
        "NUL byte inside trailing fenced code block",
        "- 00:00–05:00 Intro\n\n```text\nhello\u0000world\n```",
        13,
        "Block body cannot contain NUL characters"
      ]
    ]

    cases.each do |description, block_body, expected_line, expected_fragment|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/01-regression-cases.md", <<~MD)
          ---
          key: regression-cases
          title: Regression Cases
          lesson_type: video
          release_day: 0
          required: true
          ---

          <!-- block key=recording type=recording -->
          #{block_body}
        MD

        error = assert_raises(CoursePackageMarkdownConverter::Error, "Expected failure for #{description}") do
          CoursePackageMarkdownConverter.new(dir).call
        end
        assert_includes error.message, "modules/01-core/01-regression-cases.md:#{expected_line}", "Wrong line for #{description}: #{error.message}"
        assert_includes error.message, expected_fragment, "Wrong message for #{description}: #{error.message}"
      end
    end
  end

  private

  def with_sample_repo
    Dir.mktmpdir do |dir|
      write_repo_file(dir, "course.yml", <<~YAML)
        key: python-fundamentals
        revision: "2026-10-04"
        title: Python Fundamentals
        description: Hands-on Python practice for beginners.
        total_weeks: 3
      YAML

      write_repo_file(dir, "modules/01-core/module.yml", <<~YAML)
        key: core
        title: Python Core
        description: Variables, functions, and control flow.
        total_days: 21
        schedule_days: daily
      YAML

      write_repo_file(dir, "modules/01-core/README.md", "# Module README (ignored)\n")

      write_repo_file(dir, "modules/01-core/01-read-a-value.md", <<~MD)
        ---
        key: lesson-1
        title: Read a value
        lesson_type: video
        release_day: 1
        required: true
        ---

        <!-- block key=video type=video -->

        <!-- block key=instructions type=text title="Predict what happens" -->
        Predict then run. Example markdown inside a fence stays literal:

        ```markdown
        <!-- block key=fake type=text -->
        <!-- solution -->
        ```

        <!-- block key=practice type=exercise filename=hello.py submission_type=text_submission -->
        Explain what prints when `name` changes.

        <!-- solution -->
        Line 2 reassigns `name` before printing.
      MD

      write_repo_file(dir, "modules/01-core/02-exercise-1.md", <<~MD)
        ---
        key: exercise-1
        title: Sum two numbers
        lesson_type: exercise
        release_day: 1
        required: true
        filename: sum.py
        submission_type: text_submission
        ---
        Write a function `add(a, b)`.
      MD
      write_repo_file(dir, "solutions/exercise-1.md", <<~MD)
        def add(a, b):
            return a + b
      MD

      write_repo_file(dir, "modules/01-core/03-checkpoint.md", <<~MD)
        ---
        key: checkpoint-1
        title: Week 1 Checkpoint
        lesson_type: checkpoint
        release_day: 2
        required: true
        ---
        Confirm you can run scripts locally.
      MD

      write_repo_file(dir, "modules/02-project/module.yml", <<~YAML)
        key: capstone-project
        title: Capstone Project
        description: Apply everything in a small project.
        total_days: 14
        schedule_days: weekdays
        module_type: recording
      YAML

      write_repo_file(dir, "modules/02-project/01-budget-tracker.md", <<~MD)
        ---
        key: budget-tracker
        title: CLI Budget Tracker
        lesson_type: project
        release_day: 0
        required: true
        blocks:
          brief:
            submission_type: repo_and_live_url_submission
            solution_file: solutions/budget-guide.md
            rubric:
              title: Budget Tracker Rubric
              description: Public acceptance criteria for learners and staff.
              criteria:
                - title: Accurate totals
                  description: Calculates income, expenses, and net balance.
                - title: Clear README
                  description: Explains how to install and run the CLI.
        ---

        <!-- block key=walkthrough type=video -->

        <!-- block key=brief type=exercise -->
        Build a CLI budget tracker from the starter CSV.
      MD
      write_repo_file(dir, "solutions/budget-guide.md", "Private instructor grading guide.\n")

      yield dir
    end
  end

  test "supports study_helper on exercise and code_challenge blocks and rejects it on other block types" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-single.md", <<~MD)
        ---
        key: single-ex
        title: Single Exercise
        lesson_type: exercise
        release_day: 0
        required: true
        study_helper: hints_on
        ---
        Solve the exercise.
      MD
      write_repo_file(dir, "modules/01-core/02-multi.md", <<~MD)
        ---
        key: multi-ex
        title: Multi Block
        lesson_type: exercise
        release_day: 0
        required: true
        ---
        <!-- block key=challenge type=code_challenge study_helper=no_ai_help -->
        No AI on this challenge.
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      lessons = package.dig("modules", 0, "lessons")
      assert_equal "hints_on", lessons[0].dig("blocks", 0, "study_helper")
      assert_equal "no_ai_help", lessons[1].dig("blocks", 0, "study_helper")
      assert_equal 2, CoursePackageImporter.new(package).preview[:lessons]
    end

    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-checkpoint.md", <<~MD)
        ---
        key: check
        title: Checkpoint
        lesson_type: checkpoint
        release_day: 0
        required: true
        study_helper: no_ai_help
        ---
        Check your knowledge.
      MD

      error = assert_raises(CoursePackageMarkdownConverter::Error) { CoursePackageMarkdownConverter.new(dir).call }
      assert_includes error.message, "study_helper is only allowed on exercise or code_challenge blocks"
    end
  end

  test "supports a set-only study_helper_final_project on one exercise block" do
    Dir.mktmpdir do |dir|
      write_minimal_course(dir)
      write_repo_file(dir, "modules/01-core/01-single.md", <<~MD)
        ---
        key: single-ex
        title: Single Exercise
        lesson_type: exercise
        release_day: 0
        required: true
        ---
        Practice first.
      MD
      write_repo_file(dir, "modules/01-core/02-project.md", <<~MD)
        ---
        key: project
        title: Project
        lesson_type: exercise
        release_day: 0
        required: true
        ---
        <!-- block key=build type=exercise study_helper=no_ai_help study_helper_final_project=true -->
        Build the expense summary.
      MD

      package = CoursePackageMarkdownConverter.new(dir).call
      lessons = package.dig("modules", 0, "lessons")
      refute lessons[0].dig("blocks", 0).key?("study_helper_final_project")
      assert_equal true, lessons[1].dig("blocks", 0, "study_helper_final_project")
      assert_equal 2, CoursePackageImporter.new(package).preview[:lessons]
    end

    [ [ "exercise", "false", "study_helper_final_project can only be true" ],
      [ "checkpoint", "true", "study_helper_final_project is only allowed on exercise or code_challenge blocks" ] ].each do |lesson_type, value, message|
      Dir.mktmpdir do |dir|
        write_minimal_course(dir)
        write_repo_file(dir, "modules/01-core/01-project.md", <<~MD)
          ---
          key: project
          title: Project
          lesson_type: #{lesson_type}
          release_day: 0
          required: true
          study_helper_final_project: #{value}
          ---
          Build it.
        MD

        error = assert_raises(CoursePackageMarkdownConverter::Error) { CoursePackageMarkdownConverter.new(dir).call }
        assert_includes error.message, message
      end
    end
  end

  def write_minimal_course(dir, schedule_days: "daily", total_days: 7)
    write_repo_file(dir, "course.yml", <<~YAML)
      key: sample-course
      revision: "2026-10-04"
      title: Sample Course
      total_weeks: #{total_days.fdiv(7).ceil}
    YAML

    write_repo_file(dir, "modules/01-core/module.yml", <<~YAML)
      key: core
      title: Core
      total_days: #{total_days}
      schedule_days: #{schedule_days}
    YAML
  end

  def minimal_lesson(key:, release_day: 0)
    <<~MD
      ---
      key: #{key}
      title: Lesson #{key}
      lesson_type: reading
      release_day: #{release_day}
      required: true
      ---
      Lesson body for #{key}.
    MD
  end

  def write_repo_file(root, rel_path, content)
    full = File.join(root, rel_path)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end
end
