# A learner accepted one version of the study helper's first-use disclosure
# at one school. A new disclosure version means a new acceptance.
class StudyHelperDisclosureAck < ApplicationRecord
  belongs_to :school
  belongs_to :user

  validates :disclosure_version, presence: true

  def self.acknowledged?(school_id:, user_id:, version: StudyHelper::Disclosure::VERSION)
    exists?(school_id: school_id, user_id: user_id, disclosure_version: version)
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
