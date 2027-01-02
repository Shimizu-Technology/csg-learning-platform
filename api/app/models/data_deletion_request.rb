class DataDeletionRequest < ApplicationRecord
  enum :status, { pending: 0, processing: 1, completed: 2, declined: 3 }, prefix: true

  ALLOWED_STATUS_TRANSITIONS = {
    "pending" => %w[processing declined],
    "processing" => %w[completed declined]
  }.freeze

  belongs_to :user
  belongs_to :resolved_by, class_name: "User", optional: true
  # Admin alerts about this record (NotificationDeliveryService.admin_alert).
  has_many :notifications, as: :notifiable, dependent: :destroy

  validates :retention_note, length: { maximum: 2000 }
  validate :valid_status_transition, on: :update
  validate :resolution_note_present
  around_save :apply_calendar_revocation, if: -> { new_record? || will_save_change_to_status? }

  scope :recent_first, -> { order(created_at: :desc, id: :desc) }
  scope :excluding_from_grade_exports, -> { where(status: %i[pending processing completed]) }

  private

  # L4, ascending by id: the person FOR NO KEY UPDATE and the resolving operator
  # FOR SHARE, before the resolved_by_id foreign key check would take the
  # operator's row out of order (EnrollmentsController's scoped bulk enrollment
  # locks the acting admin and its learners FOR UPDATE in id order).
  def apply_calendar_revocation
    [ user_id, resolved_by_id ].compact.uniq.sort.each do |id|
      User.lock(id == user_id ? "FOR NO KEY UPDATE" : "FOR SHARE").find(id)
    end
    if persisted? && self.class.uncached { self.class.where(id: id).pick(:status) } != status_in_database
      errors.add(:status, "changed while this request was being updated")
      raise ActiveRecord::RecordInvalid, self
    end

    yield
    CalendarSubscription.revoke_all_for_user!(user_id) unless status_declined?
    # Under the same users row lock, so completion and its cleanup commit together.
    if status_completed?
      RecordingPlay.where(user_id: user_id).update_all(user_id: nil)
      CohortEmails::DeletionHandler.complete!(user_id)
    end
  end

  def valid_status_transition
    return unless will_save_change_to_status?

    previous, next_status = status_change_to_be_saved
    return if ALLOWED_STATUS_TRANSITIONS.fetch(previous, []).include?(next_status)

    errors.add(:status, "cannot change from #{previous} to #{next_status}")
  end

  def resolution_note_present
    return unless status_completed? || status_declined?

    errors.add(:retention_note, "must document the completed deletion or reason for declining") if retention_note.blank?
  end
end
