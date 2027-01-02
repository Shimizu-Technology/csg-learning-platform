require_relative "boot"

# Add a fresh recording page to the synthetic program from scripts/qa/run start.
config = ActiveRecord::Base.connection_db_config
puts "Target #{config.host}/#{config.database}"
cohort = Cohort.find_by!(name: "QA Program")
week = cohort.curriculum.modules.find_by!(position: 0)
lesson = Lesson.transaction do
  page = week.lessons.create!(title: "Python practice", position: week.lessons.maximum(:position).to_i + 1,
    release_day: 0, requires_submission: true, published: true)
  5.times do |index|
    runner = { enabled: true, language: "python", starter_code: "total = 3 + 4\nprint(total)" }
    if index < 4
      runner[:checks] = [
        { id: "clean", name: "Run without errors", code: 'assert error is None, "Fix the Python error and try again."' },
        { id: "total", name: "Print the total", code: 'assert_output("7")' }
      ]
    end
    page.content_blocks.create!(block_type: :exercise, title: "Exercise #{index + 1}", position: index,
      filename: "practice#{index + 1}.py", submission_type: :text_submission, submission_config: { runner: runner })
  end
  page
end
puts "/lessons/#{lesson.id}?cohort_id=#{cohort.id}&qa_user=3"
