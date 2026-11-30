class MessagePreference < ApplicationRecord
  attr_readonly :school_id

  belongs_to :user
  belongs_to :target, polymorphic: true
  belongs_to :channel, optional: true
  belongs_to :direct_conversation, optional: true

  validates :user_id, uniqueness: { scope: [ :target_type, :target_id ] }
  validate :typed_target_matches_school

  def assign_school_target(school_id:, target:)
    self.school_id = school_id if new_record?
    case target
    when Channel
      self.channel_id = target.id
      self.direct_conversation_id = nil
    when DirectConversation
      self.direct_conversation_id = target.id
      self.channel_id = nil
    end
  end

  private

  def typed_target_matches_school
    return unless SchoolContext.enabled? && school_id.present?

    valid_channel = target_type == "Channel" && channel_id == target_id && direct_conversation_id.nil?
    valid_dm = target_type == "DirectConversation" && direct_conversation_id == target_id && channel_id.nil?
    return if valid_channel || valid_dm

    errors.add(:target, "must match the typed school target")
  end
end
