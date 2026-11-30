require_relative "boot"

cohort = Cohort.find_by!(name: "QA Program")
learner = User.find(3)
enrollment = learner.enrollments.find_by!(cohort: cohort)
course_module = cohort.curriculum.modules.first
cases = %w[webkit-1280 webkit-390 chromium-1280 chromium-390 chromium-tall].to_h do |project|
  lesson = course_module.lessons.create!(title: "QA grading review", release_day: 0, position: 100)
  exercise = lesson.content_blocks.create!(
    block_type: :exercise, position: 0, title: "Practice", filename: "answer.md", submission_type: :text_submission,
    body: "Explain how your fictional garden counter works.\n\nThis is the last line of the instructions."
  )
  text = (1..10).map { |i| "Step #{i}: the fictional garden counter increases by one." }
  text << "This is the last line of the submission."
  submission = Submission.create!(user: learner, enrollment: enrollment, content_block: exercise,
                                  submission_type: :text_submission, text: text.join("\n\n"))
  [ project, { lesson: lesson.id, exercise: exercise.id, submission: submission.id } ]
end

video_lesson = course_module.lessons.create!(title: "QA video playback speed", release_day: 0, position: 101)
video_lesson.content_blocks.create!(
  block_type: :video, position: 0, title: "Synthetic lesson video",
  s3_video_key: "content_videos/11111111-1111-4111-8111-111111111111/studio.mp4"
)
File.write(File.expand_path("../../.qa-local/grading-composer.json", __dir__),
  JSON.generate({ cohort: cohort.id, video: video_lesson.id, cases: cases }))
