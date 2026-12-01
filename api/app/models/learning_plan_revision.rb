class LearningPlanRevision < ApplicationRecord
  include LearnerWorkOwnership
  learner_work_owned_by :learning_plan

  belongs_to :learning_plan
  belongs_to :author, class_name: "User"
end
