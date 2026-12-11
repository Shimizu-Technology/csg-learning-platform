# Ask Leon for self-paced courses fixture for local QA (p1.24):
# opens the hint helper on "Reflect" in QA Lab 1.1.1 for the QA Self paced
# cohort with:
# - persona 6 (self_paced): active instructor support, at the hand-off step
# - persona 7 (new_student): instructor support ended with an access end date
# - persona 2 (instructor): support instructor who receives the DM source card
# Writes the ids the spec needs to .qa-local/study-helper-ask-leon-self-paced.json.
require 'json'
require_relative 'boot'
StudyHelper::WorryingText.text = StudyHelper::WorryingText::TEXT.sub(StudyHelper::WorryingText::CRISIS_LINE, 'Local QA only: the approved crisis line goes here.')

school = School.csg || abort('Start the harness with ACTIVE_SCHOOL_SLUGS=csg')
cohort = Cohort.find_by!(name: 'QA Self paced')
curriculum = cohort.curriculum
abort 'The QA Self paced course is not stamped for CSG' unless curriculum.school_id == school.id
owner = User.find(1)
instructor = User.find(2)
active_learner = User.find(6)
ended_learner = User.find(7)
lesson = Lesson.joins(:curriculum_module).find_by!(modules: { curriculum_id: curriculum.id }, title: 'QA Lab 1.1.1')
block = lesson.content_blocks.find_by!(title: 'Reflect')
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
  block.update!(
    study_helper_setting: :hints_on,
    body: "Write a fictional `count_seedlings` function that adds up a list of tray counts.\n\n" \
      "Run it with `[3, 4, 5]` and check you get `12`.\n\n" \
      "<details><summary>Stuck? One way to write it</summary>Start a total at zero and add each tray.</details>\n\n" \
      "**If you get stuck:** reread the loop example above.",
    solution: "def count_seedlings(trays)\n  total = 0\n  trays.each { |tray| total += tray }\n  total\nend"
  )
  AiFeatureApproval.find_or_create_by!(school: school, feature_key: 'study_helper', status: 'active') do |approval|
    approval.assign_attributes(approval_reference: 'APR-QA-HELPER', permitted_use: 'Local QA only', policy_version: '2026-12-06',
                               effective_on: Date.current, disclosure_summary: 'Synthetic QA disclosure', approved_by_user: owner)
  end
  AiFeatureBudget.find_or_create_by!(school: school, feature_key: 'study_helper') { |budget| budget.monthly_limit_microdollars = 10_000_000 }
  setting = SchoolSetting.create_or_find_by!(id: 1) { |row| row.school_id = school.id }
  setting.update!(features: setting.features.to_h.merge('ai_study_helper' => true, 'help_requests' => true))
  cohort.update!(
    support_instructor: instructor,
    settings: cohort.settings.to_h.deep_merge('features' => { 'ai_study_helper' => true, 'help_requests' => true })
  )
  version_set = StudyHelper::VersionSet.current
  digest = StudyHelper::VersionSet.digest(version_set)
  StudyHelperGateRecord.find_or_create_by!(school_id: school.id, curriculum: curriculum, version_set_digest: digest) do |record|
    record.assign_attributes(version_set: version_set, report: {}, approved_at: Time.current, recorded_by_user: owner)
  end
  StudyHelperBlockCheck.find_or_create_by!(school_id: school.id, curriculum_id: curriculum.id, content_block: block, kind: 'block_check',
                                           version_set_digest: digest, fingerprint: StudyHelper::BlockFingerprint.for(block),
                                           fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true) do |check|
    check.recorded_at = Time.current
  end

  learners = [ active_learner.id, ended_learner.id ]
  StudyHelperTurn.where(school_id: school.id, user_id: learners).delete_all
  StudyHelperThread.where(school_id: school.id, user_id: learners).delete_all
  StudyHelperExerciseCounter.where(school_id: school.id, user_id: learners).delete_all
  if cohort.workspace
    dm_ids = DirectConversation.where(workspace: cohort.workspace).pluck(:id)
    DirectConversationMember.where(direct_conversation_id: dm_ids).update_all(last_read_message_id: nil)
    Message.where(direct_conversation_id: dm_ids, source_type: 'StudyHelperThread').delete_all
  end

  [ active_learner, ended_learner ].each do |learner|
    StudyHelperReadiness.set!(school_id: school.id, user_id: learner.id, status: 'adult', family_notified_on: nil, actor: owner)
    StudyHelperDisclosureAck.acknowledge!(school_id: school.id, user_id: learner.id)
  end

  active_enrollment = Enrollment.find_by!(user: active_learner, cohort: cohort)
  active_enrollment.update!(status: :active, first_opened_at: 14.days.ago, self_paced_support_weeks: cohort.self_paced_support_weeks,
                            support_expires_at: 30.days.from_now, access_expires_at: 11.months.from_now)
  ended_enrollment = Enrollment.find_by!(user: ended_learner, cohort: cohort)
  ended_enrollment.update!(status: :active, first_opened_at: 60.days.ago, self_paced_support_weeks: cohort.self_paced_support_weeks,
                           support_expires_at: 10.days.ago, access_expires_at: 10.months.from_now)

  active_thread = conversation!(school, cohort, curriculum, block, active_learner, 4, now)
  ended_thread = conversation!(school, cohort, curriculum, block, ended_learner, 4, now)

  {
    lesson_id: lesson.id,
    cohort_id: cohort.id,
    block_id: block.id,
    active_thread_id: active_thread.id,
    ended_thread_id: ended_thread.id,
    ended_enrollment_id: ended_enrollment.id
  }
end

path = File.expand_path('../../.qa-local/study-helper-ask-leon-self-paced.json', __dir__)
File.write(path, JSON.pretty_generate(ids))
puts "Self-paced Ask Leon fixture: #{path}"
