# What counts per learner and exercise across every thread, and never resets
# with New question (design note 10): the step-3 example budget, the digests
# of the errors the helper has read, the code shown for the reply check's
# cumulative limit, and when staff last reset the ladder. One row per learner,
# cohort and block. Only StudyHelper::TurnRecorder writes it, under the
# thread's lock. "Make a copy for this cohort" moves a cohort's counters with
# its threads and never resets them (CurriculumCopyForCohort).
class StudyHelperExerciseCounter < ApplicationRecord
  METADATA_RETENTION = 12.months
  EXAMPLE_BUDGET = 2
  READ_ERRORS_MAX = 50

  belongs_to :school
  belongs_to :cohort
  belongs_to :user
  belongs_to :curriculum
  belongs_to :content_block

  # Counters whose metadata hasn't expired; an expired counter reads as gone
  # before the purge deletes it.
  scope :unexpired, ->(now = Time.current) { where(arel_table[:metadata_expires_at].gt(now)) }

  def examples_left = [ EXAMPLE_BUDGET - examples_used, 0 ].max

  # Whether staff reset the ladder after `time`.
  def reset_since?(time) = ladder_reset_at.present? && ladder_reset_at > time
end
