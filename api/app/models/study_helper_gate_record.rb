# A course's study helper gate record: the version set that passed the launch
# gate for this curriculum, the gate report (counts and denominators), and the
# owner's approval time. The fingerprints of the fixture exercises it covered
# are its gate_fixture rows in study_helper_block_checks. Only the owner
# records one (StudyHelperGateRecording), and a course is served only under a
# version set that has one (current?). Rows are not edited: a new version set
# needs a new record.
class StudyHelperGateRecord < ApplicationRecord
  belongs_to :school
  belongs_to :curriculum
  belongs_to :recorded_by_user, class_name: "User", optional: true
  has_many :fixtures, -> { where(kind: "gate_fixture").order(:content_block_id) },
    class_name: "StudyHelperBlockCheck", foreign_key: :gate_record_id, inverse_of: :gate_record

  validates :version_set_digest, presence: true, format: { with: StudyHelper::BlockFingerprint::FORMAT }
  validates :approved_at, presence: true
  validate :curriculum_belongs_to_school

  scope :for_version_set, ->(version_set) { where(version_set_digest: StudyHelper::VersionSet.digest(version_set)) }

  # Whether the course has a gate record for this version set (by default the
  # one this server runs).
  def self.current?(curriculum, version_set: StudyHelper::VersionSet.current)
    return false unless curriculum&.school_id

    where(school_id: curriculum.school_id, curriculum_id: curriculum.id).for_version_set(version_set).exists?
  end

  def current?(version_set: StudyHelper::VersionSet.current)
    version_set_digest == StudyHelper::VersionSet.digest(version_set)
  end

  private

  def curriculum_belongs_to_school
    return if curriculum_id.nil? || school_id.nil?
    return if curriculum&.school_id == school_id

    errors.add(:curriculum, "must belong to the same school")
  end
end
