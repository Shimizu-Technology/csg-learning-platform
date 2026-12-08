# Ask Leon fixture for local QA (p1.23), on top of study-helper-fixtures.rb:
# the hint helper on "Reflect" in QA Lab 1.1.1 for the QA Program cohort, with
# the program student (persona 3) partway up the ladder and the behind student
# (persona 4) at the hand-off step. Persona 4 already has a help request on
# the exercise linking an expired conversation and their current one, for the
# instructor's (persona 2) view. Re-running resets both learners' helper
# conversations and Ask Leon requests on the exercise. Writes the ids the spec
# needs to .qa-local/study-helper-ask-leon.json. Synthetic text only.
require 'json'
require_relative 'boot'
# As the harness server does under QA_STUDY_HELPER_SCRIPTED: a stand-in that
# is never a real crisis line, so the approval in study-helper-fixtures.rb saves.
StudyHelper::WorryingText.text = StudyHelper::WorryingText::TEXT.sub(StudyHelper::WorryingText::CRISIS_LINE, 'Local QA only: the approved crisis line goes here.')
require_relative 'study-helper-fixtures'

school = School.csg
cohort = Cohort.find_by!(name: 'QA Program')
curriculum = cohort.curriculum
owner = User.find(1)
lesson = Lesson.joins(:curriculum_module).find_by!(modules: { curriculum_id: curriculum.id }, title: 'QA Lab 1.1.1')
block = lesson.content_blocks.find_by!(title: 'Reflect')
program = User.find(3)
behind = User.find(4)
now = Time.current

def conversation!(school, cohort, curriculum, block, learner, step, now)
  thread = StudyHelperThread.create!(school_id: school.id, cohort: cohort, user: learner, curriculum: curriculum, content_block: block,
                                     learner_visible: true, ladder_step: step, highest_step: step, message_count: (step + 1) * 2,
                                     last_message_at: now, metadata_expires_at: now + 1.year)
  rows = (0..step).flat_map do |index|
    [ [ 'student', 'student', index.zero? ? 'My count_seedlings prints 0 for [3, 4, 5].' : 'Still 0. What now?' ],
      [ 'assistant', 'reply', index == 4 ? 'Still stuck? Ask your instructor.' : 'What does your total hold after the first tray?' ] ].map do |role, kind, body|
      { school_id: school.id, thread_id: thread.id, role: role, kind: kind, visibility: 'student', body: body, ladder_step: index,
        content_expires_at: now + 90.days, created_at: now, **StudyHelper::VersionSet.current.transform_keys(&:to_sym) }
    end
  end
  StudyHelperMessage.create_quietly!(rows)
  thread
end

ids = ActiveRecord::Base.transaction do
  learners = [ program.id, behind.id ]
  requests = HelpRequest.where(student_id: learners, cohort_id: cohort.id, context_type: :exercise, context_id: block.id)
  StudyHelperHelpRequestLink.where(help_request_id: requests.select(:id)).delete_all
  Notification.where(notifiable_type: 'HelpRequest', notifiable_id: requests.select(:id)).delete_all
  HelpRequestReply.where(help_request_id: requests.select(:id)).delete_all
  requests.delete_all
  StudyHelperTurn.where(school_id: school.id, user_id: learners).delete_all
  StudyHelperThread.where(school_id: school.id, user_id: learners).delete_all
  StudyHelperExerciseCounter.where(school_id: school.id, user_id: learners).delete_all

  [ program, behind ].each do |learner|
    StudyHelperReadiness.set!(school_id: school.id, user_id: learner.id, status: 'adult', family_notified_on: nil, actor: owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: school.id, user_id: learner.id)
  end
  started = conversation!(school, cohort, curriculum, block, program, 1, now)
  expired = conversation!(school, cohort, curriculum, block, behind, 2, now - 2.days)
  handoff = conversation!(school, cohort, curriculum, block, behind, 4, now)

  request = HelpRequest.create!(school_id: school.id, student: behind, cohort: cohort, context_type: :exercise, context_source: :primary,
                                context_id: block.id, context_label: block.title, context_path: "/lessons/#{lesson.id}?cohort_id=#{cohort.id}",
                                category: :concept, message: "I'm still stuck on #{block.title} after the hints.")
  reply = request.follow_up!(behind, body: "I'm still stuck on #{block.title} after the hints.")
  StudyHelperHelpRequestLink.create!(school_id: school.id, help_request: request, thread: expired, created_at: now - 2.days)
  StudyHelperHelpRequestLink.create!(school_id: school.id, help_request: request, thread: handoff, help_request_reply: reply, created_at: now)
  expired.destroy!
  { lesson_id: lesson.id, cohort_id: cohort.id, block_id: block.id, block_solution: block.reload.solution, help_request_id: request.id,
    started_thread_id: started.id, handoff_thread_id: handoff.id }
end

path = File.expand_path('../../.qa-local/study-helper-ask-leon.json', __dir__)
File.write(path, JSON.pretty_generate(ids))
puts "Ask Leon fixture: #{path}"
