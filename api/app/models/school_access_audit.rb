class SchoolAccessAudit < ApplicationRecord
  belongs_to :actor, class_name: "User"
  belongs_to :school
  belongs_to :cohort

  def readonly? = persisted?
end
