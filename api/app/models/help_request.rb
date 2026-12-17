class HelpRequest < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :cohort

  enum :context_type, { lesson: 0, exercise: 1, recording: 2 }, prefix: true
  enum :context_source, { primary: 0, legacy: 1 }, prefix: true
  enum :category, { concept: 0, technical: 1, instructions: 2, feedback: 3, other: 4 }, prefix: true
  enum :urgency, { normal: 0, urgent: 1 }, prefix: true
  enum :status, { open: 0, acknowledged: 1, resolved: 2, canceled: 3 }, prefix: true

  belongs_to :student, class_name: "User"
  belongs_to :cohort
  belongs_to :owner, class_name: "User", optional: true
  has_many :notifications, as: :notifiable, dependent: :destroy
  has_many :interventions, dependent: :nullify
  has_many :replies, -> { thread_order }, class_name: "HelpRequestReply", dependent: :delete_all, inverse_of: :help_request

  scope :active_queue, -> { where(status: %i[open acknowledged]) }
  scope :queue_order, -> { order(urgency: :desc, created_at: :asc) }
  scope :recent_first, -> { order(created_at: :desc) }

  validates :context_id, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :context_type, :context_source, :category, :urgency, :status, presence: true
  validates :context_label, presence: true, length: { maximum: 200 }
  validates :context_path, presence: true, length: { maximum: 500 }
  validates :message, presence: true, length: { maximum: 2_000 }
  normalizes :staff_response, with: ->(response) { MarkdownText.normalize(response) }

  validates :staff_response, length: { maximum: 2_000 }, allow_blank: true
  validates :owner, :acknowledged_at, presence: true, if: -> { status_acknowledged? || status_resolved? }
  validates :staff_response, :resolved_at, presence: true, if: :status_resolved?
  validates :canceled_at, presence: true, if: :status_canceled?
  validate :student_role
  validate :owner_role, if: -> { !SchoolContext.enabled? || will_save_change_to_owner_id? }
  validate :student_belongs_to_cohort
  validate :legacy_only_for_recordings

  def acknowledge!(staff)
    with_lock do
      return false unless status_open?

      update!(status: :acknowledged, owner: staff, acknowledged_at: acknowledged_at || Time.current)
    end
    true
  end

  # Reply & resolve: the reply is saved with the resolution, in one lock.
  def resolve!(staff, response: nil)
    reply!(staff, body: response, resolve: true)
  end

  # A staff reply (U-4.7). Without `resolve` the request stays active: an open
  # request becomes acknowledged by the replier, an acknowledged one keeps its
  # status. Returns the saved reply, or false when the request is no longer
  # active. Callers notify the learner after this returns (after commit).
  #
  # `client_request_id` makes a retry safe: under the row lock, a reply this
  # author already saved with the same id is returned (marked `replayed`)
  # instead of a second one, even after that first reply resolved the request.
  def reply!(staff, body:, resolve: false, client_request_id: nil, agent_posting_token: nil)
    text = MarkdownText.trim_blank_lines(body)
    with_lock do
      if client_request_id && (earlier = replies.find_by(author_id: staff.id, client_request_id: client_request_id))
        earlier.replayed = true
        return earlier
      end
      return false unless status_open? || status_acknowledged?

      now = Time.current
      reply = replies.create!(author: staff, body: text, resolved_request: resolve, client_request_id: client_request_id)
      attributes = { owner: staff, acknowledged_at: acknowledged_at || now, staff_response: reply.body }
      attributes.merge!(status: :resolved, resolved_at: now) if resolve
      attributes[:status] = :acknowledged if status_open? && !resolve
      update!(attributes)
      if agent_posting_token
        ActivityEvent.record!(
          event_type: "help_request_replied",
          actor: staff,
          subject_user: student,
          cohort: cohort,
          record: reply,
          agent_posting_token: agent_posting_token
        )
      end
      reply
    end
  end

  # The learner's follow-up in the thread, before or after staff replied (more
  # detail or an error message while they wait, or an answer to a staff
  # question). It never changes the status, owner or `staff_response`; staff
  # are notified by the caller after commit. Returns the saved reply, or false
  # when the request is no longer active.
  def follow_up!(student, body:, client_request_id: nil)
    text = MarkdownText.trim_blank_lines(body)
    with_lock do
      if client_request_id && (earlier = replies.find_by(author_id: student.id, client_request_id: client_request_id))
        earlier.replayed = true
        return earlier
      end
      return false unless status_open? || status_acknowledged?

      reply = replies.create!(author: student, body: text, client_request_id: client_request_id)
      touch
      reply
    end
  end

  def cancel!
    with_lock do
      return false unless status_open? || status_acknowledged?

      update!(status: :canceled, canceled_at: Time.current)
    end
    true
  end

  private

  def student_role
    return unless student

    allowed = SchoolContext.enabled? ? SupportStaffAccess.student_in_school?(student, school_id: school_id || cohort&.school_id) : student.student?
    errors.add(:student, "must be a student") unless allowed
  end

  def owner_role
    return unless owner

    allowed = SchoolContext.enabled? ? SupportStaffAccess.staff_in_school?(owner, school_id: school_id || cohort&.school_id) : owner.staff?
    errors.add(:owner, "must be staff") unless allowed
  end

  def student_belongs_to_cohort
    return unless student && cohort

    enrollments = student.enrollments.where(cohort: cohort)
    enrollments = enrollments.where(school_id: school_id || cohort.school_id) if SchoolContext.enabled? && (school_id || cohort.school_id)
    return if enrollments.exists?

    errors.add(:cohort, "must include the student")
  end

  def legacy_only_for_recordings
    return unless context_source_legacy? && !context_type_recording?

    errors.add(:context_source, "legacy is only valid for recordings")
  end
end
