class GithubSyncService
  GITHUB_GRAPHQL_URL = "https://api.github.com/graphql".freeze

  def initialize(github_token:, app_client: nil)
    @github_token = github_token
    @app_client = app_client
  end

  # Sync a single student's repo for a specific module's exercises.
  # Returns { synced: Integer, errors: Array<String> }
  # request_started_at: when the caller resolved the cohort and module. A
  # "Make a copy for this cohort" that commits after that moves the cohort to
  # new block ids, so the enrollment guard refuses the sync (content_moved,
  # raised to the caller) instead of saving on the shared blocks.
  def sync_student(user:, cohort:, curriculum_module:, repository_name_override: nil, request_started_at: Time.current)
    features = @sync_cohort_id == cohort.id ? @cohort_features : FeatureSwitches.for(cohort: cohort)
    return { synced: 0, errors: [ "GitHub sync is disabled for this course" ] } unless features["github_sync"]

    app_enabled = features["github_app"] == true
    errors = []
    repo_name = repository_name_override.presence || cohort.repository_name
    enrollment = app_enabled && @app_enrollments ? @app_enrollments[user.id] : user.enrollments.find_by(cohort: cohort)

    unless enrollment
      return { synced: 0, errors: [ "Student is not enrolled in this cohort" ] }
    end

    unless user.github_username.present?
      return { synced: 0, errors: [ "Student has no GitHub username" ] }
    end

    unless app_enabled || repo_name.present?
      return { synced: 0, errors: [ "No repository name configured for this module" ] }
    end

    exercise_blocks = ContentBlock
      .joins(:lesson)
      .where(lessons: { module_id: curriculum_module.id, archived_at: nil, published: true })
      .where(block_type: [ :exercise, :code_challenge ])
      .where.not(filename: [ nil, "" ])
      .includes(lesson: :curriculum_module)
      .to_a
      .select { |block| block.github_sync_submission?(requires_github: true) }

    windows = SubmissionWindowContext.new(enrollment)
    closed_blocks, open_blocks = exercise_blocks.partition { |block|
      SubmissionWindowStatus.closed_for_lesson?(cohort: cohort, lesson: block.lesson, enrollment: enrollment, context: windows)
    }
    exercise_blocks = open_blocks

    if exercise_blocks.empty?
      errors << "All GitHub-sync submissions for this module are closed" if closed_blocks.any?
      return { synced: 0, errors: errors }
    end

    if closed_blocks.any?
      closed_weeks = closed_blocks.map { |block| SubmissionWindowStatus.week_number_for_release_day(block.lesson.release_day) }.uniq.sort
      errors << "Skipped closed Week #{closed_weeks.join(', Week ')} GitHub-sync submissions"
    end

    target_filenames = exercise_blocks.filter_map { |b| b.filename&.strip }.uniq
    repo_owner = user.github_username
    if app_enabled
      binding = GithubRepositoryAccess.binding_for(enrollment: enrollment, curriculum_module_id: curriculum_module.id)
      return { synced: 0, errors: [ "Verify a repository binding before syncing this module" ] } unless binding

      client = @app_client ||= GithubAppClient.new
      access = GithubRepositoryAccess.new(binding, client: client)
      repository = access.repository!
      workflow_paths = if features["github_grade_suggestions"] == true
        ExerciseCheckPolicy.active
          .where(content_block_id: exercise_blocks.map(&:id))
          .where.not(expected_workflow_path: [ nil, "" ])
          .distinct
          .pluck(:expected_workflow_path)
          .sort
      else
        []
      end
      repo_data = if workflow_paths.any?
        client.files(installation: binding.github_app_installation, repository: repository, filenames: target_filenames, workflow_paths: workflow_paths)
      else
        client.files(installation: binding.github_app_installation, repository: repository, filenames: target_filenames)
      end
    else
      repo_data = fetch_exercise_files(user.github_username, repo_name, target_filenames)
    end

    if repo_data[:error]
      return { synced: 0, errors: [ repo_data[:error] ] }
    end

    if app_enabled
      return GithubSubmittedRevisionSync.new(access: access, binding: binding, repository: repository).call(
        user: user, enrollment: enrollment, curriculum_module_id: curriculum_module.id, exercise_blocks: exercise_blocks,
        repo_data: repo_data, errors: errors, request_started_at: request_started_at)
    end

    files = repo_data[:files]
    commit_hash = repo_data[:commit_hash]
    synced_count = 0

    matches = files.filter_map do |file|
      next unless file["text"].present?

      block = exercise_blocks.find { |b| b.filename&.downcase == file["name"]&.downcase }
      [ file, block ] if block
    end

    enrollment.with_learning_write_guard(request_started_at: request_started_at, prelock_completion_actors: []) do |prelocked|
      enrollment.association(:learner_extensions).reset
      enrollment.association(:learning_plan).reset
      enrollment.association(:cohort).reset
      cohort = enrollment.cohort
      cohort.cohort_module_submission_windows.reload
      windows = SubmissionWindowContext.new(enrollment)
      # Lock every block this sync writes to, in id order, before any
      # submission or progress row: a lesson save locks blocks in the same
      # order, so the two can't deadlock. A block deleted since the lookup
      # above is skipped.
      locked_ids = ContentBlock.lock_for_learner_writes!(matches.map { |_file, block| block.id }).to_set
      current_blocks = ContentBlock.where(id: locked_ids).includes(lesson: :curriculum_module).index_by(&:id)
      matches.each do |file, block|
        block = current_blocks[block.id]
        next unless block && block.lesson.published? && !block.lesson.archived?

        if SubmissionWindowStatus.for_lesson(cohort: cohort, lesson: block.lesson, enrollment: enrollment, context: windows)[:submissions_closed]
          errors << "Skipped closed Week #{SubmissionWindowStatus.week_number_for_release_day(block.lesson.release_day)} GitHub-sync submissions"
          next
        end

        file_text = file["text"]

        line_count = file_text.count("\n") + 1
        ref = commit_hash.presence || "HEAD"
        github_code_url = "https://github.com/#{repo_owner}/#{repo_name}/blob/#{ref}/#{file['name']}#L1-L#{line_count}"

        existing = Submission.where(enrollment: enrollment, content_block_id: block.id).order(:created_at).last

        if existing
          if existing.text != file_text
            attrs = {
              submission_type: :prework_github_sync,
              text: file_text,
              github_code_url: github_code_url,
              commit_sha: commit_hash,
              num_submissions: existing.num_submissions + 1
            }

            passing = Submission.passing_grade?(existing.grade)
            unless passing
              attrs[:grade] = nil
              attrs[:feedback] = nil
              attrs[:graded_at] = nil
              attrs[:graded_by_id] = nil
            end

            existing.update!(attrs)
            progress = Progress.find_or_initialize_by(enrollment: enrollment, content_block_id: block.id)
            progress.user = user
            progress.update!(status: :completed)
            synced_count += 1
          elsif existing.commit_sha != commit_hash || existing.github_code_url != github_code_url
            existing.update!(commit_sha: commit_hash, github_code_url: github_code_url)
          end
        else
          Submission.create!(
            user: user,
            enrollment: enrollment,
            content_block_id: block.id,
            submission_type: :prework_github_sync,
            text: file_text,
            github_code_url: github_code_url,
            commit_sha: commit_hash,
            num_submissions: 1
          )
          progress = Progress.find_or_initialize_by(enrollment: enrollment, content_block_id: block.id)
          progress.user = user
          progress.update!(status: :completed)
          synced_count += 1
        end
      end
      CourseCompletion.evaluate!(enrollment, locked: true, prelocked:) if synced_count.positive?
    end

    { synced: synced_count, errors: errors }
  rescue Enrollment::StaleLearningWrite => e
    raise if e.code == "content_moved"

    { synced: 0, errors: [ "Sync error: #{e.message}" ] }
  rescue StandardError => e
    { synced: 0, errors: [ "Sync error: #{e.message}" ] }
  end

  # Sync all active students in a cohort for a given module
  def sync_cohort_module(cohort:, curriculum_module:, repository_name_override: nil, request_started_at: Time.current)
    results = {}
    @sync_cohort_id = cohort.id
    @cohort_features = FeatureSwitches.for(cohort: cohort)

    enrollments = cohort.enrollments.active.includes(:user)
    if @cohort_features["github_app"] == true
      enrollments = enrollments.includes(github_repository_bindings: [ :github_app_installation, :curriculum_module ])
      @app_enrollments = enrollments.index_by(&:user_id)
      @app_enrollments.each_value { |row| row.cohort = cohort }
    end
    enrollments.each do |enrollment|
      user = enrollment.user
      next unless user.github_username.present?

      result = sync_student(user: user, cohort: cohort, curriculum_module: curriculum_module, repository_name_override: repository_name_override,
        request_started_at: request_started_at)
      results[user.id] = result
    end

    results
  ensure
    @app_enrollments = nil
    @cohort_features = nil
    @sync_cohort_id = nil
  end

  private

  def fetch_exercise_files(owner, repo_name, filenames)
    file_fragments = filenames.each_with_index.map do |filename, idx|
      safe_expr = filename.delete("\x00").gsub(/[\r\n]/, "").gsub("\\") { "\\\\" }.gsub('"') { '\\"' }
      "file_#{idx}: object(expression: \"HEAD:#{safe_expr}\") { ... on Blob { text } }"
    end.join("\n        ")

    query = <<~GRAPHQL
      query($owner: String!, $name: String!) {
        repository(owner: $owner, name: $name) {
          defaultBranchRef {
            target {
              ... on Commit { oid }
            }
          }
          #{file_fragments}
        }
      }
    GRAPHQL

    response = HTTParty.post(
      GITHUB_GRAPHQL_URL,
      headers: {
        "Authorization" => "Bearer #{@github_token}",
        "Content-Type" => "application/json"
      },
      body: { query: query, variables: { owner: owner, name: repo_name } }.to_json,
      timeout: 15
    )

    unless response.success?
      return { error: "GitHub API error: HTTP #{response.code}", files: [], commit_hash: nil }
    end

    data = response.parsed_response["data"]

    unless data&.dig("repository")
      return { error: "Repository not found: #{owner}/#{repo_name}", files: [], commit_hash: nil }
    end

    repo = data["repository"]
    files = filenames.each_with_index.filter_map do |filename, idx|
      blob = repo["file_#{idx}"]
      next unless blob.is_a?(Hash) && blob["text"].present?

      { "name" => filename, "text" => blob["text"] }
    end

    {
      files: files,
      commit_hash: repo.dig("defaultBranchRef", "target", "oid"),
      error: nil
    }
  rescue StandardError => e
    { error: "GitHub request failed: #{e.message}", files: [], commit_hash: nil }
  end
end
