class ChannelReadState < ApplicationRecord
  attr_readonly :school_id

  belongs_to :user
  belongs_to :channel
  belongs_to :last_read_message, class_name: "Message", optional: true

  validates :user_id, uniqueness: { scope: :channel_id }
  validate :last_read_message_matches_school

  def mark_read!(message = nil)
    with_lock do
      read_at = message&.created_at || Time.current
      update!(last_read_message: message, last_read_at: read_at) if MessageReadCursor.advances?(self, read_at, message)
    end
  end

  private

  def last_read_message_matches_school
    return unless SchoolContext.enabled? && school_id.present? && last_read_message_id.present?
    return if last_read_message&.school_id == school_id && last_read_message&.channel_id == channel_id

    errors.add(:last_read_message, "must belong to the same school and channel")
  end
end
