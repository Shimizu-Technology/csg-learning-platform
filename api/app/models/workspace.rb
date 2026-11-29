require "securerandom"

class Workspace < ApplicationRecord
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
    if user.staff?
      return active.includes(:cohort) if user.admin?

      cohort_scope = active.where(cohort_id: user.cohort_instructor_assignments.select(:cohort_id))
      community_scope = active.community.where(id: user.workspace_memberships.select(:workspace_id))
      return cohort_scope.or(community_scope).includes(:cohort)
    end

    enrollment_scope = where(cohort_id: user.enrollments.with_read_access.select(:cohort_id))
    membership_scope = community.joins(:workspace_memberships).where(workspace_memberships: { user_id: user.id })

    active.where(id: enrollment_scope.select(:id)).or(active.where(id: membership_scope.select(:id))).distinct
  end

  def self.visible_for_school(user, context)
    return none unless context&.for_user?(user)

    visible = context.scope(self).active
    cohort_scope = visible.where(cohort_id: context.accessible_cohorts(user).select(:id))
    community_scope = visible.community
    unless context.admin?
      community_scope = community_scope.where(id: user.workspace_memberships.select(:workspace_id))
    end
    cohort_scope.or(community_scope).includes(:cohort)
  end
  private_class_method :visible_for_school

  def visible_to?(user, context: SchoolContext.current)
    return false unless user && !user.archived? && active?
    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && context.owns?(self)
      return context.can_access_cohort?(user, cohort) if cohort?
      return context.admin? || workspace_memberships.exists?(user_id: user.id)
    end

    return user.can_access_cohort?(cohort) if cohort?
    return true if user.admin?

    workspace_memberships.exists?(user_id: user.id)
  end

  def channels_manageable_by?(user, context: SchoolContext.current)
    return false unless user && !user.archived? && active?
    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && context.owns?(self)

      return community? ? context.admin? : user.can_teach_cohort?(cohort, context: context)
    end

    community? ? user.admin? : user.can_teach_cohort?(cohort)
  end

  def paused_for?(user)
    cohort? && SchoolContext.role_for(user) == "student" && user.enrollments.with_read_access.where(status: :paused).exists?(cohort_id: cohort_id)
  end

  def available_users_for(current_user)
    scope = available_users_scope(current_user).where.not(id: current_user.id)
    return scope unless paused_for?(current_user)

    if SchoolContext.enabled?
      scope.where(id: SchoolContext.current.memberships.active.where(role: %w[instructor admin]).select(:user_id))
    else
      LegacyCsgMembership.with_role(scope, %i[instructor admin])
    end
  end

  # People this user can open a direct conversation with now: the available
  # people, minus anyone they block or who blocks them. The direct-message
  # directory and learner pages' message actions (StaffContact) both read it.
  def messageable_users_for(current_user)
    available_users_for(current_user).where.not(id: current_user.blocked_relationship_user_ids)
  end

  def recipient_users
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
    default_name, default_description =
      if cohort?
        if cohort&.alumni?
          [ "Alumni Chat", "Ongoing discussion and support for #{SchoolBrand.current.name} alumni." ]
        else
          [ "Class Chat", "General class discussion for this cohort." ]
        end
      else
        [ "General", "General discussion for this workspace." ]
      end

    channels.find_or_create_by!(name: default_name) do |channel|
      channel.cohort_id = cohort_id
      channel.description = default_description
      channel.visibility = :cohort
      channel.status = :active
      channel.position = 0
    end
  end

  def self.find_or_create_for_cohort!(cohort)
    cohort.workspace || begin
      workspace = nil

      transaction do
        workspace = create!(
          cohort: cohort,
          name: cohort.name,
          slug: "#{cohort.name.to_s.parameterize.presence || 'workspace'}-#{cohort.id}",
          workspace_type: :cohort,
          status: cohort.archived? ? :archived : :active,
          description: "Workspace for #{cohort.name}"
        )
        workspace.ensure_default_channels!
      end

      workspace
    rescue ActiveRecord::RecordNotUnique
      cohort.reload.workspace || raise
    end
  end

  def self.build_community_slug(name, attempt: 0)
    base = name.to_s.parameterize.presence || "workspace"
    return base if attempt.zero?

    "#{base}-#{attempt + 1}-#{SecureRandom.hex(2)}"
  end

  def listed_members
    if cohort?
      User.not_archived.where(id: cohort.enrollments.active.select(:user_id)).order(:first_name, :last_name, :email)
    else
      User.not_archived.where(id: workspace_memberships.select(:user_id)).order(:first_name, :last_name, :email)
    end
  end

  private

  def directory_admins
    people = User.not_archived
    return LegacyCsgMembership.staff_recipients(people, roles: :admin) unless SchoolContext.enabled?

    context = SchoolContext.current
    return people.none unless context

    people.where(id: context.memberships.active.admin.select(:user_id))
  end

  def available_users_scope(current_user)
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

  def cohort_matches_workspace_type
    if cohort? && cohort_id.blank?
      errors.add(:cohort, "must exist for cohort workspaces")
    elsif community? && cohort_id.present?
      errors.add(:cohort, "must be blank for community workspaces")
    end
  end
end
