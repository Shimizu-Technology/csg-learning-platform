# Register the study helper's operator and retention purge handlers on boot
# and on dev/test code reloads.
Rails.application.config.to_prepare do
  StudyHelper::Purger.register!
end
