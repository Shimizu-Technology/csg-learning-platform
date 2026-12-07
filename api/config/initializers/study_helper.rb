# Register the study helper's cohort opt-in gate on boot and dev/test code
# reloads. A feature with no registered gate passes opt-in, so a boot test
# checks this one is registered.
Rails.application.config.to_prepare do
  StudyHelper::CohortOptIn.register!
end
