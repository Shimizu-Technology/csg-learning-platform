# Synthetic fixtures for Hafa W4-G (VID-01) lesson recording player QA.
# Requires the exact local csg_qa_* database recorded by scripts/qa/run.
require_relative "boot"
require "json"

state_path = Rails.root.join("..", ".qa-local", "state.json")
abort "QA harness state missing: start scripts/qa/run first" unless state_path.file?
expected_database = JSON.parse(state_path.read).fetch("database")
actual_database = ActiveRecord::Base.connection_db_config.database
abort "Database #{actual_database} does not match active QA harness database #{expected_database}" unless actual_database == expected_database

ids = ActiveRecord::Base.transaction do
  curriculum = Curriculum.create!(name: "Hafa W4-G Player QA Curriculum", status: :active)
  mod = curriculum.modules.create!(name: "Week 1: Foundations", position: 0, day_offset: 0, schedule_days: "daily")
  monday = LearningCalendar.today.beginning_of_week(:monday)

  hosted_lesson = mod.lessons.create!(
    title: "Hosted lesson recording with sections",
    position: 0,
    release_day: 0,
    lesson_type: :video,
    required: true
  )
  hosted_block = hosted_lesson.content_blocks.create!(
    block_type: :recording,
    position: 0,
    title: "Week 1 Live Walkthrough",
    body: "Watch the Core sections to complete this recording. Optional Q&A is available if you want extra examples.",
    metadata: {
      video_segments: [
        { label: "Lesson overview and goals", start_seconds: 0, end_seconds: 5, required: true },
        { label: "Core code walkthrough", start_seconds: 60, end_seconds: 65, required: true },
        { label: "Optional live Q&A", start_seconds: 120, end_seconds: 125, required: false },
        { label: "Recap and next steps", start_seconds: 180, end_seconds: 185, required: true }
      ]
    }
  )

  drive_lesson = mod.lessons.create!(
    title: "External Drive recording fallback",
    position: 1,
    release_day: 0,
    lesson_type: :video,
    required: true
  )
  drive_block = drive_lesson.content_blocks.create!(
    block_type: :recording,
    position: 0,
    title: "Archive Session on Google Drive",
    video_url: "https://drive.google.com/file/d/1SyntheticHafaW4GDemo/view",
    metadata: {
      video_segments: [
        { label: "Setup review", start_seconds: 0, end_seconds: 90, required: true },
        { label: "Optional discussion", start_seconds: 90, end_seconds: 150, required: false }
      ]
    }
  )

  cohort = Cohort.create!(
    name: "Hafa W4-G QA Cohort",
    curriculum: curriculum,
    start_date: monday - 7,
    status: :active,
    settings: { "features" => { "student_experience_v2" => true, "recordings" => true } }
  )
  cohort.instructors << User.find(2)

  learners = %w[desktop phone].each_with_index.to_h do |device, index|
    user = User.create!(
      id: 941 + index,
      clerk_id: "qa_w4g_#{device}",
      email: "qa-w4g-#{device}@example.invalid",
      first_name: "QA",
      last_name: "W4G #{device.capitalize}",
      role: :student,
      community_terms_accepted_at: Time.current,
      community_terms_version: CommunityPolicy::VERSION
    )
    ClerkIdentity.create!(user: user, issuer: "https://test.clerk.invalid", clerk_user_id: user.clerk_id)
    enrollment = cohort.enrollments.create!(user: user, status: :active)
    enrollment.assign_cohort_content_defaults!
    enrollment.module_assignments.find_by!(curriculum_module: mod).update!(unlocked: true)
    [ device, user.id ]
  end

  {
    cohort: cohort.id,
    hosted_lesson: hosted_lesson.id,
    hosted_block: hosted_block.id,
    drive_lesson: drive_lesson.id,
    drive_block: drive_block.id,
    learners: learners
  }
end

Rails.root.join("..", ".qa-local", "w4g-lesson-player.json").write(JSON.pretty_generate(ids))
puts JSON.pretty_generate(ids)
