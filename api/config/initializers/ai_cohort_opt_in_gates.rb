# Declare AI features whose cohort opt-in gate must be registered at boot.
# Kept separate from feature-specific initializers so a missing registration
# fails closed instead of allowing opt-in by default.
Rails.application.config.to_prepare do
  Ai::CohortOptInGate.require_gate!("study_helper")
end
