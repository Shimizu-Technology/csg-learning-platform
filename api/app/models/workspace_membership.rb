class WorkspaceMembership < ApplicationRecord
  attr_readonly :school_id

  enum :role, { member: 0, manager: 1 }

  belongs_to :workspace
  belongs_to :user

  validates :user_id, uniqueness: { scope: :workspace_id }
end
