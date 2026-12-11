# One study helper conversation: a learner, their cohort and one exercise
# block. Only StudyHelper::TurnRecorder writes threads and their messages.
# A thread stays staff-only (learner_visible false) until a message the
# learner sees lands in it. "Make a copy for this cohort" moves a cohort's
# threads to the copy's block and curriculum ids (CurriculumCopyForCohort).
class StudyHelperThread < ApplicationRecord
  METADATA_RETENTION = 12.months

  belongs_to :school
  belongs_to :cohort
  belongs_to :user
  belongs_to :curriculum
  belongs_to :content_block
  has_many :messages, -> { order(:id) }, class_name: "StudyHelperMessage", foreign_key: :thread_id, inverse_of: :thread
  has_many :turns, class_name: "StudyHelperTurn", foreign_key: :thread_id, inverse_of: :thread
  has_many :flags, class_name: "StudyHelperFlag", foreign_key: :thread_id, inverse_of: :thread
  has_many :review_marks, class_name: "StudyHelperReviewMark", foreign_key: :thread_id, inverse_of: :thread

  scope :learner_visible, -> { where(learner_visible: true) }
  # Threads whose metadata hasn't expired: an expired thread reads as gone
  # before the purge deletes it.
  scope :live, ->(now = Time.current) { where(arel_table[:metadata_expires_at].gt(now)) }
end
