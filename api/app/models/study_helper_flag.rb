# A flag on a study helper conversation, for staff to find it. This version
# raises reached_step_4 (the thread reached the hand-off step) and
# many_new_threads (the learner's third or later new thread on the exercise
# that school-local day), each at most once per thread, and blocked_reply
# once per model reply the learner never saw (blocked, malformed or
# discarded), on that reply's message. Only StudyHelper::TurnRecorder writes
# flags. A flag goes with its thread.
class StudyHelperFlag < ApplicationRecord
  METADATA_RETENTION = 12.months
  KINDS = %w[blocked_reply reached_step_4 repeated_answer_requests many_new_threads worrying ask_leon].freeze

  belongs_to :school
  belongs_to :thread, class_name: "StudyHelperThread", inverse_of: :flags
  belongs_to :turn, class_name: "StudyHelperTurn", optional: true
  belongs_to :message, class_name: "StudyHelperMessage", optional: true

  validates :kind, inclusion: { in: KINDS }
end
