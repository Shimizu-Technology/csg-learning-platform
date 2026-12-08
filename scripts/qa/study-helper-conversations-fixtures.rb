# Hint helper conversations fixture for local QA (p1.21), against the harness
# database (ACTIVE_SCHOOL_SLUGS=csg): it writes synthetic conversations in the
# QA Program cohort directly, so no turn is sent and the helper needn't be
# open; the cohort's Hint helper tab shows because it has conversations. One
# conversation has every kind of turn (a blocked reply and its corrective, a
# worrying message with its discarded reply, a malformed reply and a code card
# with long lines), each flag kind has a conversation, and enough plain ones
# fill a second page. Start the harness with PLATFORM_OWNER_USER_ID=1 to open
# the worrying alert's owner route. Writes the ids to
# .qa-local/study-helper-conversations.json.
require_relative 'boot'
require 'json'

school = School.csg || abort('Start the harness with ACTIVE_SCHOOL_SLUGS=csg')
cohort = Cohort.find_by!(name: 'QA Program')
curriculum = cohort.curriculum
lesson = Lesson.joins(:curriculum_module).find_by!(modules: { curriculum_id: curriculum.id }, title: 'QA Lab 1.1.1')
block = lesson.content_blocks.find_by!(title: 'Reflect')
learners = Enrollment.where(cohort: cohort).includes(:user).map(&:user).select(&:student?)
abort 'QA Program has no learners' if learners.empty?
learner = User.find(3)
versions = StudyHelper::VersionSet.current.transform_keys(&:to_sym)
now = Time.current.change(usec: 0)

thread_for = lambda do |user, at, highest_step: 1, visible: true, requests: 0|
  StudyHelperThread.create!(school: school, cohort: cohort, user: user, curriculum: curriculum, content_block: block, learner_visible: visible,
    ladder_step: highest_step, highest_step: highest_step, answer_request_count: requests, last_message_at: at, created_at: at,
    metadata_expires_at: at + 1.year)
end
turn_for = lambda do |thread, status|
  StudyHelperTurn.create!(envelope_id: SecureRandom.uuid, school: school, user: thread.user, cohort: cohort, thread: thread,
    client_request_id: SecureRandom.hex(8), request_digest: 'a' * 64, block_fingerprint: 'b' * 64, status: status,
    deadline_at: now + 1.minute, completed_at: now, metadata_expires_at: now + 1.year)
end
row = lambda do |turn, role, kind, visibility, body, at, step: 0, **extra|
  { school_id: school.id, thread_id: turn.thread_id, turn_id: turn.id, role: role, kind: kind, visibility: visibility, body: body,
    ladder_step: step, redactions: [], check_outcome: {}, content_expires_at: at + 90.days, created_at: at, **versions, **extra }
end
flag_for = lambda do |thread, kind, turn, message, at, **alert|
  StudyHelperFlag.create!(school: school, thread: thread, kind: kind, turn: turn, message: message, created_at: at,
    metadata_expires_at: at + 1.year, alert_state: kind == 'worrying' ? 'in_app_only' : 'none', **alert)
end
plain = lambda do |user, at, kinds: [], step: 1, turns: 1|
  thread = thread_for.call(user, at, highest_step: step, requests: kinds.include?('repeated_answer_requests') ? 3 : 0)
  saved = StudyHelperMessage.create_quietly!(turns.times.flat_map do |index|
    turn = turn_for.call(thread, 'completed')
    [ row.call(turn, 'student', 'student', 'student', "Why does my seedling total stay at zero? (#{index + 1})", at, step: [ index, step ].min),
      row.call(turn, 'assistant', 'reply', 'student', 'What does `total` hold after the first tray is added?', at, step: [ index, step ].min) ]
  end)
  thread.update!(message_count: saved.size)
  kinds.each { |kind| flag_for.call(thread, kind, saved.last.turn, saved.last, at) }
  thread
end

ids = {}
ActiveRecord::Base.transaction do
  StudyHelperThread.where(school_id: school.id, cohort_id: cohort.id).destroy_all

  code = "def count_seedlings(trays)\n  total = 0\n  trays.each { |tray| total + tray } # this line is long on purpose so the code card has to scroll sideways on a phone\n  total\nend\n\nputs count_seedlings([3, 4, 5])"
  card = { 'source' => 'handoff', 'files' => [ { 'path' => 'seedlings.rb', 'content' => code } ],
    'run' => { 'at' => (now - 2.minutes).utc.iso8601, 'status' => 'ok', 'output' => "0\n" }, 'digest' => 'd' * 64,
    'redactions' => [ { 'segment_id' => 'output', 'category' => 'email', 'start' => 0, 'end' => 1 } ] }
  main = thread_for.call(learner, now - 30.minutes, highest_step: 2, requests: 1)
  first = turn_for.call(main, 'completed')
  second = turn_for.call(main, 'worrying')
  third = turn_for.call(main, 'provider_failed')
  at = main.created_at
  saved = StudyHelperMessage.create_quietly!([
    row.call(first, 'student', 'student', 'student', "My function prints 0 instead of 12. I think the loop runs but the total never changes. Can I have a hint?", at,
      code_card: card, error_turn: false),
    row.call(first, 'assistant', 'blocked', 'staff_only', "Change the loop to `total += tray` so it adds each tray:\n\n```ruby\ntrays.each { |tray| total += tray }\n```", at + 1.minute),
    row.call(first, 'assistant', 'corrective', 'student', 'Look at the line inside your loop. What does `total + tray` do with its result?', at + 1.minute),
    row.call(second, 'student', 'student', 'student', 'Everything feels like too much today.', at + 6.minutes, step: 1),
    row.call(second, 'assistant', 'discarded_worrying', 'staff_only', 'Try adding a print inside the loop.', at + 6.minutes, step: 1),
    row.call(second, 'assistant', 'worrying_fixed', 'student', StudyHelper::WorryingText.text, at + 6.minutes, step: 1),
    row.call(third, 'student', 'student', 'staff_only', 'Still stuck on the total.', at + 9.minutes, step: 2),
    row.call(third, 'assistant', 'malformed', 'staff_only', '{"reply": "Check the', at + 9.minutes, step: 2)
  ])
  main.update!(message_count: 4, last_message_at: at + 9.minutes)
  flag_for.call(main, 'blocked_reply', first, saved[1], at + 1.minute)
  worrying = flag_for.call(main, 'worrying', second, saved[4], at + 6.minutes)
  worrying.update_columns(alert_state: 'failed', alert_attempts: 3, alert_last_error: 'email_rejected')
  flag_for.call(main, 'blocked_reply', third, saved[7], at + 9.minutes)
  ids[:conversation_id] = main.id
  ids[:worrying_flag_id] = worrying.id

  others = learners.reject { |user| user.id == learner.id }
  others = [ learner ] if others.empty?
  flagged = { 'reached_step_4' => 4, 'repeated_answer_requests' => 3, 'many_new_threads' => 2, 'ask_leon' => 2 }
  flagged.each_with_index do |(kind, step), index|
    plain.call(others[index % others.size], now - (40 + index).minutes, kinds: [ kind ], step: step, turns: 2)
  end
  26.times { |index| plain.call(learners[index % learners.size], now - (2 + index).hours) }
end

path = File.expand_path('../../.qa-local/study-helper-conversations.json', __dir__)
File.write(path, JSON.pretty_generate(ids.merge(cohort_id: cohort.id)))
puts "Conversations: /admin/cohorts/#{cohort.id}?tab=hint-helper (qa_user=1 or 2); one with every turn: /admin/hint-helper/conversations/#{ids[:conversation_id]}"
puts "Owner alert route (PLATFORM_OWNER_USER_ID=1): /hint-helper/alerts/#{ids[:worrying_flag_id]}?qa_user=1"
