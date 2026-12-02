class PlatformMaintenanceState < ApplicationRecord
  SINGLETON_ID = 1
  DEFAULT_RETRY_AFTER_SECONDS = 300
  MAX_RETRY_AFTER_SECONDS = 86_400

  validates :id, inclusion: { in: [ SINGLETON_ID ] }
  validates :retry_after_seconds,
    numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_RETRY_AFTER_SECONDS }
  validates :updated_by, length: { maximum: 120 }, allow_nil: true
end
