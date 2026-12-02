# A pause on a school's outbound sends (W5-SEND-BUDGET #38). At most one hold
# per school is active (released_at IS NULL, enforced by a partial unique
# index). Only a school admin or an operator releases it; released rows stay
# as the audit trail.
class SchoolSendHold < ApplicationRecord
  REASONS = %w[email_budget push_budget announcement_budget complaint_rate bounce_rate].freeze

  REASON_LABELS = {
    "email_budget" => "the school reached its daily email limit",
    "push_budget" => "the school reached its daily push notification limit",
    "announcement_budget" => "the school reached its daily announcement limit",
    "complaint_rate" => "too many recipients marked the school's email as spam",
    "bounce_rate" => "too many of the school's emails bounced"
  }.freeze

  belongs_to :school
  belongs_to :released_by, class_name: "User", optional: true

  validates :reason, inclusion: { in: REASONS }
  validates :release_note, length: { maximum: 500 }

  scope :active, -> { where(released_at: nil) }
  scope :recent, -> { order(created_at: :desc) }

  def self.active_for(school_id)
    active.find_by(school_id: school_id)
  end

  # Inserts the school's active hold unless one already exists. Returns the
  # new hold, or nil when the school was already held (or a race lost).
  def self.trip!(school_id, reason, detail = {})
    rows = insert_all([ { school_id: school_id, reason: reason, detail: detail, created_at: Time.current } ],
      unique_by: :index_school_send_holds_one_active, returning: %w[id])
    find_by(id: rows.first&.fetch("id"))
  end

  def active? = released_at.nil?

  def reason_label = REASON_LABELS.fetch(reason)

  # The sentence staff see wherever a send is refused.
  def staff_message
    "Sending is paused for this school because #{reason_label}. A school admin can review and release the pause in School settings, Sending."
  end

  BUDGET_CHANNELS = {
    "email_budget" => "email",
    "push_budget" => "push",
    "announcement_budget" => "announcements"
  }.freeze

  def self.last_reputation_release_at(school_id)
    where(school_id: school_id, reason: %w[complaint_rate bounce_rate]).where.not(released_at: nil).maximum(:released_at)
  end

  # Releasing a budget hold starts that channel's count for the day again, so
  # the next send does not trip it straight back. Releasing a reputation hold
  # starts the rate window at the release (SendBudget.mail_reputation).
  def release!(user:, note: nil, now: Time.current)
    with_lock do
      return false unless active?

      update!(released_at: now, released_by: user, release_note: note.to_s.strip.presence&.slice(0, 500))
      if (channel = BUDGET_CHANNELS[reason])
        DeliveryCounter.where(key: SendBudget.key_for(school_id, channel), window_start: DeliveryCounter.window_start(now, SendBudget::WINDOW)).delete_all
      end
    end
    Rails.logger.warn("[SendBudget] hold_released school_id=#{school_id} hold_id=#{id} reason=#{reason} released_by=#{user&.id || 'operator'}")
    true
  end
end
