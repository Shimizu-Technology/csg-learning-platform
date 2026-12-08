# A message in a study helper thread: the student's message or the helper's
# reply, with the full version set it ran under and the payload screen's
# redaction reasons and positions (never the redacted text itself). body and
# code_card are content and expire at content_expires_at; everything else is
# metadata and goes with the thread.
class StudyHelperMessage < ApplicationRecord
  CONTENT_RETENTION = 90.days
  KINDS = %w[
    student reply corrective fallback worrying_fixed blocked malformed discarded_worrying suppressed discarded_late
  ].freeze
  VISIBILITIES = %w[student staff_only].freeze
  # How staff see a model reply the learner never saw.
  NEVER_SHOWN_LABEL = "Blocked: never shown to the student".freeze

  belongs_to :school
  belongs_to :thread, class_name: "StudyHelperThread", inverse_of: :messages
  belongs_to :turn, class_name: "StudyHelperTurn", optional: true

  validates :role, inclusion: { in: %w[student assistant] }
  validates :visibility, inclusion: { in: VISIBILITIES }
  validates :kind, inclusion: { in: KINDS }

  scope :learner_visible, -> { where(visibility: "student") }

  # Creates the rows with the Active Record log silenced below error. With
  # prepared statements off (the transaction pooler in production), the SQL
  # log writes values inline, where filter_parameters can't reach them, so
  # message text would reach the logs at debug level. Returns the records.
  def self.create_quietly!(rows)
    return rows.map { |row| create!(row) } unless logger.respond_to?(:silence)

    logger.silence { rows.map { |row| create!(row) } }
  end

  # The flags a helper reply came back with (StudyHelper::ReplyFormat):
  # { "worrying" => true/false, "answer_request" => true/false }, kept in
  # check_outcome. Nil on a student message and a reply without its
  # structure.
  def reply_flags
    flags = check_outcome["flags"]
    flags.is_a?(Hash) ? flags : nil
  end

  def worrying? = reply_flags&.fetch("worrying", false) == true

  # NEVER_SHOWN_LABEL for a staff-only model reply, nil for anything the
  # learner saw and for the student's own message.
  def staff_label
    NEVER_SHOWN_LABEL if role == "assistant" && visibility == "staff_only"
  end

  def answer_request? = reply_flags&.fetch("answer_request", false) == true

  def content_expired?(now = Time.current)
    content_expires_at <= now
  end
end
