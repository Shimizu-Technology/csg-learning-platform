class CalendarSubscription < ApplicationRecord
  belongs_to :school
  belongs_to :user
  belongs_to :cohort, optional: true

  scope :active, -> { where(revoked_at: nil) }
  scope :learner, -> { where(cohort_id: nil) }

  self.filter_attributes += [ :token_digest ]

  # These callbacks join the caller's transaction. Account-blocking and school
  # access writers hold the same User row lock as issue and rotation.
  def self.revoke_all_for_user!(user_id)
    revoke!(active.where(user_id: user_id))
  end

  def self.revoke_for_school!(user_id:, school_id:)
    revoke!(active.where(user_id: user_id, school_id: school_id))
  end

  def self.revoke_for_cohort!(user_id:, school_id:, cohort_id:)
    revoke!(active.where(user_id: user_id, school_id: school_id, cohort_id: cohort_id))
  end

  # Active links in the selected school. While the school has calendar
  # subscriptions off, these are the paused links. Callers pass the request's
  # authorized SchoolContext.
  def self.active_for_school(context:)
    return none unless context

    context.scope(self).active
  end

  # Revokes every active link in a school when the platform owner turns
  # calendar subscriptions back on and chooses not to restore paused links.
  # Same fields as an individual revoke. Returns the number revoked.
  def self.revoke_paused_for_school!(context:)
    revoke!(active_for_school(context: context))
  end

  def self.revoke!(relation)
    now = Time.current
    relation.update_all(revoked_at: now, updated_at: now)
  end
  private_class_method :revoke!
end
