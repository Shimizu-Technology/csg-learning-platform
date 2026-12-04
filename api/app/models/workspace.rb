require "securerandom"

class Workspace < ApplicationRecord
  include LegacyCsgOwned

  attr_readonly :school_id

  enum :workspace_type, { cohort: 0, community: 1 }
  enum :status, { active: 0, archived: 1 }

  belongs_to :cohort, optional: true
  has_many :workspace_memberships, dependent: :destroy
  has_many :users, through: :workspace_memberships
  has_many :channels, dependent: :destroy
  has_many :direct_conversations, dependent: :destroy

  validates :name, presence: true
  validates :slug, presence: true, uniqueness: true
  validates :cohort_id, uniqueness: true, allow_nil: true
  validates :workspace_type, presence: true
  validates :status, presence: true
  validate :cohort_matches_workspace_type

  scope :ordered, -> { order(:name) }

  def self.visible_for(user, context: SchoolContext.current)
    return visible_for_school(user, context) if SchoolContext.enabled?

    return none unless user && !user.archived?

    visible = active.legacy_csg.where(cohort_id: nil).or(active.legacy_csg.where(cohort_id: Cohort.legacy_csg.select(:id)))
    if user.staff?
      return visible.includes(:cohort) if user.admin?

      cohort_scope = visible.where(cohort_id: user.cohort_instructor_assignments.select(:cohort_id))
      community_scope = visible.community.where(id: user.workspace_memberships.select(:workspace_id))
      return cohort_scope.or(community_scope).includes(:cohort)
    end

    enrollment_scope = where(cohort_id: user.enrollments.with_read_access.select(:cohort_id))
    membership_scope = community.joins(:workspace_memberships).where(workspace_memberships: { user_id: user.id })

    visible.where(id: enrollment_scope.select(:id)).or(visible.where(id: membership_scope.select(:id))).distinct
  end

  def self.visible_for_school(user, context)
    return none unless context&.for_user?(user) && !context.observer?

    visible = context.scope(self).active
    cohort_scope = visible.where(cohort_id: context.accessible_cohorts(user).select(:id))
    community_scope = visible.community
    unless context.admin?
      community_scope = community_scope.where(id: context.scope(user.workspace_memberships).select(:workspace_id))
    end
    cohort_scope.or(community_scope).includes(:cohort)
  end
  private_class_method :visible_for_school

  def visible_to?(user, context: SchoolContext.current)
    return false unless user && !user.archived? && active?
    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && !context.observer? && context.owns?(self)
      return context.can_access_cohort?(user, cohort) if cohort?
      return context.admin? || context.scope(workspace_memberships).exists?(user_id: user.id)
    end

    return false unless legacy_csg?
    return user.can_access_cohort?(cohort) if cohort?
    return true if user.admin?

    workspace_memberships.exists?(user_id: user.id)
  end

  # Set-based counterpart of visible_to? for school message fan-out.
  def school_visible_recipient_users
    return User.none unless active? && school_id

    admins = SchoolRecipients.admins(school: school_id)
    if cohort?
      return User.none unless cohort&.school_id == school_id && Curriculum.exists?(id: cohort.curriculum_id, school_id: school_id)

      students = SchoolRecipients.internal(school: school_id, roles: %w[student],
        users: cohort.enrollments.where(school_id: school_id).with_read_access.select(:user_id))
      return SchoolRecipients.cohort_staff(school: school_id, cohort: cohort).or(students)
    end

    admins.or(SchoolRecipients.internal(school: school_id, users: workspace_memberships.where(school_id: school_id).select(:user_id)))
  end

  def channels_manageable_by?(user, context: SchoolContext.current)
    return false unless user && !user.archived? && active?
    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && context.owns?(self)

      return community? ? context.admin? : user.can_teach_cohort?(cohort, context: context)
    end

    return false unless legacy_csg?

    community? ? user.admin? : user.can_teach_cohort?(cohort)
  end

  def paused_for?(user, context: SchoolContext.current)
    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && context.owns?(self)

      return cohort? && context.student? && context.enrollments_for(user).with_read_access.where(status: :paused).exists?(cohort_id: cohort_id)
    end

    cohort? && SchoolContext.role_for(user) == "student" && user.enrollments.with_read_access.where(status: :paused).exists?(cohort_id: cohort_id)
  end

  def available_users_for(current_user, context: SchoolContext.current)
    scope = if AppReviewIsolation.cohort?(cohort) && AppReviewIsolation.staff.exists?(id: current_user.id)
      User.not_archived.where(clerk_id: AppReviewIsolation::REVIEWER_LOCAL_ID, id: cohort.enrollments.active.select(:user_id))
    else
      available_users_scope(current_user, context: context).where.not(id: current_user.id)
    end
    return scope unless paused_for?(current_user, context: context)

    if SchoolContext.enabled?
      SchoolRecipients.internal(school: effective_school_id(context), users: scope, roles: SchoolRecipients::STAFF_ROLES)
    else
      LegacyCsgMembership.with_role(scope, %i[instructor admin])
    end
  end

  # People this user can open a direct conversation with now: the available
  # people, minus anyone they block or who blocks them. The direct-message
  # directory and learner pages' message actions (StaffContact) both read it.
  def messageable_users_for(current_user, context: SchoolContext.current)
    available_users_for(current_user, context: context).where.not(id: current_user.blocked_relationship_user_ids)
  end

  def recipient_users(context: SchoolContext.current, school_features: nil)
    if SchoolContext.enabled?
      sid = effective_school_id(context)
      return User.none unless sid

      resolved_features = school_features || FeatureSwitches.for_school_id(sid)
      if cohort&.self_paced? && Channel.self_paced_peer_space_enabled?(cohort, school: resolved_features)
        return SchoolRecipients.cohort(school: sid, cohort: cohort)
          .or(SchoolRecipients.cohort_staff(school: sid, cohort: cohort))
          .distinct.order(:first_name, :last_name, :email)
      end

      return available_users_scope(nil, context: context)
    end

    if cohort&.self_paced? && Channel.self_paced_peer_space_enabled?(cohort)
      student_ids = cohort.enrollments.active.select(:user_id)
      return User.not_archived.where(id: student_ids)
        .or(directory_admins)
        .or(User.not_archived.where(id: cohort.cohort_instructor_assignments.select(:user_id)))
        .distinct.order(:first_name, :last_name, :email)
    end

    available_users_scope(nil)
  end

  def ensure_default_channels!
    return if AppReviewIsolation.cohort?(cohort)

    brand_name = if SchoolContext.enabled? && school_id.present? && school_id != School::CSG_ID
      SchoolBranding.for_school(School.find_by(id: school_id)).name
    else
      SchoolBrand.current.name
    end

    default_name, default_description =
      if cohort?
        if cohort&.alumni?
          [ "Alumni Chat", "Ongoing discussion and support for #{brand_name} alumni." ]
        else
          [ "Class Chat", "General class discussion for this cohort." ]
        end
      else
        [ "General", "General discussion for this workspace." ]
      end

    channels.find_or_create_by!(name: default_name) do |channel|
      channel.school_id = school_id if (SchoolContext.enabled? || !legacy_csg?) && school_id.present?
      channel.cohort_id = cohort_id
      channel.description = default_description
      channel.visibility = :cohort
      channel.status = :active
      channel.position = 0
    end
  end

  def self.find_or_create_for_cohort!(cohort, context: nil, default_channels: true)
    context_sid = SchoolRecipients.school_id_for(context)
    raise SchoolContext::Denied if context_sid && cohort.school_id != context_sid

    enforce_school = context_sid || SchoolContext.enabled?
    sid = cohort.school_id if enforce_school || !cohort.legacy_csg?
    if enforce_school && sid
      # Serialize provisioning with channel and DM requests and the backfill.
      return cohort.with_lock("FOR NO KEY UPDATE") do
        workspace = cohort.workspace || create_cohort_workspace!(cohort, sid, default_channels: default_channels)
        raise SchoolContext::Denied unless workspace.school_id == sid

        cohort.association(:workspace).target = workspace
        workspace
      end
    end

    workspace = cohort.workspace || create_cohort_workspace!(cohort, sid, default_channels: default_channels)
    cohort.association(:workspace).target = workspace
    workspace
  rescue ActiveRecord::RecordNotUnique
    workspace = cohort.reload.workspace
    raise unless workspace
    raise SchoolContext::Denied if enforce_school && sid && workspace.school_id != sid

    workspace
  end

  def self.create_cohort_workspace!(cohort, sid, default_channels: true)
    transaction(requires_new: true) do
      attributes = {
        cohort: cohort,
        name: cohort.name,
        slug: "#{cohort.name.to_s.parameterize.presence || 'workspace'}-#{cohort.id}",
        workspace_type: :cohort,
        status: cohort.archived? ? :archived : :active,
        description: "Workspace for #{cohort.name}"
      }
      attributes[:school_id] = sid if sid
      workspace = create!(attributes)
      has_template_setup = cohort.has_attribute?(:class_setup_snapshot) && cohort[:class_setup_snapshot].present?
      workspace.ensure_default_channels! if default_channels && !has_template_setup
      workspace
    end
  end
  private_class_method :create_cohort_workspace!

  def self.build_community_slug(name, attempt: 0)
    base = name.to_s.parameterize.presence || "workspace"
    return base if attempt.zero?

    "#{base}-#{attempt + 1}-#{SecureRandom.hex(2)}"
  end

  def listed_members(context: SchoolContext.current)
    if SchoolContext.enabled?
      sid = effective_school_id(context)
      return User.none unless sid

      return SchoolRecipients.cohort(school: sid, cohort: cohort).order(:first_name, :last_name, :email) if cohort?

      memberships = school_id.present? ? workspace_memberships.where(school_id: sid) : workspace_memberships
      return SchoolRecipients.internal(school: sid, users: memberships.select(:user_id)).order(:first_name, :last_name, :email)
    end

    if cohort?
      User.not_archived.where(id: cohort.enrollments.active.select(:user_id)).order(:first_name, :last_name, :email)
    else
      User.not_archived.where(id: workspace_memberships.select(:user_id)).order(:first_name, :last_name, :email)
    end
  end

  private

  def effective_school_id(context)
    context_sid = SchoolRecipients.school_id_for(context)
    return nil if school_id.present? && context_sid.present? && school_id != context_sid

    school_id || context_sid
  end

  def directory_admins
    LegacyCsgMembership.staff_recipients(User.not_archived, roles: :admin)
  end

  def available_users_scope(current_user, context: SchoolContext.current)
    return AppReviewIsolation.staff if AppReviewIsolation.cohort?(cohort)

    return scoped_available_users_scope(current_user, context) if SchoolContext.enabled?

    scope =
      if cohort&.self_paced?
        if cohort.support_instructor_id.present?
          directory_admins
            .or(User.not_archived.where(id: cohort.cohort_instructor_assignments.select(:user_id)))
            .where(id: cohort.support_instructor_id)
        else
          User.not_archived.where(id: cohort.instructors.not_archived.order(:id).first&.id)
        end
      elsif cohort_id.present?
        student_enrollments = if current_user&.can_teach_cohort?(cohort)
          cohort.enrollments.with_read_access.where(status: %i[active paused])
        else
          cohort.enrollments.active
        end
        student_ids = student_enrollments.select(:user_id)
        User.not_archived.where(id: student_ids)
          .or(directory_admins)
          .or(User.not_archived.where(id: cohort.cohort_instructor_assignments.select(:user_id)))
      else
        User.not_archived.where(id: workspace_memberships.select(:user_id)).or(directory_admins)
      end

    scope = scope.where.not(id: current_user.id) if current_user
    scope.distinct.order(:first_name, :last_name, :email)
  end

  def scoped_available_users_scope(current_user, context)
    sid = effective_school_id(context)
    return User.none unless sid

    scope =
      if cohort&.self_paced?
        if cohort.support_instructor_id.present?
          SchoolRecipients.cohort_staff(school: sid, cohort: cohort).where(id: cohort.support_instructor_id)
        else
          first_instructor = SchoolRecipients.internal(school: sid, users: cohort.instructors, roles: SchoolRecipients::STAFF_ROLES).order(:id).first
          first_instructor ? User.where(id: first_instructor.id) : User.none
        end
      elsif cohort_id.present?
        include_paused = current_user.present? && current_user.can_teach_cohort?(cohort, context: context)
        SchoolRecipients.cohort(school: sid, cohort: cohort, include_paused: include_paused)
          .or(SchoolRecipients.cohort_staff(school: sid, cohort: cohort))
      else
        memberships = school_id.present? ? workspace_memberships.where(school_id: sid) : workspace_memberships
        SchoolRecipients.internal(school: sid, users: memberships.select(:user_id))
          .or(SchoolRecipients.admins(school: sid))
      end

    scope = scope.where.not(id: current_user.id) if current_user
    scope.distinct.order(:first_name, :last_name, :email)
  end

  def cohort_matches_workspace_type
    if cohort? && cohort_id.blank?
      errors.add(:cohort, "must exist for cohort workspaces")
    elsif community? && cohort_id.present?
      errors.add(:cohort, "must be blank for community workspaces")
    end
  end
end
