# Register the study helper's cohort opt-in gate on boot and dev/test code
# reloads. A feature with no registered gate passes opt-in, so a boot test
# checks this one is registered.
Rails.application.config.to_prepare do
  StudyHelper::CohortOptIn.register!
end

# Local browser QA without a provider key: STUDY_HELPER_SCRIPTED_PROVIDER=1 in
# development answers every turn from a scripted client and sends nothing.
if Rails.env.development? && ENV["STUDY_HELPER_SCRIPTED_PROVIDER"] == "1"
  require Rails.root.join("test/support/study_helper_scripted_client").to_s

  Rails.application.config.to_prepare do
    StudyHelper::TurnService.client_factory = -> { StudyHelperScriptedClient.for_local_qa }
  end
end
