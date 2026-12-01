# One alert raised when a school's (or the platform's) delivery failures,
# or a send hold, cross a threshold (W5-SIGNALS #37). Admin notifications
# point at it; a cooldown keeps a lasting outage from alerting every hour.
class SchoolDeliveryAlert < ApplicationRecord
  COOLDOWN = 6.hours

  belongs_to :school, optional: true
  has_many :notifications, as: :notifiable, dependent: :delete_all

  validates :kind, presence: true

  scope :recent, -> { order(created_at: :desc) }

  def platform? = school_id.nil?

  def channel = kind.delete_prefix("failure:").delete_prefix("hold:")

  def hold? = kind.start_with?("hold:")

  # The hold a send-hold alert is about (its dedupe key is "hold:<id>").
  def hold_id
    dedupe_key.delete_prefix("hold:").to_i if hold? && dedupe_key.to_s.start_with?("hold:")
  end
end
