require "test_helper"

class LessonBlockEditorTest < ActionDispatch::IntegrationTest
  def setup
    @curriculum = Curriculum.create!(name: "Synthetic Web Lab")
    @cohort = Cohort.create!(curriculum: @curriculum, name: "Cohort 3", start_date: Date.current, status: :active)
    @module = CurriculumModule.create!(curriculum: @curriculum, name: "JavaScript basics", position: 0, day_offset: 0, schedule_days: "weekdays")
    @lesson = Lesson.create!(curriculum_module: @module, title: "Make decisions", position: 0, release_day: 0)
    @text = @lesson.content_blocks.create!(block_type: :text, position: 0, title: "Why decisions matter", body: "## Why\nUse `if`.")
    @video = @lesson.content_blocks.create!(block_type: :video, position: 1, title: "Walkthrough", video_url: "https://example.invalid/walkthrough")
    @exercise = @lesson.content_blocks.create!(block_type: :exercise, position: 2, title: "Ticket prices", body: "Write `ticketPrice(age)`.",
                                               filename: "tickets.js", submission_type: :text_submission)
    @checkpoint = @lesson.content_blocks.create!(block_type: :checkpoint, position: 3, title: "Quick check")
    @check = @checkpoint.create_knowledge_check!(prompt: "What does else run?", options: [ "Everything else", "Nothing" ], correct_option: 0,
                                                 explanation: "else catches every other case.")

    @admin = user(:admin, "admin")
    @other_admin = user(:admin, "admin-two")
    @instructor = user(:instructor, "instructor")
    @student = user(:student, "student")
    @enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
  end

  test "the editor refuses an optional-only required lesson and accepts it as optional" do
    keep = payload[:blocks].find { |block| block[:id] == @video.id }.merge(metadata: { optional_extra: true })
    removed = [ @text.id, @exercise.id, @checkpoint.id ]

    put_editor(@admin, payload(blocks: [ keep ], removed_block_ids: removed))
    assert_response :unprocessable_entity
    assert_includes response.parsed_body.fetch("error"), Lesson::REQUIRED_TEACHING_CONTENT_MESSAGE
    assert_equal 4, @lesson.content_blocks.count
    assert_not @video.reload.optional_extra?

    put_editor(@admin, payload(blocks: [ keep ], removed_block_ids: removed).merge(required: false))
    assert_response :success
    assert_not @lesson.reload.required?
    assert @video.reload.optional_extra?
    assert_empty @lesson.completion_block_ids
  end

  test "deleting the last required reading through the block API rolls back" do
    lesson = @module.all_lessons.create!(title: "Extra and reading", release_day: 0)
    lesson.content_blocks.create!(block_type: :video, position: 0, metadata: { optional_extra: true })
    reading = lesson.content_blocks.create!(block_type: :text, position: 1, body: "Required reading.")

    as_user(@admin) { delete "/api/v1/content_blocks/#{reading.id}", headers: auth_headers, as: :json }

    assert_response :unprocessable_entity
    assert_equal Lesson::REQUIRED_TEACHING_CONTENT_MESSAGE, response.parsed_body.fetch("error")
    assert ContentBlock.exists?(reading.id)
  end

  test "saves the layout, resolves a new video marker, and round-trips an optional extra" do
    blocks = payload[:blocks]
    blocks.find { |block| block[:id] == @text.id }[:body] = %(<div data-lesson-video="draft-new-video"></div>)
    blocks << { client_id: "new-video", block_type: "video", title: "Follow-up", video_url: "https://example.invalid/follow-up",
      metadata: { optional_extra: true } }

    put_editor(@admin, payload(video_layout: "steps", blocks: blocks))
    assert_response :success
    assert_equal "steps", response.parsed_body.dig("lesson", "video_layout")
    video = @lesson.content_blocks.find_by!(title: "Follow-up")
    assert_equal %(<div data-lesson-video="#{video.id}"></div>), @text.reload.body
    assert video.optional_extra?
    assert_not_includes @lesson.reload.completion_block_ids, video.id
  end

  test "version authoring persists the original duration without changing learner work" do
    key = "content_videos/11111111-1111-4111-8111-111111111111/original.mp4"
    other = "content_videos/22222222-2222-4222-8222-222222222222/alternate.mp4"
    @video.update!(video_url: nil, s3_video_key: key, s3_video_duration_seconds: nil)
    progress = Progress.create!(user: @student, enrollment: @enrollment, content_block: @video,
      status: :in_progress, video_total_watched: 10, video_last_position: 10)
    before = progress.attributes
    blocks = payload[:blocks]
    blocks.find { |block| block[:id] == @video.id }[:metadata] = {
      video_versions_duration_seconds: 300,
      video_versions: [ { id: "studio", label: "Studio", s3_video_key: key }, { id: "desktop", label: "Real desktop", s3_video_key: other } ]
    }
    video = blocks.find { |block| block[:id] == @video.id }
    video[:video_segments] = [ { label: "Shared timeline", start_seconds: 200, end_seconds: 301 } ]
    put_editor(@admin, payload(blocks: blocks))
    assert_response :unprocessable_entity
    assert_nil @video.reload.s3_video_duration_seconds
    assert_empty @video.video_versions

    video[:video_segments].first[:end_seconds] = 300
    put_editor(@admin, payload(blocks: blocks))
    assert_response :success
    assert_equal 300, @video.reload.s3_video_duration_seconds
    assert_equal "studio", @video.video_versions.first["id"]
    assert_equal before, progress.reload.attributes
  end

  test "saves study_helper_setting on exercise and code_challenge blocks, audits changes, omits on checkpoints and student views, and refuses invalid values" do
    School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    challenge = @lesson.content_blocks.create!(block_type: :code_challenge, position: 4, title: "Bonus challenge")
    SchoolAuditEvent.delete_all

    get_editor(@admin)
    assert_response :success
    returned = response.parsed_body.dig("lesson", "content_blocks").index_by { |item| item["id"] }
    assert_equal "not_set", returned.fetch(@exercise.id)["study_helper_setting"]
    assert_equal "not_set", returned.fetch(challenge.id)["study_helper_setting"]
    refute returned.fetch(@checkpoint.id).key?("study_helper_setting")
    refute returned.fetch(@text.id).key?("study_helper_setting")
    refute returned.fetch(@video.id).key?("study_helper_setting")

    body = payload
    body[:blocks].find { |block| block[:id] == @exercise.id }[:study_helper_setting] = "hints_on"
    body[:blocks].find { |block| block[:id] == challenge.id }[:study_helper_setting] = "no_ai_help"
    put_editor(@admin, body)
    assert_response :success

    assert_equal "hints_on", @exercise.reload.study_helper_setting
    assert_equal "no_ai_help", challenge.reload.study_helper_setting
    events = SchoolAuditEvent.where(action: "study_helper.block_setting_changed").order(:id).to_a
    assert_equal [ @exercise.id, challenge.id ], events.map(&:subject_id)
    assert_equal [ @admin.id, @admin.id ], events.map(&:actor_id)
    assert_equal [
      { "study_helper_setting" => %w[not_set hints_on] },
      { "study_helper_setting" => %w[not_set no_ai_help] }
    ], events.map(&:changeset)

    # Checkpoints reject nonzero study_helper_setting and invalid values return 422
    bad_checkpoint = payload
    bad_checkpoint[:blocks].find { |block| block[:id] == @checkpoint.id }[:study_helper_setting] = "hints_on"
    put_editor(@admin, bad_checkpoint)
    assert_response :unprocessable_entity
    assert_equal "not_set", @checkpoint.reload.study_helper_setting

    bad_value = payload
    bad_value[:blocks].find { |block| block[:id] == @exercise.id }[:study_helper_setting] = "enabled"
    put_editor(@admin, bad_value)
    assert_response :unprocessable_entity
    assert_equal "hints_on", @exercise.reload.study_helper_setting

    # ContentBlocksController PATCH also updates and audits
    as_user(@admin) do
      patch "/api/v1/content_blocks/#{@exercise.id}", params: { study_helper_setting: "no_ai_help" }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert_equal "no_ai_help", response.parsed_body.dig("content_block", "study_helper_setting")
    assert_equal({ "study_helper_setting" => %w[hints_on no_ai_help] },
      SchoolAuditEvent.where(action: "study_helper.block_setting_changed", subject_id: @exercise.id).order(:id).last.changeset)

    # Legacy mobile editor PATCH /api/v1/lessons/:id/editor also updates and audits
    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6),
          title: @lesson.title,
          exercise: { id: @exercise.id, study_helper_setting: "hints_on" }
        }
      }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert_equal "hints_on", @exercise.reload.study_helper_setting
    assert_equal({ "study_helper_setting" => %w[no_ai_help hints_on] },
      SchoolAuditEvent.where(action: "study_helper.block_setting_changed", subject_id: @exercise.id).order(:id).last.changeset)

    # Student lesson payload never exposes study_helper_setting
    ModuleAssignment.create!(enrollment: @enrollment, curriculum_module: @module, unlocked: true)
    as_user(@student) { get "/api/v1/lessons/#{@lesson.id}", headers: auth_headers }
    assert_response :success
    student_blocks = response.parsed_body.dig("lesson", "content_blocks")
    assert student_blocks.none? { |item| item.key?("study_helper_setting") }
  end

  test "legacy edits keep a disabled empty Python runner while saving the title" do
    @exercise.update!(filename: "tickets.py", submission_type: :manual_complete,
      submission_config: { runner: { enabled: false, language: "python" } })

    save_disabled_runner_from_mobile

    assert_response :success
    assert_equal "Revised title", @lesson.reload.title
    assert_equal "Revised instructions", @exercise.reload.body
    assert_equal python_file_runner({ "enabled" => false, "language" => "python" }, "tickets.py"), @exercise.runner_config
  end

  test "legacy edits also preserve Python when stored optional runner fields are explicitly empty" do
    # Bypass normalization to exercise explicit empty values in stored JSON.
    @exercise.update_columns(filename: "tickets.py", submission_config: {
      runner: { enabled: false, language: "python", starter_code: "", checks: [] }
    })

    save_disabled_runner_from_mobile

    assert_response :success
    assert_equal "Revised title", @lesson.reload.title
    assert_equal python_file_runner({ "enabled" => false, "language" => "python" }, "tickets.py"), @exercise.reload.runner_config
  end

  test "legacy edits return 422 and roll back when a disabled Python runner has starter code or checks" do
    [ { starter_code: "print(1)" }, { checks: [ { id: "clean", name: "Runs", code: "assert error is None" } ] } ].each do |content|
      runner = { enabled: false, language: "python" }.merge(content)
      @exercise.update!(filename: "tickets.py", submission_config: { runner: runner })
      original_title = @lesson.title
      original_body = @exercise.body

      save_disabled_runner_from_mobile

      assert_response :unprocessable_entity
      assert_match(/web lesson editor/, response.body)
      assert_equal original_title, @lesson.reload.title
      assert_equal original_body, @exercise.reload.body
      assert_equal python_file_runner(runner.deep_stringify_keys, "tickets.py"), @exercise.runner_config
    end
  end

  test "an old mobile save cannot replace Python, but a confirmed web edit can" do
    @exercise.update!(submission_config: { runner: { enabled: true, language: "python" } })
    replacement = { runner: { enabled: true, language: "ruby" } }
    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: @lesson.title,
                  exercise: { id: @exercise.id, submission_config: replacement } }
      }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
    assert_match(/web lesson editor/, response.body)
    assert_equal "python", @exercise.reload.runner_config["language"]

    body = payload
    body[:blocks].find { |block| block[:id] == @exercise.id }[:submission_config] = replacement.merge(confirm_python_change_to: "ruby")
    put_editor(@admin, body)
    assert_response :success
    assert_equal replacement.deep_stringify_keys, @exercise.reload.submission_config
  end

  test "saves runner starter code and checks, and refuses a malformed runner with 422" do
    runner = { enabled: true, language: "javascript", starter_code: "function ticketPrice(age) {}",
               checks: [ { id: "kids", name: "Kids pay 5", code: "assertEqual(5, ticketPrice(8))" } ] }
    body = payload
    body[:blocks].find { |block| block[:id] == @exercise.id }[:submission_config] = { runner: runner, note: "kept" }
    put_editor(@admin, body)
    assert_response :success
    assert_equal runner.deep_stringify_keys, @exercise.reload.submission_config["runner"]
    assert_equal "kept", @exercise.submission_config["note"]

    body = payload
    body[:blocks].find { |block| block[:id] == @exercise.id }[:submission_config] = { runner: runner.merge(checks: runner[:checks] * 2) }
    put_editor(@admin, body)
    assert_response :unprocessable_entity
    assert_match(/runner check ids must be unique/, response.body)
    assert_equal 1, @exercise.reload.submission_config.dig("runner", "checks").length
  end

  test "section validation rolls back a bulk save and allows an exact duration boundary" do
    key = "content_videos/11111111-1111-4111-8111-111111111111/original.mp4"
    @video.update!(s3_video_key: key, s3_video_duration_seconds: 120, metadata: { "archive_role" => "keep" })
    before_version = @lesson.reload.updated_at
    before_text = @text.body
    invalid_ranges = [
      nil, "bad", [ "bad" ],
      *[ "", -1, 1.5, "1_0", "bad", 119 ].map { |start| [ { label: "Practice", start_seconds: start, end_seconds: 119 } ] },
      [ { label: "Practice", start_seconds: 10, end_seconds: 121 } ]
    ]
    invalid_ranges.each do |sections|
      body = payload(title: "Do not save this")
      body[:blocks].find { |block| block[:id] == @text.id }[:body] = "Do not update"
      body[:blocks].find { |block| block[:id] == @video.id }[:video_segments] = sections
      put_editor(@admin, body)
      assert_response :unprocessable_entity, "Unexpected response for #{sections.inspect}"
      assert_match(/Recording section/, response.parsed_body.fetch("error"))
      assert_equal({ "archive_role" => "keep" }, @video.reload.metadata)
      assert_equal before_version, @lesson.reload.updated_at
      assert_equal before_text, @text.reload.body
    end

    body = payload
    body[:blocks].find { |block| block[:id] == @video.id }[:video_segments] = [ { label: "Practice", start_seconds: 10, end_seconds: 120, required: false } ]
    put_editor(@admin, body)
    assert_response :success
    assert_equal [ { "label" => "Practice", "start_seconds" => 10, "end_seconds" => 120, "required" => false } ], @video.reload.metadata["video_segments"]
    assert_equal "keep", @video.metadata["archive_role"]
  end

  test "sections on a replacement do not use the old hosted duration" do
    old_key = "content_videos/11111111-1111-4111-8111-111111111111/original.mp4"
    next_key = "content_videos/22222222-2222-4222-8222-222222222222/replacement.mp4"
    @video.update!(s3_video_key: old_key, s3_video_duration_seconds: 60)

    body = payload
    body[:blocks].find { |block| block[:id] == @video.id }.merge!(
      s3_video_key: next_key, s3_video_size: 20, s3_video_content_type: "video/mp4",
      video_segments: [ { label: "New range", start_seconds: 30, end_seconds: 90 } ]
    )
    put_editor(@admin, body)
    assert_response :success
    assert_nil @video.reload.s3_video_duration_seconds
    assert_equal next_key, @video.s3_video_key
    assert_equal 90, @video.metadata.fetch("video_segments").first.fetch("end_seconds")
  end

  test "existing invalid sections survive unrelated edits and can be repaired" do
    raw_sections = [ { "label" => "Needs repair", "start_seconds" => "?", "end_seconds" => 90 } ]
    @video.update!(metadata: { "archive_role" => "keep", "video_segments" => raw_sections })
    put_editor(@admin, payload(title: "New title"))
    assert_response :success
    assert_equal raw_sections, @video.reload.metadata["video_segments"]

    body = payload
    body[:blocks].find { |block| block[:id] == @video.id }[:video_segments] = [ { label: "Repaired", start_seconds: 10, end_seconds: 90 } ]
    put_editor(@admin, body)
    assert_response :success
    assert_equal 10, @video.reload.metadata.fetch("video_segments").first.fetch("start_seconds")
  end

  test "sections in new block metadata go through the same validation" do
    body = payload
    sections = [ { label: "Practice", start_seconds: -10, end_seconds: 60 } ]
    body[:blocks] << { client_id: "new", block_type: "recording", video_url: "https://example.invalid/new",
      metadata: { video_segments: sections, archive_role: "keep" } }
    assert_no_difference -> { @lesson.content_blocks.count } do
      put_editor(@admin, body)
      assert_response :unprocessable_entity
    end

    sections.first[:start_seconds] = 10
    put_editor(@admin, body)
    assert_response :success
    created = @lesson.content_blocks.order(:position).last
    assert_equal "keep", created.metadata["archive_role"]
    assert_equal "staff_authored", created.metadata["video_segments_review_method"]
    assert_equal 10, created.metadata.fetch("video_segments").first.fetch("start_seconds")
  end

  test "editor preserves VideoSegmentSet save ordering for tied start_seconds" do
    starts = [ 1, 0 ] + Array.new(15, 1)
    sections = starts.each_with_index.map do |start_seconds, index|
      { label: "Section #{index}", start_seconds: start_seconds, end_seconds: start_seconds + 10, required: true }
    end
    expected = sections.map(&:stringify_keys).sort_by { |section| section["start_seconds"] }

    body = payload
    body[:blocks].find { |block| block[:id] == @video.id }[:video_segments] = sections
    put_editor(@admin, body)
    assert_response :success
    assert_equal expected, @video.reload.metadata["video_segments"]
  end

  test "admin reads every block in order with editor context" do
    get_editor(@admin)

    assert_response :success
    body = response.parsed_body
    assert_equal [ @text.id, @video.id, @exercise.id, @checkpoint.id ], body.dig("lesson", "content_blocks").map { |block| block["id"] }
    assert_equal "Synthetic Web Lab", body.dig("context", "curriculum", "name")
    assert_equal "JavaScript basics", body.dig("context", "module", "name")
    assert_includes body.dig("context", "module", "release_days").map { |day| [ day["week"], day["day_name"] ] }, [ 1, "Monday" ]
    assert_equal [ "Cohort 3" ], body.dig("context", "used_in").map { |cohort| cohort["name"] }
    assert_equal 4, body["block_activity"].length
  end

  # L-3.2: "Used in" and its counts cover only cohorts the viewer can see. Instructors see the
  # cohorts they teach and the rest as a number, never by name or in a count.
  test "an instructor's editor context lists only the cohorts they teach" do
    other = Cohort.create!(curriculum: @curriculum, name: "Cohort Coral", start_date: Date.current, status: :active)
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    stranger = user(:student, "stranger")
    stranger_enrollment = Enrollment.create!(user: stranger, cohort: other, status: :active)
    Submission.create!(user: stranger, enrollment: stranger_enrollment, content_block: @exercise, submission_type: :text_submission, text: "Synthetic")
    first = Submission.create!(user: @student, enrollment: @enrollment, content_block: @exercise, submission_type: :text_submission, text: "Synthetic", grade: "R", graded_at: Time.current)
    Submission.create!(user: @student, enrollment: @enrollment, content_block: @exercise, submission_type: :text_submission, text: "Synthetic again", created_at: first.created_at + 1.minute)
    HelpRequest.create!(student: stranger, cohort: other, category: :concept, context_type: :lesson, context_id: @lesson.id, status: :open,
      context_label: "Make decisions", context_path: "/lessons/#{@lesson.id}", message: "Synthetic question")
    HelpRequest.create!(student: @student, cohort: @cohort, category: :concept, context_type: :exercise, context_id: @exercise.id, status: :open,
      context_label: "Ticket prices", context_path: "/lessons/#{@lesson.id}", message: "Synthetic question")

    get_editor(@instructor)
    assert_response :success
    context = response.parsed_body["context"]
    assert_equal [ "Cohort 3" ], context["used_in"].map { |cohort| cohort["name"] }
    assert_equal 1, context["other_cohorts_count"]
    assert_equal [ 2, 1, 1 ], context.values_at("submissions_count", "waiting_count", "open_help_count"),
      "Cohort 3's two attempts, its one latest attempt waiting, and its question on the exercise; nothing from Cohort Coral"
    refute_includes response.body, "Cohort Coral"

    get_editor(@admin)
    context = response.parsed_body["context"]
    assert_equal [ "Cohort 3", "Cohort Coral" ], context["used_in"].map { |cohort| cohort["name"] }
    assert_equal [ 0, 3, 2, 2 ], context.values_at("other_cohorts_count", "submissions_count", "waiting_count", "open_help_count")
  end

  test "students can't open the block editor; instructors without editing access open it read only" do
    get_editor(@student)
    assert_response :forbidden
    put_editor(@student, payload)
    assert_response :forbidden

    get_editor(@instructor)
    assert_response :success
    assert_equal false, response.parsed_body.dig("access", "can_edit")
    put_editor(@instructor, payload)
    assert_response :forbidden
    assert_equal "Make decisions", @lesson.reload.title
  end

  test "saves every block type, reorders in place and keeps block identity" do
    Progress.create!(user: @student, enrollment: @enrollment, content_block: @exercise, status: :completed)
    blocks = payload[:blocks].reverse
    blocks << { client_id: "new-code", block_type: "code_challenge", title: "Stretch", body: "Handle seniors.", submission_type: "manual_complete" }
    blocks << { client_id: "new-recording", block_type: "recording", title: "Class recording", video_url: "https://example.invalid/class" }

    put_editor(@admin, payload(title: "Make decisions with JavaScript", blocks: blocks))

    assert_response :success
    ids = response.parsed_body.dig("lesson", "content_blocks").map { |block| block["id"] }
    assert_equal [ @checkpoint.id, @exercise.id, @video.id, @text.id ], ids.first(4)
    assert_equal %w[checkpoint exercise video text code_challenge recording], @lesson.reload.content_blocks.map(&:block_type)
    assert_equal (0..5).to_a, @lesson.content_blocks.map(&:position)
    assert_equal "Make decisions with JavaScript", @lesson.title
    assert_equal 1, @exercise.progresses.count, "reordering keeps the same row, so progress stays attached"
  end

  test "duplicated blocks copy content, metadata and the retrieval check as new rows" do
    duplicate = block_payload(@checkpoint).except(:id).merge(client_id: "copy-1", metadata: { "language" => "javascript" })
    put_editor(@admin, payload(blocks: payload[:blocks] + [ duplicate ]))

    assert_response :success
    copy = @lesson.reload.content_blocks.last
    refute_equal @checkpoint.id, copy.id
    assert_equal "What does else run?", copy.knowledge_check.prompt
    refute_equal @check.id, copy.knowledge_check.id
    assert_equal "javascript", copy.metadata["language"]
  end

  test "objective alignments can point at blocks created in the same save" do
    objective = LearningObjective.create!(curriculum: @curriculum, code: "JS.1", title: "Choose a path", success_criteria: "I can pick a branch.")
    blocks = payload[:blocks] + [ { client_id: "new-text", block_type: "text", body: "More" } ]
    put_editor(@admin, payload(blocks: blocks, alignments: [ { learning_objective_id: objective.id, block_client_id: "new-text" } ]))

    assert_response :success
    assert_equal @lesson.reload.content_blocks.last.id, @lesson.objective_alignments.first.content_block_id
  end

  test "a failing block rolls back the whole save" do
    blocks = payload[:blocks]
    blocks[0] = blocks[0].merge(title: "Changed first")
    blocks[3] = blocks[3].merge(knowledge_check: { prompt: "", options: [ "only one" ], correct_option: 0, explanation: "" })

    put_editor(@admin, payload(title: "Should not save", blocks: blocks.reverse))

    assert_response :unprocessable_entity
    assert_equal "Make decisions", @lesson.reload.title
    assert_equal "Why decisions matter", @text.reload.title
    assert_equal [ @text.id, @video.id, @exercise.id, @checkpoint.id ], @lesson.content_blocks.map(&:id)
  end

  test "every existing block must be listed or explicitly removed" do
    put_editor(@admin, payload(blocks: payload[:blocks].first(3)))

    assert_response :unprocessable_entity
    assert_equal "blocks_mismatch", response.parsed_body["code"]
    assert_equal 4, @lesson.reload.content_blocks.count
  end

  test "removes blocks without learner work" do
    put_editor(@admin, payload(blocks: payload[:blocks].first(3), removed_block_ids: [ @checkpoint.id ]))

    assert_response :success
    assert_not ContentBlock.exists?(@checkpoint.id)
  end

  test "never deletes a block that holds learner work" do
    submission = Submission.create!(user: @student, enrollment: @enrollment, content_block: @exercise, text: "function ticketPrice() {}")
    Progress.create!(user: @student, enrollment: @enrollment, content_block: @video, status: :in_progress, video_total_watched: 40)
    KnowledgeCheckAttempt.create!(user: @student, enrollment: @enrollment, knowledge_check: @check, selected_option: 0, correct: true)

    [ @exercise, @video, @checkpoint ].each do |block|
      put_editor(@admin, payload(blocks: payload[:blocks].reject { |item| item[:id] == block.id }, removed_block_ids: [ block.id ]))

      assert_response :unprocessable_entity
      assert_equal "learner_data", response.parsed_body["code"]
      assert ContentBlock.exists?(block.id)
    end
    assert Submission.exists?(submission.id)

    get_editor(@admin)
    activity = response.parsed_body["block_activity"].index_by { |row| row["content_block_id"] }
    assert_equal 1, activity[@exercise.id]["submissions"]
    assert_equal 1, activity[@video.id]["watched"]
    assert_equal 1, activity[@checkpoint.id]["check_attempts"]
  end

  test "a block with learner work keeps its type and its retrieval check" do
    Submission.create!(user: @student, enrollment: @enrollment, content_block: @exercise, text: "answer")
    KnowledgeCheckAttempt.create!(user: @student, enrollment: @enrollment, knowledge_check: @check, selected_option: 1, correct: false)

    blocks = payload[:blocks]
    blocks[2] = blocks[2].merge(block_type: "text")
    put_editor(@admin, payload(blocks: blocks))
    assert_response :unprocessable_entity
    assert_equal "learner_data", response.parsed_body["code"]
    assert @exercise.reload.exercise?

    blocks = payload[:blocks]
    blocks[3] = blocks[3].merge(knowledge_check: nil)
    put_editor(@admin, payload(blocks: blocks))
    assert_response :unprocessable_entity
    assert KnowledgeCheck.exists?(@check.id)
  end

  test "lesson and module deletes refuse blocks with learner work" do
    Submission.create!(user: @student, enrollment: @enrollment, content_block: @exercise, text: "answer")

    assert_raises(ActiveRecord::RecordNotDestroyed) { Lesson.find(@lesson.id).destroy! }
    assert_raises(ActiveRecord::RecordNotDestroyed) { CurriculumModule.find(@module.id).destroy! }
    assert Lesson.exists?(@lesson.id)
    assert ContentBlock.exists?(@exercise.id)
    assert_equal 1, @exercise.submissions.count

    untouched = Progress.create!(user: @student, enrollment: @enrollment, content_block: @text, status: :not_started)
    ContentBlock.find(@text.id).destroy!
    assert_not Progress.exists?(untouched.id), "a progress row with no work can go with its block"
  end

  test "replacing a hosted video with watch time needs an explicit confirmation" do
    @video.update!(video_url: nil, s3_video_key: "content_videos/11111111-1111-4111-8111-111111111111/old.mp4", s3_video_content_type: "video/mp4", s3_video_size: 10)
    progress = Progress.create!(user: @student, enrollment: @enrollment, content_block: @video, status: :completed, video_total_watched: 300, video_duration: 300)
    blocks = payload[:blocks]
    blocks[1] = blocks[1].merge(s3_video_key: "content_videos/22222222-2222-4222-8222-222222222222/new.mp4", s3_video_content_type: "video/mp4", s3_video_size: 20)

    put_editor(@admin, payload(blocks: blocks))
    assert_response :unprocessable_entity
    assert_equal "confirm_watch_reset", response.parsed_body["code"]
    assert_equal [ @video.id ], response.parsed_body["block_ids"]
    assert_equal 300, progress.reload.video_total_watched

    put_editor(@admin, payload(blocks: blocks, confirm_watch_reset_block_ids: [ @video.id ]))
    assert_response :success
    assert_equal "content_videos/22222222-2222-4222-8222-222222222222/new.mp4", @video.reload.s3_video_key
    assert_equal 0, progress.reload.video_total_watched
    assert progress.not_started?, "old completion doesn't carry over to the new video"
    assert Progress.exists?(progress.id), "the reset keeps the progress row"
  end

  test "changing a watched video's link needs the same confirmation" do
    progress = Progress.create!(user: @student, enrollment: @enrollment, content_block: @video, status: :in_progress, video_total_watched: 90, video_last_position: 90)
    blocks = payload[:blocks]
    blocks[1] = blocks[1].merge(video_url: "https://www.youtube.com/watch?v=replacement")

    put_editor(@admin, payload(blocks: blocks))
    assert_response :unprocessable_entity
    assert_equal [ @video.id ], response.parsed_body["block_ids"]
    assert_equal "https://example.invalid/walkthrough", @video.reload.video_url

    blocks[1] = blocks[1].merge(video_url: "  https://example.invalid/walkthrough ")
    put_editor(@admin, payload(blocks: blocks))
    assert_response :success, "the same link with stray spaces is not a replacement"

    blocks[1] = blocks[1].merge(video_url: "https://www.youtube.com/watch?v=replacement")
    put_editor(@admin, payload(blocks: blocks, confirm_watch_reset_block_ids: [ @video.id ]))
    assert_response :success
    assert_equal 0, progress.reload.video_total_watched
  end

  test "a second admin saving from a stale version gets a conflict and changes nothing" do
    base = @lesson.updated_at.iso8601(6)
    put_editor(@admin, payload(title: "First admin", base: base))
    assert_response :success

    put_editor(@other_admin, payload(title: "Second admin", base: base))
    assert_response :conflict
    assert_equal "stale_editor", response.parsed_body["code"]
    assert_match(/Someone else saved this lesson/, response.parsed_body["error"])
    assert_equal "First admin", @lesson.reload.title
  end

  test "a missing version is treated as stale" do
    put_editor(@admin, payload.merge(base_updated_at: nil))
    assert_response :conflict
  end

  test "limits a lesson to twenty blocks" do
    extra = (1..17).map { |index| { client_id: "extra-#{index}", block_type: "text", body: "Extra #{index}" } }
    put_editor(@admin, payload(blocks: payload[:blocks] + extra))
    assert_response :unprocessable_entity
    assert_match(/between 1 and 20 blocks/, response.parsed_body["error"])
    assert_equal 4, @lesson.reload.content_blocks.count
  end

  test "schedule changes must match the module's days" do
    put_editor(@admin, payload(release_day: 5))
    assert_response :unprocessable_entity

    put_editor(@admin, payload(release_day: 8))
    assert_response :success
    assert_equal 8, @lesson.reload.release_day
  end

  test "blocks from another lesson can't be saved into this one" do
    other = Lesson.create!(curriculum_module: @module, title: "Other", position: 1, release_day: 0)
    foreign = other.content_blocks.create!(block_type: :text, position: 0, body: "Not yours")
    put_editor(@admin, payload(blocks: payload[:blocks] + [ { id: foreign.id, block_type: "text", body: "Taken" } ]))

    assert_response :not_found
    assert_equal "Not yours", foreign.reload.body
  end

  test "the mobile editor endpoint keeps its payload" do
    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: { editor: { base_updated_at: @lesson.updated_at.iso8601(6), title: "From mobile",
                                                                          exercise: { id: @exercise.id, body: "Mobile body" } } }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert_equal "Mobile body", @exercise.reload.body
  end

  test "a block with learner work keeps its type on every update path" do
    Submission.create!(user: @student, enrollment: @enrollment, content_block: @exercise, text: "answer")
    Progress.create!(user: @student, enrollment: @enrollment, content_block: @video, status: :in_progress, video_total_watched: 40)

    as_user(@admin) { patch "/api/v1/content_blocks/#{@exercise.id}", params: { block_type: "text" }, headers: auth_headers, as: :json }
    assert_response :unprocessable_entity
    assert_match(/learner work \(1 submission\)/, response.parsed_body["errors"].join)
    assert @exercise.reload.exercise?

    as_user(@admin) { patch "/api/v1/content_blocks/#{@video.id}", params: { block_type: "recording" }, headers: auth_headers, as: :json }
    assert_response :unprocessable_entity
    assert @video.reload.video?

    blocks = payload[:blocks]
    blocks[2] = blocks[2].merge(block_type: "text")
    put_editor(@admin, payload(blocks: blocks))
    assert_response :unprocessable_entity
    assert @exercise.reload.exercise?

    model_block = ContentBlock.find(@exercise.id)
    assert_not model_block.update(block_type: :text), "the model refuses the change for any caller"
    assert_includes model_block.errors[:block_type].join, "learner work"

    as_user(@admin) { patch "/api/v1/content_blocks/#{@text.id}", params: { block_type: "checkpoint" }, headers: auth_headers, as: :json }
    assert_response :success, "a block without learner work can still change type"
    assert @text.reload.checkpoint?
  end

  test "legacy and mobile paths refuse to replace a watched video unless confirmed" do
    old_key = "content_videos/11111111-1111-4111-8111-111111111111/old.mp4"
    @video.update!(video_url: nil, s3_video_key: old_key, s3_video_content_type: "video/mp4", s3_video_size: 10, s3_video_duration_seconds: 400)
    progress = Progress.create!(user: @student, enrollment: @enrollment, content_block: @video, status: :completed, completed_at: Time.current,
                                video_total_watched: 380, video_last_position: 380, video_duration: 400)
    watched = -> { progress.update_columns(status: Progress.statuses[:completed], completed_at: Time.current, video_total_watched: 380, video_last_position: 380, video_duration: 400) }

    [ :content_block, :editor ].each do |endpoint|
      # Removing the hosted upload, swapping it, or swapping it for a link all
      # change what students play.
      [ { s3_video_key: nil }, { s3_video_key: "content_videos/#{SecureRandom.uuid}/new.mp4" }, { s3_video_key: nil, video_url: "https://www.youtube.com/watch?v=abc123" } ].each do |change|
        @video.update_columns(s3_video_key: old_key, video_url: nil)
        replace_video(endpoint, change)
        assert_response :unprocessable_entity, "#{endpoint} #{change}"
        assert_equal [ ContentBlock::WATCH_RESET_REQUIRED_MESSAGE ], response.parsed_body["errors"]
        assert_equal old_key, @video.reload.s3_video_key, "#{endpoint} keeps the old video"
        assert progress.reload.completed?, "#{endpoint} keeps the student's completion"
        assert_equal 380, progress.video_total_watched
      end

      @video.update_columns(s3_video_key: old_key, video_url: nil)
      new_key = "content_videos/#{SecureRandom.uuid}/confirmed.mp4"
      replace_video(endpoint, { s3_video_key: new_key }, confirm: true)
      assert_response :success
      assert_equal new_key, @video.reload.s3_video_key
      assert_nil @video.s3_video_duration_seconds
      progress.reload
      assert_equal [ 0, 0, nil ], [ progress.video_total_watched, progress.video_last_position, progress.completed_at ], "#{endpoint} with confirm_watch_reset resets watch progress"
      assert progress.not_started?
      assert Progress.exists?(progress.id), "the reset keeps the progress row"
      watched.call
    end
  end

  test "a confirmed replacement can't be completed by the old watch credit" do
    @video.update!(video_url: nil, s3_video_key: "content_videos/#{SecureRandom.uuid}/old.mp4", s3_video_content_type: "video/mp4", s3_video_size: 10, s3_video_duration_seconds: 400)
    progress = Progress.create!(user: @student, enrollment: @enrollment, content_block: @video, status: :in_progress, video_total_watched: 300, video_duration: 400)

    replace_video(:content_block, { s3_video_key: "content_videos/#{SecureRandom.uuid}/new.mp4" })
    assert_response :unprocessable_entity
    replace_video(:content_block, { s3_video_key: "content_videos/#{SecureRandom.uuid}/new.mp4" }, confirm: true)
    assert_response :success

    as_user(@student) do
      patch "/api/v1/content_blocks/#{@video.id}/video_progress", params: { cohort_id: @cohort.id, duration_seconds: 300, last_position_seconds: 0, total_watched_seconds: 0 },
                                                                    headers: auth_headers, as: :json
    end
    assert_response :success
    assert_not progress.reload.completed?, "zero seconds on the new video doesn't complete it"
    assert_equal 0, progress.video_total_watched
  end

  test "legacy and mobile paths replace a video nobody has watched without asking" do
    old_key = "content_videos/11111111-1111-4111-8111-111111111111/old.mp4"
    untouched = Progress.create!(user: @student, enrollment: @enrollment, content_block: @video, status: :not_started)

    [ :content_block, :editor ].each do |endpoint|
      @video.update_columns(s3_video_key: old_key, video_url: nil)
      new_key = "content_videos/#{SecureRandom.uuid}/new.mp4"
      replace_video(endpoint, { s3_video_key: new_key })
      assert_response :success, response.body
      assert_equal new_key, @video.reload.s3_video_key
    end
    assert untouched.reload.not_started?

    as_user(@admin) { patch "/api/v1/content_blocks/#{@video.id}", params: { title: "Renamed walkthrough" }, headers: auth_headers, as: :json }
    assert_response :success, "edits that keep the same video never ask"
  end

  test "every save path checks a new video in storage before locking the lesson or any block" do
    events = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      events << :row_lock if payload[:sql].match?(/FROM "(content_blocks|lessons)"[^;]*\bFOR (NO KEY UPDATE|UPDATE|KEY SHARE|SHARE)\b/)
    end
    originals = %i[configured? object_exists? delete_object].index_with { |name| S3Service.method(name) }
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:object_exists?) { |_key| events << :s3_head; true }
    S3Service.define_singleton_method(:delete_object) { |_key| true }
    new_key = -> { "content_videos/#{SecureRandom.uuid}/clip.mp4" }
    media = ->(key) { { s3_video_key: key, s3_video_content_type: "video/mp4", s3_video_size: 20 } }

    saves = {
      "block editor" => -> {
        blocks = payload[:blocks]
        blocks[1] = blocks[1].merge(media.call(new_key.call))
        put_editor(@admin, payload(blocks: blocks))
      },
      "legacy PATCH" => -> { as_user(@admin) { patch "/api/v1/content_blocks/#{@video.id}", params: media.call(new_key.call), headers: auth_headers, as: :json } },
      "legacy POST" => -> { as_user(@admin) { post "/api/v1/lessons/#{@lesson.id}/content_blocks", params: media.call(new_key.call).merge(block_type: "video", position: 9), headers: auth_headers, as: :json } },
      "mobile editor" => -> { replace_video(:editor, { s3_video_key: new_key.call }) }
    }
    saves.each do |label, save|
      events.clear
      save.call
      assert_includes [ 200, 201 ], response.status, "#{label}: #{response.body}"
      assert_equal 1, events.count(:s3_head), "#{label} asks storage once"
      assert_operator events.index(:row_lock), :>, events.index(:s3_head), "#{label} locks rows only after storage answers"
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    originals&.each { |name, method| S3Service.define_singleton_method(name, method) }
  end

  test "every legacy block write advances the lesson version so an older block editor save conflicts" do
    objective = LearningObjective.create!(curriculum: @curriculum, code: "JS.9", title: "Branch", success_criteria: "I can branch.")
    writes = {
      "PATCH content block" => -> { patch "/api/v1/content_blocks/#{@text.id}", params: { body: "Legacy body" }, headers: auth_headers, as: :json },
      "POST content block" => -> { post "/api/v1/lessons/#{@lesson.id}/content_blocks", params: { block_type: "text", position: 9, body: "Legacy" }, headers: auth_headers, as: :json },
      "DELETE content block" => -> { delete "/api/v1/content_blocks/#{@lesson.content_blocks.reload.last.id}", headers: auth_headers },
      "PUT objective alignments" => -> { put "/api/v1/lessons/#{@lesson.id}/objective_alignments", params: { alignments: [ { learning_objective_id: objective.id } ] }, headers: auth_headers, as: :json },
      "PATCH mobile editor" => -> { patch "/api/v1/lessons/#{@lesson.id}/editor", params: { editor: { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: @lesson.title, exercise: { id: @exercise.id, body: "Mobile" } } }, headers: auth_headers, as: :json }
    }

    writes.each do |label, write|
      opened = payload
      travel 1.second
      as_user(@admin) { instance_exec(&write) }
      assert_includes [ 200, 201, 204 ], response.status, "#{label}: #{response.body}"

      put_editor(@other_admin, opened.merge(title: "Overwrites #{label}"))
      assert_response :conflict, "#{label} must advance the version"
      assert_equal "stale_editor", response.parsed_body["code"]
      assert_equal "Make decisions", @lesson.reload.title
    end
    assert_equal "Legacy body", @text.reload.body
    assert_equal "Mobile", @exercise.reload.body
  end

  test "block editor preserves legacy requires_submission when an implicit sibling relies on it" do
    @lesson.update!(requires_submission: true)
    @exercise.update!(submission_type: :manual_complete)
    implicit_exercise = @lesson.content_blocks.create!(block_type: :exercise, position: 4, title: "Legacy essay", submission_type: nil)
    implicit_challenge = @lesson.content_blocks.create!(block_type: :code_challenge, position: 5, title: "Legacy code", submission_type: nil)
    assert_equal [ "manual_complete", "text_submission", "text_submission" ],
      [ @exercise, implicit_exercise, implicit_challenge ].map(&:effective_submission_type)

    blocks = payload[:blocks]
    blocks[0] = blocks[0].merge(body: "Updated reading prose.")
    blocks.unshift({ client_id: "practice-companion", block_type: "exercise", title: "Warmup", body: "Try it locally.", submission_type: "manual_complete" })
    put_editor(@admin, payload(title: "Updated title", blocks: blocks))

    assert_response :success
    assert @lesson.reload.requires_submission, "manual_complete primary must not strip legacy requires_submission"
    assert_equal "text_submission", implicit_exercise.reload.effective_submission_type
    assert_equal "text_submission", implicit_challenge.reload.effective_submission_type
    assert_equal "manual_complete", @exercise.reload.effective_submission_type

    # Once every exercise-like block carries an explicit submission type, saving recalculates the legacy flag.
    explicit_blocks = payload[:blocks].map do |block|
      [ implicit_exercise.id, implicit_challenge.id ].include?(block[:id]) ? block.merge(submission_type: "manual_complete") : block
    end
    put_editor(@admin, payload(blocks: explicit_blocks))
    assert_response :success
    assert_not @lesson.reload.requires_submission
  end

  test "block editor does not flip legacy requires_submission from false to true when an implicit sibling exists" do
    @lesson.update!(requires_submission: false)
    @exercise.update!(submission_type: :manual_complete)
    implicit_sibling = @lesson.content_blocks.create!(block_type: :exercise, position: 4, title: "Implicit practice", submission_type: nil)
    assert_equal "manual_complete", implicit_sibling.effective_submission_type

    blocks = payload[:blocks].map do |block|
      block[:id] == @exercise.id ? block.merge(submission_type: "repo_url_submission") : block
    end
    put_editor(@admin, payload(blocks: blocks))

    assert_response :success
    assert_not @lesson.reload.requires_submission, "changing primary to reviewed must not silently require submission on an implicit sibling"
    assert_equal "repo_url_submission", @exercise.reload.effective_submission_type
    assert_equal "manual_complete", implicit_sibling.reload.effective_submission_type
  end

  test "mobile editor and legacy block endpoints preserve an implicit sibling's legacy submission requirement" do
    @lesson.update!(requires_submission: true)
    @exercise.update!(submission_type: :manual_complete)
    implicit_sibling = @lesson.content_blocks.create!(block_type: :exercise, position: 4, title: "Legacy submission", submission_type: nil)
    assert_equal "text_submission", implicit_sibling.effective_submission_type

    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6),
          title: "Mobile edit",
          requires_submission: false,
          exercise: { id: @exercise.id, body: "Updated warmup", submission_type: "manual_complete" }
        }
      }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert @lesson.reload.requires_submission
    assert_equal "text_submission", implicit_sibling.reload.effective_submission_type

    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6),
          title: "Mobile title only",
          requires_submission: false
        }
      }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert @lesson.reload.requires_submission
    assert_equal "text_submission", implicit_sibling.reload.effective_submission_type

    as_user(@admin) do
      post "/api/v1/lessons/#{@lesson.id}/content_blocks",
        params: { block_type: "exercise", position: 5, title: "Practice", submission_type: "manual_complete" },
        headers: auth_headers, as: :json
      assert_response :created
      patch "/api/v1/content_blocks/#{@exercise.id}", params: { title: "Renamed warmup" }, headers: auth_headers, as: :json
      assert_response :success
    end
    assert @lesson.reload.requires_submission
    assert_equal "text_submission", implicit_sibling.reload.effective_submission_type
  end

  test "adding a new manual_complete exercise via /editor protects an existing implicit primary" do
    @lesson.update!(requires_submission: true)
    @exercise.update!(submission_type: nil)
    assert_equal "text_submission", @exercise.effective_submission_type

    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6),
          title: @lesson.title,
          requires_submission: false,
          exercise: {
            title: "Optional warmup",
            body: "Try this locally before starting the graded exercise.",
            submission_type: "manual_complete"
          }
        }
      }, headers: auth_headers, as: :json
    end

    assert_response :success
    assert @lesson.reload.requires_submission, "adding a new manual_complete exercise must not strip legacy requires_submission"
    assert_equal "text_submission", @exercise.reload.effective_submission_type
    added = @lesson.content_blocks.order(:id).last
    assert_not_equal @exercise.id, added.id
    assert_equal "manual_complete", added.submission_type
    assert_equal "manual_complete", added.effective_submission_type
  end

  test "flag-only requires_submission update via /editor returns 422 when an implicit sibling exists, while versioned lesson PATCH succeeds" do
    @lesson.update!(requires_submission: true)
    @exercise.update!(submission_type: :manual_complete)
    implicit_sibling = @lesson.content_blocks.create!(block_type: :exercise, position: 4, title: "Legacy submission", submission_type: nil)
    objective = LearningObjective.create!(curriculum: @curriculum, code: "JS.10", title: "Guard flag", success_criteria: "I can guard the legacy flag.")
    @lesson.objective_alignments.create!(learning_objective: objective, position: 0)
    version_before = @lesson.reload.updated_at

    # Bare flag-only request must not silently discard the requested change.
    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: {
          base_updated_at: version_before.iso8601(6),
          requires_submission: false
        }
      }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
    assert_match(/PATCH \/api\/v1\/lessons\/:id/, response.parsed_body.fetch("errors").join(" "))
    assert_match(/submission_type/, response.parsed_body.fetch("errors").join(" "))
    assert @lesson.reload.requires_submission
    assert_equal version_before, @lesson.updated_at
    assert_equal [ objective.id ], @lesson.objective_alignments.pluck(:learning_objective_id)
    assert_equal "text_submission", implicit_sibling.reload.effective_submission_type

    # Unchanged lesson/exercise/alignment fields with only requires_submission changed also returns 422.
    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: {
          base_updated_at: version_before.iso8601(6),
          title: @lesson.title,
          required: @lesson.required,
          requires_submission: false,
          exercise: { id: @exercise.id, body: @exercise.body, submission_type: "manual_complete" },
          alignments: [ { learning_objective_id: objective.id, content_block_id: nil } ]
        }
      }, headers: auth_headers, as: :json
    end
    assert_response :unprocessable_entity
    assert @lesson.reload.requires_submission
    assert_equal version_before, @lesson.updated_at

    # Explicit versioned lesson PATCH /api/v1/lessons/:id succeeds.
    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}", params: {
        base_updated_at: @lesson.reload.updated_at.iso8601(6),
        requires_submission: false
      }, headers: auth_headers, as: :json
    end
    assert_response :success
    assert_not @lesson.reload.requires_submission
    assert_equal "manual_complete", implicit_sibling.reload.effective_submission_type
  end

  private

  # A Python runner as saved in the one-file format (PythonRunnerFiles).
  def python_file_runner(runner, path)
    content = runner["starter_code"].to_s
    runner.merge("starter_code" => content, "entry_path" => path, "files" => [ { "path" => path, "content" => content } ])
  end

  def user(role, slug)
    User.create!(clerk_id: "clerk_block_editor_#{slug}", email: "#{slug}-block-editor@example.invalid", first_name: slug.titleize, last_name: "Tester", role: role)
  end

  def save_disabled_runner_from_mobile
    # Old mobile keeps the other settings and defaults an unknown language to Ruby.
    runner = @exercise.reload.runner_config.merge("enabled" => false, "language" => "ruby")
    as_user(@admin) do
      patch "/api/v1/lessons/#{@lesson.id}/editor", params: {
        editor: {
          base_updated_at: @lesson.reload.updated_at.iso8601(6), title: "Revised title",
          requires_submission: !@exercise.submission_type_manual_complete?,
          exercise: { id: @exercise.id, body: "Revised instructions", filename: @exercise.filename,
                      submission_type: @exercise.submission_type, submission_config: { runner: runner } }
        }
      }, headers: auth_headers, as: :json
    end
  end

  def block_payload(block)
    {
      id: block.id, block_type: block.block_type, title: block.title, body: block.body, filename: block.filename,
      video_url: block.video_url, submission_type: block.submission_type,
      knowledge_check: block.knowledge_check && {
        prompt: block.knowledge_check.prompt, options: block.knowledge_check.options,
        correct_option: block.knowledge_check.correct_option, explanation: block.knowledge_check.explanation
      }
    }
  end

  def payload(title: "Make decisions", blocks: nil, base: nil, **extra)
    {
      base_updated_at: base || @lesson.reload.updated_at.iso8601(6),
      title: title,
      required: true,
      blocks: blocks || @lesson.content_blocks.reload.map { |block| block_payload(block) }
    }.merge(extra)
  end

  def get_editor(person)
    as_user(person) { get "/api/v1/lessons/#{@lesson.id}/block_editor", headers: auth_headers }
  end

  def put_editor(person, body)
    as_user(person) { put "/api/v1/lessons/#{@lesson.id}/block_editor", params: { lesson: body }, headers: auth_headers, as: :json }
  end

  def replace_video(endpoint, change, confirm: false)
    key = change[:s3_video_key]
    media = change.merge(s3_video_content_type: key && "video/mp4", s3_video_size: key && 20)
    media[:confirm_watch_reset] = true if confirm
    as_user(@admin) do
      if endpoint == :content_block
        patch "/api/v1/content_blocks/#{@video.id}", params: media, headers: auth_headers, as: :json
      else
        patch "/api/v1/lessons/#{@lesson.id}/editor", params: { editor: { base_updated_at: @lesson.reload.updated_at.iso8601(6), title: @lesson.title, video: media.merge(id: @video.id) } },
                                                       headers: auth_headers, as: :json
      end
    end
  end

  def auth_headers = { "Authorization" => "Bearer test_token" }

  def as_user(person)
    payload = { "sub" => person.clerk_id, "email" => person.email, "first_name" => person.first_name, "last_name" => person.last_name }
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| payload }
    yield
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
