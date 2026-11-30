class Message < ApplicationRecord
  include ProviderEmailProvenance

  attr_readonly :school_id

  PINNED_LIMIT = 25

  belongs_to :channel, optional: true
  belongs_to :direct_conversation, optional: true
  belongs_to :author, class_name: "User"
  belongs_to :pinned_by, class_name: "User", optional: true
  belongs_to :parent_message, class_name: "Message", optional: true
  belongs_to :agent_posting_token, optional: true
  # What the message is about (L-1.8); see MessageSource for the allowed types.
  belongs_to :source, polymorphic: true, optional: true
  has_many :replies, class_name: "Message", foreign_key: :parent_message_id, dependent: :nullify
  has_many :notifications, as: :notifiable, dependent: :destroy
  has_many :channel_read_states, foreign_key: :last_read_message_id, dependent: :nullify
  has_many :direct_conversation_read_states, class_name: "DirectConversationMember", foreign_key: :last_read_message_id, dependent: :nullify
  has_many :message_attachments, dependent: :destroy
  has_many :message_reactions, dependent: :destroy

  normalizes :body, with: ->(body) { MarkdownText.normalize(body) }

  before_validation :normalize_mention_user_ids
  before_validation :normalize_client_message_id

  validates :body, length: { maximum: 5000 }, allow_blank: true
  validates :client_message_id, length: { maximum: 100 }, uniqueness: { scope: :author_id }, allow_nil: true
  validate :exactly_one_destination
  validate :parent_message_belongs_to_same_channel
  validate :parent_message_is_thread_root
  validate :mention_user_ids_shape
  validate :source_is_attachable, if: :source_changed?
  validate :pinned_by_belongs_to_school

  scope :visible, -> { where(deleted_at: nil) }
  scope :recent, -> { order(created_at: :desc) }
  scope :chronological, -> { order(:created_at, :id) }
  scope :delivery_recovery_due, lambda { |cutoff = MessageDeliveryService::DELIVERY_LEASE.ago|
    where(delivery_tracking_requested: true).where(<<~SQL.squish, cutoff:)
      (notifications_delivered_at IS NULL AND
        (notifications_delivery_started_at IS NULL OR notifications_delivery_started_at <= :cutoff)) OR
      (broadcasts_delivered_at IS NULL AND
        (broadcast_delivery_started_at IS NULL OR broadcast_delivery_started_at <= :cutoff)) OR
      (parent_message_id IS NOT NULL AND thread_broadcasts_delivered_at IS NULL AND
        (thread_broadcast_delivery_started_at IS NULL OR thread_broadcast_delivery_started_at <= :cutoff))
    SQL
  }
  scope :pinned_recent, lambda {
    visible
      .where.not(pinned_at: nil)
      .includes(:author, :message_attachments, :replies, message_reactions: :user)
      .order(pinned_at: :desc, created_at: :desc, id: :desc)
      .limit(PINNED_LIMIT)
  }

  def self.client_message_id_constraint_violation?(error)
    return false unless defined?(PG::Result)

    result = error.cause&.respond_to?(:result) ? error.cause.result : nil
    result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == "idx_messages_on_author_and_client_message_id"
  end

  def deleted?
    deleted_at.present?
  end

  def editable_by?(user, context: SchoolContext.current)
    return false unless user
    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && context.owns?(self)

      return author_id == user.id || context.staff?
    end

    author_id == user.id || user.staff?
  end

  def destination
    channel || direct_conversation
  end

  def direct_message?
    direct_conversation_id.present?
  end

  def pinned?
    pinned_at.present?
  end

  def delivered_recipient_ids(attribute)
    values = case attribute
    when :broadcast_recipient_ids then self[:broadcast_recipient_ids]
    when :thread_broadcast_recipient_ids then self[:thread_broadcast_recipient_ids]
    else raise ArgumentError, "unsupported delivery recipient attribute"
    end
    Array(values).map(&:to_i).uniq
  end

  private

  # Checked when the source is set, not on later edits or pins: a learner who
  # later leaves the cohort doesn't make old messages invalid.
  def source_is_attachable
    return if source_type.nil? && source_id.nil?

    follow_moved_lesson_source

    unless MessageSource.api_type(source_type) && source
      errors.add(:source, "isn't available")
      return
    end
    if channel_id.present? || parent_message_id.present?
      errors.add(:source, "can only be attached to a direct message, not a channel or thread reply")
      return
    end
    return if MessageSource.attachable?(source, author: author, conversation: direct_conversation)

    errors.add(:source, "isn't available to everyone in this conversation")
  end

  # A lesson id from before "Make a copy for this cohort" names the cohort's
  # copy (MovedContent). The share lock waits for a copy in progress (it
  # holds the cohort FOR NO KEY UPDATE), so the check below sees settled ids.
  def follow_moved_lesson_source
    cohort_id = direct_conversation&.cohort_id
    return unless new_record? && source_type == "Lesson" && source_id && cohort_id && author

    Cohort.where(id: cohort_id).lock("FOR SHARE").pick(:id) if self.class.connection.transaction_open?
    moved = MovedContent.id_for(author, "Lesson", source_id, cohort_id: cohort_id)
    return if moved == source_id

    self.source_id = moved
    lesson_scope = SchoolContext.enabled? && school_id.present? ? Lesson.where(school_id: school_id) : Lesson
    self.source = lesson_scope.find_by(id: moved)
  end

  def normalize_client_message_id
    self.client_message_id = client_message_id.to_s.strip.presence
  end

  def normalize_mention_user_ids
    return unless mention_user_ids.is_a?(Array)

    self.mention_user_ids = mention_user_ids.map(&:to_i).uniq
  end

  def mention_user_ids_shape
    ids = mention_user_ids
    unless ids.is_a?(Array) && ids.all? { |value| value.is_a?(Integer) || value.to_s.match?(/\A\d+\z/) }
      errors.add(:mention_user_ids, "must be an array of user ids")
    end
  end

  def exactly_one_destination
    return if channel_id.present? ^ direct_conversation_id.present?

    errors.add(:base, "must belong to one channel or direct conversation")
  end

  def parent_message_belongs_to_same_channel
    return if parent_message_id.blank?
    same_destination = parent_message&.channel_id == channel_id && parent_message&.direct_conversation_id == direct_conversation_id
    same_school = !SchoolContext.enabled? || school_id.nil? || parent_message&.school_id == school_id
    return if same_destination && same_school

    errors.add(:parent_message, "must belong to the same conversation")
  end

  def parent_message_is_thread_root
    return if parent_message_id.blank? || parent_message&.parent_message_id.blank?

    errors.add(:parent_message, "must be a thread root")
  end

  def pinned_by_belongs_to_school
    return unless SchoolContext.enabled? && school_id.present? && pinned_by_id.present?
    return if SchoolMembership.exists?(school_id: school_id, user_id: pinned_by_id)

    errors.add(:pinned_by, "must belong to the same school")
  end
end
