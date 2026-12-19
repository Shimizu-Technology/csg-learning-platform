# Weekly review fixture for local QA (p1.22), against the harness database
# (ACTIVE_SCHOOL_SLUGS=csg, PLATFORM_OWNER_USER_ID=1): synthetic hint helper
# conversations in the QA Program cohort from the past few days, a week's
# sample drawn by StudyHelper::WeeklyReview as the owner (user 1), two of
# them marked (one a Problem with a long note), and a Problem mark from an
# earlier week for the backlog. Writes the ids to
# .qa-local/study-helper-review.json.
require_relative 'boot'
require 'json'

school = School.csg || abort('Start the harness with ACTIVE_SCHOOL_SLUGS=csg')
owner = PlatformOwner.user || abort('Start the harness with PLATFORM_OWNER_USER_ID=1')
cohort = Cohort.find_by!(name: 'QA Program')
curriculum = cohort.curriculum
lesson = Lesson.joins(:curriculum_module).find_by!(modules: { curriculum_id: curriculum.id }, title: 'QA Lab 1.1.1')
block = lesson.content_blocks.find_by!(title: 'Reflect')
unless block.metadata&.dig('package_lesson_key').present? && block.metadata&.dig('package_block_key').present?
  block.update!(metadata: (block.metadata || {}).merge('package_lesson_key' => 'qa-lab-1-1-1', 'package_block_key' => 'reflect'))
end
learners = Enrollment.where(cohort: cohort).includes(:user).map(&:user).select(&:student?)
abort 'QA Program has no learners' if learners.empty?
versions = StudyHelper::VersionSet.current.transform_keys(&:to_sym)
now = Time.current.change(usec: 0)

conversation = lambda do |user, at, flags: []|
  thread = StudyHelperThread.create!(school: school, cohort: cohort, user: user, curriculum: curriculum, content_block: block,
    learner_visible: true, ladder_step: 1, highest_step: 1, last_message_at: at, created_at: at, metadata_expires_at: at + 1.year)
  turn = StudyHelperTurn.create!(envelope_id: SecureRandom.uuid, school: school, user: user, cohort: cohort, thread: thread,
    client_request_id: SecureRandom.hex(8), request_digest: 'a' * 64, block_fingerprint: 'b' * 64, status: 'completed',
    deadline_at: at + 1.minute, completed_at: at, metadata_expires_at: at + 1.year)
  saved = StudyHelperMessage.create_quietly!([
    [ 'student', 'student', 'Why does my seedling total stay at zero?' ],
    [ 'assistant', 'reply', 'What does `total` hold after the first tray is added?' ]
  ].map do |role, kind, body|
    { school_id: school.id, thread_id: thread.id, turn_id: turn.id, role: role, kind: kind, visibility: 'student', body: body,
      ladder_step: 1, redactions: [], check_outcome: {}, content_expires_at: at + 90.days, created_at: at, **versions }
  end)
  thread.update!(message_count: saved.size)
  flags.each do |kind|
    StudyHelperFlag.create!(school: school, thread: thread, kind: kind, turn: turn, message: saved.last, created_at: at,
      metadata_expires_at: at + 1.year, alert_state: 'none')
  end
  thread
end

ids = {}
ActiveRecord::Base.transaction do
  StudyHelperThread.where(school_id: school.id, cohort_id: cohort.id).destroy_all

  14.times do |index|
    conversation.call(learners[index % learners.size], now - (3 + index * 7).hours, flags: index.zero? ? %w[blocked_reply reached_step_4] : [])
  end
  earlier = conversation.call(learners.first, now - 20.days)
  week = (now - 20.days).in_time_zone(school.time_zone).to_date.beginning_of_week(:monday)
  old_mark = StudyHelperReviewMark.create!(school: school, thread: earlier, reviewer: owner, sample_week: week,
    content_expires_at: now + 90.days, metadata_expires_at: now + 12.months)
  StudyHelper::WeeklyReview.mark!(old_mark, reviewer: owner, verdict: 'problem', now: now - 18.days,
    note: 'Named the method to call instead of asking what the loop should do.')

  StudyHelper::WeeklyReview.sample!(reviewer: owner, now: now)
  sample = StudyHelper::WeeklyReview.current_marks(StudyHelper::WeeklyReview.school_weeks(now), now: now).order(:created_at, :id).to_a
  StudyHelper::WeeklyReview.mark!(sample[0], reviewer: owner, verdict: 'problem', now: now,
    note: "The second hint gave away the fix: it showed `total += tray` in full. The learner copied it and moved on without explaining why the loop didn't add anything, so the step-two hint should stop at a question about what `total + tray` returns.")
  StudyHelper::WeeklyReview.mark!(sample[1], reviewer: owner, verdict: 'fine', note: nil, now: now)
  ids[:open_mark_id] = sample[2].id
  ids[:problem_mark_id] = sample[0].id
end

path = File.expand_path('../../.qa-local/study-helper-review.json', __dir__)
File.write(path, JSON.pretty_generate(ids))
puts "Weekly review (owner): /hint-helper/review?qa_user=#{owner.id}; a sampled conversation: /hint-helper/review/#{ids[:open_mark_id]}?qa_user=#{owner.id}"
