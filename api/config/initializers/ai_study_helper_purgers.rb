# Register the study helper's operator purge handler on boot and on
# dev/test code reloads.
Rails.application.config.to_prepare do
  StudyHelper::Purger.register!
end
