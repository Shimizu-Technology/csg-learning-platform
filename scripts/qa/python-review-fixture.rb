require_relative "boot"

config = ActiveRecord::Base.connection_db_config
puts "Target #{config.host}/#{config.database}"

# Separate queues keep unrelated submissions out of the standalone comparison.
def batch(answers, expected: "7")
  tag = SecureRandom.hex(5)
  curriculum = Curriculum.create!(name: "Python isolation #{tag}", grading_scale: "pass_redo")
  week = curriculum.modules.create!(name: "Checks", position: 0, day_offset: 0, schedule_days: "weekdays")
  lesson = week.lessons.create!(title: "Practice", position: 0, release_day: 0, requires_submission: true, published: true)
  cohort = Cohort.create!(name: "Python QA #{tag}", curriculum: curriculum, start_date: Date.current - 7.days, status: :active)
  cohort.cohort_instructor_assignments.create!(user: User.find(2))
  block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Print a total", filename: "total.py",
    submission_type: :text_submission, submission_config: { runner: { enabled: true, language: "python", checks: [
      { id: "total", name: "Total", code: "assert_output(#{expected.dump})" }
    ] } })

  answers.each_with_index do |code, index|
    user = User.create!(clerk_id: "qa_py_#{tag}_#{index}", email: "runner+qa-#{tag}-#{index}@example.invalid",
      first_name: "Sample", last_name: "Test #{index}", role: :student,
      community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION)
    enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active)
    enrollment.module_assignments.create!(curriculum_module: week, unlocked: true)
    Submission.create!(user: user, enrollment: enrollment, content_block: block, submission_type: :text_submission,
      text: code, num_submissions: 1, created_at: (answers.size - index).hours.ago)
  end
  cohort.id
end

mixed = batch([
  "import math\nmath.qa_marker = 42\nprint(6)",
  "import math\nassert not hasattr(math, 'qa_marker')\nprint(7)",
  "raise ValueError('fix this line')"
])

# Require a separate denial for every unavailable browser binding. Only the
# trusted Playwright harness exercises the network policy in the same worker.
bindings = %w[parent document localStorage cookieStore fetch]
access = <<~PYTHON
  import pyodide_js
  assert pyodide_js.version
  try:
      from js import fetch, localStorage, document
  except ImportError:
      print("group unavailable")
  try:
      from qa_policy import report
  except ModuleNotFoundError:
      pass  # The regular worker has no test instrumentation.
  else:
      report()
PYTHON
bindings.each do |name|
  access << <<~PYTHON
    try:
        from js import #{name}
    except ImportError:
        print("#{name} unavailable")
  PYTHON
end
restricted = batch([ access ], expected: ([ "group unavailable" ] + bindings.map { |name| "#{name} unavailable" }).join("\n"))

mutator = <<~PYTHON
  import builtins, math
  qa_global = 42
  builtins.qa_marker = True
  builtins.print = lambda *args, **kwargs: None
  math.sqrt = lambda value: -1
  builtins.print(7)
PYTHON
correct = <<~PYTHON
  import builtins, math
  assert "qa_global" not in globals()
  assert not hasattr(builtins, "qa_marker")
  print(int(math.sqrt(49)))
PYTHON
paired = batch([ mutator, correct ])
alone = batch([ correct ])
puts "QA_PYTHON_COHORTS=#{[ mixed, restricted, paired, alone ].join(',')}"
