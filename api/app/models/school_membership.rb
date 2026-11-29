# A global person's role and state in one school (wave 1). A person has at
# most one membership per school, and may hold different roles in different
# schools. Check constraints hold role and state to the values below.
#
# Not yet used for authorization: users.role remains the live CSG role until
# the scoped authorization slice moves request checks onto memberships.
class SchoolMembership < ApplicationRecord
  ROLES = %w[student instructor admin].freeze
  STATES = %w[pending active paused revoked].freeze

  belongs_to :school
  belongs_to :user

  enum :role, ROLES.index_with(&:itself), validate: true
  enum :state, STATES.index_with(&:itself), validate: true

  validates :user_id, uniqueness: { scope: :school_id }
end
