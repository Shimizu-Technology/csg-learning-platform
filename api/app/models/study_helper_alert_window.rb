# The 12-hour alert limit for worrying messages (design note G5): one row per
# learner and school, holding when that learner's last push and email alert
# was claimed and for which flag. Only StudyHelper::WorryingAlert claims it,
# with one conditional upsert, so two matches at once can't both claim it.
# Delivery state lives on the flag. The row says nothing about what was
# written.
class StudyHelperAlertWindow < ApplicationRecord
  RETENTION = 24.hours

  belongs_to :school
  belongs_to :user
  belongs_to :last_flag, class_name: "StudyHelperFlag", optional: true
end
