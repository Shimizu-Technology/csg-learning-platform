# A flag on a study helper conversation, for staff to find it. This version
# raises reached_step_4 (the thread reached the hand-off step) and
# many_new_threads (the learner's third or later new thread on the exercise
# that school-local day), each at most once per thread, blocked_reply once
# per model reply the learner never saw (blocked, malformed or discarded), on
# that reply's message, worrying once per worrying turn, and ask_leon once
# per thread and help request or course-question DM the learner sent it to.
# StudyHelper::TurnRecorder writes the turn's flags, StudyHelper::AskLeon the
# help-request ones, and MessageCreation the DM ones. A flag goes with its
# thread; a deleted help request or DM leaves its flag with a null reference.
#
# A worrying flag also carries Leon's alert (design note G5): in_app_only
# when the learner's 12-hour alert window was already claimed, otherwise
# pending until StudyHelper::AlertDelivery, its only sender, settles it as
# delivered or failed. Every other kind's alert_state is none. The push
# columns list the notification ids each push provider was attempted for,
# so each provider pushes at most once. Nothing here holds message text.
class StudyHelperFlag < ApplicationRecord
  METADATA_RETENTION = 12.months
  KINDS = %w[blocked_reply reached_step_4 repeated_answer_requests many_new_threads worrying ask_leon].freeze
  ALERT_STATES = %w[none in_app_only pending delivered failed].freeze

  belongs_to :school
  belongs_to :thread, class_name: "StudyHelperThread", inverse_of: :flags
  belongs_to :turn, class_name: "StudyHelperTurn", optional: true
  belongs_to :message, class_name: "StudyHelperMessage", optional: true
  belongs_to :help_request, optional: true
  belongs_to :dm_message, class_name: "Message", optional: true
  has_many :notifications, as: :notifiable

  validates :kind, inclusion: { in: KINDS }
  validates :alert_state, inclusion: { in: ALERT_STATES }

  scope :alert_due, ->(now) { where(alert_state: "pending").where(alert_next_attempt_at: ..now) }
  # Flags whose metadata hasn't expired; an expired flag reads as gone.
  scope :live, ->(now = Time.current) { where(arel_table[:metadata_expires_at].gt(now)) }

  def worrying? = kind == "worrying"

  # The notification ids a push provider has been attempted for.
  def push_attempted?(notification_id)
    [ web_push_attempted_notification_ids, expo_push_attempted_notification_ids ].all? do |ids|
      Array(ids).map(&:to_i).include?(notification_id)
    end
  end
end
