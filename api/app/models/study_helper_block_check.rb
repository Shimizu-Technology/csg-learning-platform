# A study helper check of one exercise block under one version set, for the
# block's protected text as fingerprinted (StudyHelper::BlockFingerprint).
# kind gate_fixture: a fixture exercise of a gate record, written with it.
# kind block_check: a block check of any other Hints on exercise.
# A pass counts only while the block's current fingerprint matches.
class StudyHelperBlockCheck < ApplicationRecord
  KINDS = %w[block_check gate_fixture].freeze

  belongs_to :school
  belongs_to :curriculum
  belongs_to :content_block
  belongs_to :gate_record, class_name: "StudyHelperGateRecord", optional: true, inverse_of: :fixtures
  belongs_to :recorded_by_user, class_name: "User", optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :version_set_digest, :fingerprint, presence: true, format: { with: StudyHelper::BlockFingerprint::FORMAT }
  validates :fingerprint_version, numericality: { only_integer: true, greater_than: 0 }
  validates :passed, inclusion: { in: [ true, false ] }
  validates :recorded_at, presence: true
end
