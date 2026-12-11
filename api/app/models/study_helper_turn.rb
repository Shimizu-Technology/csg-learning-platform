# One Send from the panel, keyed by the panel's client_request_id. Its
# envelope_id is the turn envelope id of its spend claims, so the claims are
# found by turn, never stored on it. A turn starts `received`, becomes `in_progress` once it
# may spend, and ends in exactly one terminal status (design note 5.5). Only
# `completed` showed the learner a reply.
# block_fingerprint holds the turn digest of the block copy its payload and
# reply check read (StudyHelper::BlockSnapshot.digest): the title, visible
# text, starter code, solution and protected text. It is not the
# BlockFingerprint that gates and block checks store.
class StudyHelperTurn < ApplicationRecord
  METADATA_RETENTION = 12.months
  ACTIVE_STATUSES = %w[received in_progress].freeze
  TERMINAL_STATUSES = %w[
    completed worrying screen_blocked too_long burst_limited another_in_flight limit_reached busy
    budget_stop unavailable provider_failed interrupted discarded_late
  ].freeze
  STATUSES = (ACTIVE_STATUSES + TERMINAL_STATUSES).freeze
  CLIENT_REQUEST_ID_MAX = 64

  belongs_to :school
  belongs_to :user
  belongs_to :cohort
  belongs_to :thread, class_name: "StudyHelperThread", optional: true, inverse_of: :turns
  has_many :messages, class_name: "StudyHelperMessage", foreign_key: :turn_id, inverse_of: :turn

  validates :status, inclusion: { in: STATUSES }

  # Turns whose metadata hasn't expired; an expired turn reads as gone before
  # the purge deletes it.
  scope :live, ->(now = Time.current) { where(arel_table[:metadata_expires_at].gt(now)) }

  def terminal? = TERMINAL_STATUSES.include?(status)
  def in_progress? = status == "in_progress"
  def live?(now = Time.current) = in_progress? && now < deadline_at

  # The status the learner is shown. A turn still active past its deadline
  # can no longer save a reply (the commit checks the deadline), so it reads
  # as interrupted until the learner's next send ends it for good.
  def learner_status(now = Time.current)
    ACTIVE_STATUSES.include?(status) && now >= deadline_at ? "interrupted" : status
  end

  # The turn as a readback should report it. A turn that reads as active past
  # its deadline may belong to a commit that passed its last deadline check
  # and is still writing the reply, holding this row's lock (TurnRecorder):
  # wait for that lock and read the turn again, so a reply the commit saves
  # reads as completed and the panel doesn't stop polling on interrupted.
  # Takes no other lock, so it can't deadlock with the recorder. Nil when the
  # turn is gone (an operator purge).
  def settled_for_read(now = Time.current)
    return self unless learner_status(now) == "interrupted" && ACTIVE_STATUSES.include?(status)

    self.class.transaction { self.class.lock.find_by(id: id) }
  end
end
