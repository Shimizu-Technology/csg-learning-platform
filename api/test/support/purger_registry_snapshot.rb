# The three global purger registries StudyHelper::Purger.register! writes to,
# snapshot and restored exactly, so a test that resets them leaves every
# feature's purgers (grading's retained probe included) as it found them.
module PurgerRegistrySnapshot
  def purger_registries
    [ Ai::OperatorPurger.registered_user_content_purgers, Ai::RetentionPurger.registered_content_purgers,
      Ai::RetentionPurger.registered_metadata_purgers ]
  end

  def restore_purger_registries((operator, content, metadata))
    Ai::OperatorPurger.reset_user_content_purgers!
    operator.each { |key, purger| Ai::OperatorPurger.register_user_content_purger(key, purger) }
    Ai::RetentionPurger.reset_content_purgers!
    content.each { |key, entry| Ai::RetentionPurger.register_content_purger(key, entry.purger, retained_probe: entry.retained_probe) }
    Ai::RetentionPurger.reset_metadata_purgers!
    metadata.each { |key, purger| Ai::RetentionPurger.register_metadata_purger(key, purger) }
  end
end
