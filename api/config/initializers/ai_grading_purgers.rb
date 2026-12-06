# Register AI grading purgers and Phase 1 cohort opt-in gate on boot and
# dev/test code reloads.
Rails.application.config.to_prepare do
  Ai::Grading::Purger.register!
  Ai::Grading::Phase1ScopeGuard.register_cohort_opt_in_gate!
end
