class InterventionNote < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :intervention

  belongs_to :intervention
  belongs_to :author, class_name: "User"

  validates :body, presence: true, length: { maximum: 4_000 }
  validates :author, staff_role: true
end
