class Channel < ApplicationRecord
  enum :visibility, { cohort: 0, staff_only: 1 }
  enum :status, { active: 0, archived: 1 }

  belongs_to :cohort, optional: true
  belongs_to :workspace
  has_many :messages, dependent: :destroy
  has_many :channel_read_states, dependent: :destroy
  has_many :message_preferences, as: :target, dependent: :destroy

  before_validation :sync_workspace_links
  around_save :inherit_workspace_school

  validate :preserve_school_ownership

  validates :name, presence: true, uniqueness: { scope: :workspace_id }
  validates :visibility, presence: true
  validates :status, presence: true
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  scope :ordered, -> { order(:position, :name) }

  def self.self_paced_peer_space_enabled?(cohort, school: nil)
    return false unless cohort&.self_paced?

    features = FeatureSwitches.for(cohort: cohort, school: school)
    features["class_channels"] == true && features["self_paced_peer_space"] == true
  end

  def self.visible_for(user, context: SchoolContext.current)
    return visible_for_school(user, context) if SchoolContext.enabled?
    return none unless user

    workspace_ids = Workspace.visible_for(user).select(:id)
    scope = active.where(workspace_id: workspace_ids)
    return scope if user.staff?

    school = FeatureSwitches.school(read_only: true)
    cohorts = user.accessible_cohorts.to_a
    disabled_ids = cohorts.select { |cohort| !FeatureSwitches.for(cohort: cohort, school: school)["class_channels"] }.map(&:id)
    scope = scope.where(cohort_id: nil).or(scope.where.not(cohort_id: disabled_ids)) if disabled_ids.any?
    paused_cohorts = user.enrollments.with_read_access.where(status: :paused).select(:cohort_id)
    scope = scope.where(cohort_id: nil).or(scope.where.not(cohort_id: paused_cohorts))
    visible = scope.where(visibility: visibilities[:cohort])
    active_cohort_ids = user.enrollments.active.pluck(:cohort_id).to_set
    enabled_self_paced_ids = cohorts.select do |cohort|
      self_paced_peer_space_enabled?(cohort, school: school) && active_cohort_ids.include?(cohort.id)
    end.map(&:id)
    hidden_self_paced = Cohort.where(course_delivery: "self_paced")
    hidden_self_paced = hidden_self_paced.where.not(id: enabled_self_paced_ids) if enabled_self_paced_ids.any?
    visible.where(cohort_id: nil)
      .or(visible.where.not(cohort_id: hidden_self_paced.select(:id)))
  end

  def self.visible_for_school(user, context)
    return none unless context&.for_user?(user)

    workspace_ids = Workspace.visible_for(user, context: context).select(:id)
    scope = context.scope(self).active.where(workspace_id: workspace_ids)
    return scope if context.staff?

    school = FeatureSwitches.for_setting(SchoolSetting.for_context(context))
    cohorts = context.accessible_cohorts(user).to_a
    disabled_ids = cohorts.select { |cohort| !FeatureSwitches.for(cohort: cohort, school: school)["class_channels"] }.map(&:id)
    scope = scope.where(cohort_id: nil).or(scope.where.not(cohort_id: disabled_ids)) if disabled_ids.any?
    paused_cohorts = context.enrollments_for(user).with_read_access.where(status: :paused).select(:cohort_id)
    scope = scope.where(cohort_id: nil).or(scope.where.not(cohort_id: paused_cohorts))
    visible = scope.where(visibility: visibilities[:cohort])
    active_cohort_ids = context.enrollments_for(user).active.pluck(:cohort_id).to_set
    enabled_self_paced_ids = cohorts.select do |cohort|
      self_paced_peer_space_enabled?(cohort, school: school) && active_cohort_ids.include?(cohort.id)
    end.map(&:id)
    hidden_self_paced = context.cohorts.where(course_delivery: "self_paced")
    hidden_self_paced = hidden_self_paced.where.not(id: enabled_self_paced_ids) if enabled_self_paced_ids.any?
    visible.where(cohort_id: nil)
      .or(visible.where.not(cohort_id: hidden_self_paced.select(:id)))
  end
  private_class_method :visible_for_school

  def learners_can_access?(school_features:)
    return false if staff_only?
    return true unless cohort

    features = FeatureSwitches.for(cohort: cohort, school: school_features)
    return false unless features["class_channels"] == true
    return false if cohort.self_paced? && features["self_paced_peer_space"] != true

    true
  end

  def visible_to?(user, context: SchoolContext.current)
    return false if context&.observer?

    return false unless user
    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && context.owns?(self)
      return false unless workspace.visible_to?(user, context: context)
      return false if workspace.paused_for?(user, context: context)
      return false if staff_only? && !context.staff?

      unless context.staff?
        school_features = FeatureSwitches.for_school_id(context.school_id)
        return false unless learners_can_access?(school_features: school_features)
        return false if cohort&.self_paced? && !context.enrollments_for(user).active.exists?(cohort_id: cohort.id)
      end

      return true
    end

    return false unless workspace.visible_to?(user)
    return false if !user.staff? && cohort && !FeatureSwitches.for(cohort: cohort)["class_channels"]
    return false if workspace.paused_for?(user)
    return false if staff_only? && !user.staff?
    if cohort&.self_paced? && !user.staff?
      return false unless self.class.self_paced_peer_space_enabled?(cohort)
      return false unless user.enrollments.active.exists?(cohort_id: cohort.id)
    end

    true
  end

  # Learners can post while their enrollment and support window are active.
  # For self-paced peer-space channels, support starts on first course open and
  # ends at support_expires_at; once support expires, the channel stays readable
  # until access_expires_at while posting stops cleanly.
  def can_post?(user, visible: nil, enrollment: :unloaded, context: SchoolContext.current)
    return false unless visible.nil? ? visible_to?(user, context: context) : visible
    return false if archived?
    return false if cohort&.completed? || cohort&.archived?

    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && context.owns?(self)
      return true unless cohort && context.student?

      active_enrollment = enrollment == :unloaded ? context.enrollments_for(user).active.find_by(cohort_id: cohort.id) : enrollment
      return false unless active_enrollment

      return active_enrollment.instructor_support_active?
    end

    return true unless cohort && user.student?

    active_enrollment = enrollment == :unloaded ? user.enrollments.active.find_by(cohort_id: cohort.id) : enrollment
    return false unless active_enrollment

    active_enrollment.instructor_support_active?
  end

  def post_disabled_reason(user, visible: nil, enrollment: :unloaded, context: SchoolContext.current)
    return nil if can_post?(user, visible: visible, enrollment: enrollment, context: context)
    return "This conversation is archived." if archived?
    return "This course has ended. Past messages remain readable." if cohort&.completed? || cohort&.archived?

    student_viewer = SchoolContext.enabled? ? context&.student? : user&.student?
    if cohort && student_viewer
      active_enrollment = if enrollment != :unloaded
        enrollment
      elsif SchoolContext.enabled?
        context.enrollments_for(user).active.find_by(cohort_id: cohort.id)
      else
        user.enrollments.active.find_by(cohort_id: cohort.id)
      end
      return "Posting is unavailable for your enrollment." unless active_enrollment

      if cohort.self_paced? && active_enrollment.support_expires_at.nil?
        return "Open Today or a lesson to start your course support period before posting."
      end

      return "Your support period has ended. Past messages remain readable." unless active_enrollment.instructor_support_active?
    end

    "You cannot post in this conversation."
  end

  def recipients(context: SchoolContext.current)
    if SchoolContext.enabled?
      sid = effective_school_id(context)
      return User.none unless sid && school_id == sid && workspace&.active? && workspace.school_id == sid

      school_features = FeatureSwitches.for_school_id(sid)
      if staff_only? || !learners_can_access?(school_features: school_features)
        return SchoolRecipients.cohort_staff(school: sid, cohort: cohort) if cohort

        return SchoolRecipients.internal(
          school: sid,
          users: workspace.recipient_users(context: context, school_features: school_features),
          roles: SchoolRecipients::STAFF_ROLES
        )
      end

      return workspace.recipient_users(context: context, school_features: school_features)
    end

    if staff_only?
      if cohort
        LegacyCsgMembership.cohort_staff_recipients(cohort)
      else
        LegacyCsgMembership.staff_recipients(workspace.recipient_users)
      end
    else
      workspace.recipient_users
    end
  end

  private

  def effective_school_id(context)
    context_sid = SchoolRecipients.school_id_for(context)
    record_sid = school_id || workspace&.school_id
    return nil if record_sid.present? && context_sid.present? && record_sid != context_sid

    record_sid || context_sid
  end

  def sync_workspace_links
    self[:cohort_id] ||= workspace&.cohort_id
    self.workspace ||= cohort&.workspace
  end

  def inherit_workspace_school
    return yield unless (new_record? || will_save_change_to_workspace_id?) && has_attribute?(:school_id) && school_id.nil?

    inherited_school = workspace.try(:school_id)
    return yield unless inherited_school

    self.school_id = inherited_school
    saved = yield
  ensure
    restore_school_id! if inherited_school && !saved
  end

  def preserve_school_ownership
    return unless persisted? && will_save_change_to_attribute?(:school_id)
    return if school_id_in_database.nil? && will_save_change_to_workspace_id? && school_id == workspace&.school_id

    errors.add(:school_id, "cannot be changed")
  end
end
