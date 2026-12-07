# Study helper panel fixture for local QA (p1.13): opens the hint helper for
# the QA Program cohort on one exercise ("Reflect" in QA Lab 1.1.1) for the
# program student (persona 3). Start the harness with ACTIVE_SCHOOL_SLUGS=csg
# and QA_STUDY_HELPER_SCRIPTED=1 so turns answer from the scripted client;
# nothing is sent to a provider.
require_relative 'boot'

school = School.csg || abort('Start the harness with ACTIVE_SCHOOL_SLUGS=csg')
cohort = Cohort.find_by!(name: 'QA Program')
curriculum = cohort.curriculum
abort 'The QA Program course is not stamped for CSG' unless curriculum.school_id == school.id
owner = User.find(1)
learner = User.find(3)
lesson = Lesson.joins(:curriculum_module).find_by!(modules: { curriculum_id: curriculum.id }, title: 'QA Lab 1.1.1')
block = lesson.content_blocks.find_by!(title: 'Reflect')

ActiveRecord::Base.transaction do
  block.update!(
    study_helper_setting: :hints_on,
    body: "Write a fictional `count_seedlings` function that adds up a list of tray counts.\n\n" \
      "Run it with `[3, 4, 5]` and check you get `12`.\n\n" \
      "<details><summary>Stuck? One way to write it</summary>Start a total at zero and add each tray.</details>",
    solution: "def count_seedlings(trays)\n  total = 0\n  trays.each { |tray| total += tray }\n  total\nend"
  )
  AiFeatureApproval.find_or_create_by!(school: school, feature_key: 'study_helper', status: 'active') do |approval|
    approval.assign_attributes(approval_reference: 'APR-QA-HELPER', permitted_use: 'Local QA only', policy_version: '2026-12-06',
                               effective_on: Date.current, disclosure_summary: 'Synthetic QA disclosure', approved_by_user: owner)
  end
  AiFeatureBudget.find_or_create_by!(school: school, feature_key: 'study_helper') { |budget| budget.monthly_limit_microdollars = 10_000_000 }
  # CSG's settings row is the id 1 singleton.
  setting = SchoolSetting.create_or_find_by!(id: 1) { |row| row.school_id = school.id }
  setting.update!(features: setting.features.to_h.merge('ai_study_helper' => true))
  cohort.update!(settings: cohort.settings.to_h.deep_merge('features' => { 'ai_study_helper' => true }))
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
  StudyHelperReadiness.set!(school_id: school.id, user_id: learner.id, status: 'adult', family_notified_on: nil, actor: owner)
end

context = SchoolContext.from_membership(SchoolMembership.find_by!(school_id: school.id, user_id: learner.id))
result = StudyHelper::Availability.check(user: learner, context: context, cohort: cohort, block: block)
abort "The helper isn't available on the fixture block: #{result.reason}" unless result.available?
puts "Hint helper open: /lessons/#{lesson.id}?cohort_id=#{cohort.id}#block-#{block.id} (qa_user=3)"
