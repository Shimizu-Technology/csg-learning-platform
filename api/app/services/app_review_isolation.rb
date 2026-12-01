# Stable keys for the single Apple review sandbox. Keep these independent of
# display names and of the Clerk subject, which lives in ClerkIdentity.
module AppReviewIsolation
  KEY = "app-review-sandbox".freeze
  REVIEWER_LOCAL_ID = "app_review_sandbox".freeze

  def self.cohort?(cohort)
    return false unless cohort&.public_slug == KEY && cohort.settings[KEY] == true

    !cohort.has_attribute?(:school_id) || cohort.school_id == School::CSG_ID
  end

  def self.reviewer?(user)
    user.clerk_id == REVIEWER_LOCAL_ID
  end

  def self.exclude_reviewer(people)
    people.where.not(clerk_id: REVIEWER_LOCAL_ID)
  end

  def self.staff
    return SchoolRecipients.admins(school: School::CSG_ID) if SchoolContext.enabled?

    LegacyCsgMembership.staff_recipients(LegacyCsgMembership.roster(User.not_archived), roles: :admin)
  end
end
