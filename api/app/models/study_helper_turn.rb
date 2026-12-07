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

  def terminal? = TERMINAL_STATUSES.include?(status)
  def in_progress? = status == "in_progress"
  def live?(now = Time.current) = in_progress? && now < deadline_at

  # The status the learner is shown. A turn still active past its deadline
  # can no longer save a reply (the commit checks the deadline), so it reads
  # as interrupted until the learner's next send ends it for good.
  def learner_status(now = Time.current)
    ACTIVE_STATUSES.include?(status) && now >= deadline_at ? "interrupted" : status
  end
end
