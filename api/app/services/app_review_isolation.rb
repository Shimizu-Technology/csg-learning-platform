# Stable keys for the single Apple review sandbox. Keep these independent of
# display names and of the Clerk subject, which lives in ClerkIdentity.
module AppReviewIsolation
  KEY = "app-review-sandbox".freeze
  REVIEWER_LOCAL_ID = "app_review_sandbox".freeze
  STAFF_EMAIL = "codeschoolofguam@gmail.com".freeze

  def self.cohort?(cohort)
    cohort&.school_id == School::CSG_ID && cohort.public_slug == KEY && cohort.settings[KEY] == true
  end

  def self.reviewer?(user)
    user.clerk_id == REVIEWER_LOCAL_ID
  end

  def self.exclude_reviewer(people)
    people.where.not(clerk_id: REVIEWER_LOCAL_ID)
  end

  def self.staff
    LegacyCsgMembership.staff_recipients(User.not_archived)
      .where("LOWER(users.email) = ?", STAFF_EMAIL)
  end
end
