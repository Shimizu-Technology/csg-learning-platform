# A staff attestation, per learner per school, that the learner is ready for
# the study helper: "adult" or "13-17, family notified on <date>". No age,
# birth date or ID is stored, and there is no under-13 value. Clearing the
# readiness deletes the row.
class StudyHelperReadiness < ApplicationRecord
  self.table_name = "study_helper_readiness"

  STATUSES = %w[adult minor_family_notified].freeze
  FEATURE_KEY = "study_helper".freeze

  belongs_to :school
  belongs_to :user
  belongs_to :set_by_user, class_name: "User", optional: true

  validates :status, inclusion: { in: STATUSES }
  validates :user_id, uniqueness: { scope: :school_id }
  validates :family_notified_on, presence: true, if: -> { status == "minor_family_notified" }
  validates :family_notified_on, absence: true, unless: -> { status == "minor_family_notified" }

  # Readiness rows for these learners at one school, keyed by user id.
  def self.index_for(school_id:, user_ids:)
    return {} if school_id.nil?

    where(school_id: school_id, user_id: user_ids).index_by(&:user_id)
  end

  # Sets the learner's readiness at the school. Lock order school -> row, the
  # same as learner exclusions, so two staff writing at once run one after the
  # other. Audits readiness_set only when the status or date changes.
  def self.set!(school_id:, user_id:, status:, family_notified_on:, actor:, cohort: nil, now: Time.current)
    transaction do
      School.lock("FOR NO KEY UPDATE").find(school_id)
      record = lock("FOR UPDATE").find_by(school_id: school_id, user_id: user_id)
      previous_status = record&.status
      next record if record && record.status == status && record.family_notified_on == family_notified_on

      record ||= new(school_id: school_id, user_id: user_id)
      record.update!(status: status, family_notified_on: family_notified_on, set_by_user_id: actor.id)
      audit!("readiness_set", record, actor: actor, cohort: cohort, now: now, payload_meta: {
        "status" => status,
        "previous_status" => previous_status,
        "family_notified_on" => family_notified_on&.iso8601
      })
      record
    end
  end

  # Clears the learner's readiness at the school by deleting the row. Audits
  # readiness_cleared only when a row existed.
  def self.clear!(school_id:, user_id:, actor:, cohort: nil, now: Time.current)
    transaction do
      School.lock("FOR NO KEY UPDATE").find(school_id)
      record = lock("FOR UPDATE").find_by(school_id: school_id, user_id: user_id)
      next false unless record

      record.destroy!
      audit!("readiness_cleared", record, actor: actor, cohort: cohort, now: now, payload_meta: {
        "reason" => "cleared",
        "previous_status" => record.status
      })
      true
    end
  end

  def self.audit!(event_type, record, actor:, cohort:, now:, payload_meta:)
    AiAuditEvent.create!(
      school_id: record.school_id,
      feature_key: FEATURE_KEY,
      event_type: event_type,
      actor_user_id: actor.id,
      subject_user_id: record.user_id,
      cohort_id: cohort&.id,
      payload_meta: payload_meta,
      expires_at: now + AiAuditEvent::DEFAULT_RETENTION,
      created_at: now
    )
  end
  private_class_method :audit!

  def roster_json
    { status: status, family_notified_on: family_notified_on&.iso8601 }
  end
end
