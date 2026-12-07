# A learner accepted one version of the study helper's first-use disclosure
# at one school. A new disclosure version means a new acceptance.
class StudyHelperDisclosureAck < ApplicationRecord
  belongs_to :school
  belongs_to :user

  validates :disclosure_version, presence: true

  def self.acknowledged?(school_id:, user_id:, version: StudyHelper::Disclosure::VERSION)
    exists?(school_id: school_id, user_id: user_id, disclosure_version: version)
  end

  # The id of the learner's acceptance of this version, or nil. A send keeps it
  # so admission can tell the acceptance it checked is still there.
  def self.acknowledgement_id(school_id:, user_id:, version: StudyHelper::Disclosure::VERSION)
    where(school_id: school_id, user_id: user_id, disclosure_version: version).pick(:id)
  end

  # Idempotent: a second acceptance of the same version keeps the first time.
  def self.acknowledge!(school_id:, user_id:, version: StudyHelper::Disclosure::VERSION, now: Time.current)
    insert_all(
      [ { school_id: school_id, user_id: user_id, disclosure_version: version, acknowledged_at: now } ],
      unique_by: :idx_study_helper_disclosure_acks_learner_version
    )
    find_by!(school_id: school_id, user_id: user_id, disclosure_version: version)
  end
end
