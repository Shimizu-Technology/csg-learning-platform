# The platform owner's weekly review of one study helper conversation (spec
# story 53, design note section 12). StudyHelper::WeeklyReview samples
# conversations into a review week (a row with no verdict) and marks them
# Fine or Problem with an optional short note. A thread is in a week's review
# at most once. Only StudyHelper::WeeklyReview writes these rows; the purgers
# null the note at content_expires_at and delete the row at
# metadata_expires_at. A mark goes with its thread.
#
# The note is content: it can quote the learner. It is never logged, never
# in an audit row, and its writes run with the SQL log silenced when
# prepared statements are off (the transaction pooler), where values are
# written into the SQL inline.
class StudyHelperReviewMark < ApplicationRecord
  CONTENT_RETENTION = 90.days
  METADATA_RETENTION = 12.months
  VERDICTS = %w[fine problem].freeze
  NOTE_LIMIT = 500

  belongs_to :school
  belongs_to :thread, class_name: "StudyHelperThread", inverse_of: :review_marks
  belongs_to :reviewer, class_name: "User", foreign_key: :reviewer_user_id, optional: true

  validates :verdict, inclusion: { in: VERDICTS }, allow_nil: true
  validates :note, length: { maximum: NOTE_LIMIT }, allow_nil: true

  around_save :silence_unprepared_note_sql, if: :will_save_change_to_note?

  # Rows whose metadata hasn't expired; an expired mark reads as gone before
  # the purge deletes it.
  scope :live, ->(now = Time.current) { where(arel_table[:metadata_expires_at].gt(now)) }
  scope :marked, -> { where.not(verdict: nil) }
  scope :problems, -> { where(verdict: "problem") }

  def marked? = verdict.present?

  # The note while it is kept, nil once its content has expired.
  def live_note(now = Time.current)
    note if content_expires_at > now
  end

  private

  def silence_unprepared_note_sql
    logger = self.class.logger
    return yield if !logger || !logger.respond_to?(:silence) || self.class.with_connection(&:prepared_statements?)

    logger.silence { yield }
  end
end
