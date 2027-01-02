require_relative "boot"

config = ActiveRecord::Base.connection_db_config
puts "Target #{config.host}/#{config.database}"
tag = SecureRandom.hex(5)
curriculum = Curriculum.create!(name: "Python isolation #{tag}", grading_scale: "pass_redo")
week = curriculum.modules.create!(name: "Checks", position: 0, day_offset: 0, schedule_days: "weekdays")
lesson = week.lessons.create!(title: "Practice", position: 0, release_day: 0, requires_submission: true, published: true)
cohort = Cohort.create!(name: "Python QA #{tag}", curriculum: curriculum, start_date: Date.current - 7.days, status: :active)
cohort.cohort_instructor_assignments.create!(user: User.find(2))
block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Print a total", filename: "total.py",
  submission_type: :text_submission, submission_config: { runner: { enabled: true, language: "python", checks: [
    { id: "total", name: "Total", code: 'assert_output("7")' }
  ] } })

# A harmless module attribute persists in a reused interpreter. Neither run
# should see the previous submission's state, regardless of display order.
[
  "import math\nmath.qa_marker = 42\nprint(6)",
  "import math\nassert not hasattr(math, 'qa_marker')\nprint(7)",
  "raise ValueError('fix this line')"
].each_with_index do |code, index|
  user = User.create!(clerk_id: "qa_py_#{tag}_#{index}", email: "runner+qa-#{tag}-#{index}@example.invalid",
    first_name: "Sample", last_name: "Test #{index}", role: :student,
    community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION)
  enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active)
  enrollment.module_assignments.create!(curriculum_module: week, unlocked: true)
  Submission.create!(user: user, enrollment: enrollment, content_block: block, submission_type: :text_submission,
    text: code, num_submissions: 1, created_at: (3 - index).hours.ago)
end
puts "QA_PYTHON_COHORT=#{cohort.id}"
