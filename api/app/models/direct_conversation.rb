class DirectConversation < ApplicationRecord
  attr_readonly :school_id

  enum :status, { active: 0, archived: 1 }

  belongs_to :cohort, optional: true
  belongs_to :workspace
  has_many :direct_conversation_members, dependent: :destroy
  has_many :users, through: :direct_conversation_members
  has_many :messages, dependent: :destroy
  has_many :message_preferences, as: :target, dependent: :destroy

  before_validation :sync_workspace_links

  validates :member_key, presence: true, uniqueness: { scope: :workspace_id }

  def self.visible_for(user, context: SchoolContext.current)
    return visible_for_school(user, context) if SchoolContext.enabled?

    hidden_peer_conversations = joins(:users)
      .where(cohort_id: user.enrollments.with_read_access.where(status: :paused).select(:cohort_id))
      .where(users: { role: User.roles[:student] }).where.not(users: { id: user.id }).select(:id)
    joins(:direct_conversation_members)
      .where(direct_conversation_members: { user_id: user.id })
      .where(workspace_id: Workspace.visible_for(user).select(:id))
      .active.where.not(id: hidden_peer_conversations)
  end

  def self.visible_for_school(user, context)
    return none unless context&.for_user?(user) && !context.observer?

    observers = context.memberships.active.observer.select(:user_id)
    observer_conversations = context.scope(DirectConversationMember).where(user_id: observers).select(:direct_conversation_id)
    scope = context.scope(self)
      .joins(:direct_conversation_members)
      .where(direct_conversation_members: { user_id: user.id, school_id: context.school_id })
      .where(workspace_id: Workspace.visible_for(user, context: context).select(:id))
      .where.not(id: observer_conversations)
      .active

    return scope unless context.student?

    paused_cohort_ids = context.enrollments_for(user).with_read_access.where(status: :paused).select(:cohort_id)
    active_staff_ids = SchoolMembership.active.where(school_id: context.school_id, role: SchoolRecipients::STAFF_ROLES).select(:user_id)
    hidden_peer_conversations = context.scope(self)
      .joins(:direct_conversation_members)
      .where(cohort_id: paused_cohort_ids)
      .where.not(direct_conversation_members: { user_id: user.id })
      .where.not(direct_conversation_members: { user_id: active_staff_ids })
      .select(:id)

    scope.where.not(id: hidden_peer_conversations)
  end
  private_class_method :visible_for_school

  def self.member_key_for(user_ids)
    user_ids.map(&:to_i).uniq.sort.join(":")
  end

  def self.find_or_create_for!(workspace:, users:, context: nil)
    if SchoolContext.enabled?
      sid = SchoolRecipients.school_id_for(context) || workspace.school_id
      raise SchoolContext::Denied unless sid && workspace.school_id == sid
      if SchoolMembership.active.observer.exists?(school_id: sid, user_id: users.map(&:id))
        raise ActiveRecord::RecordNotFound
      end
    end

    user_ids = users.map(&:id).uniq.sort
    member_key = member_key_for(user_ids)
    conversation = workspace.direct_conversations.find_by(member_key: member_key)
    if conversation
      raise SchoolContext::Denied if SchoolContext.enabled? && conversation.school_id != sid

      conversation.update!(status: :active) if conversation.archived?
      return conversation
    end

    transaction do
      attributes = { workspace: workspace, cohort_id: workspace.cohort_id, member_key: member_key }
      attributes[:school_id] = sid if SchoolContext.enabled? && sid
      create_or_find_by!(attributes).tap do |conversation_record|
        user_ids.each do |user_id|
          member_attrs = { user_id: user_id }
          member_attrs[:school_id] = sid if SchoolContext.enabled? && sid
          conversation_record.direct_conversation_members.create_or_find_by!(member_attrs)
        end
      end
    end
  end

  def visible_to?(user, context: SchoolContext.current)
    return false if context&.observer?

    return false unless user
    if SchoolContext.enabled?
      return false unless context&.for_user?(user) && context.owns?(self)
      return false unless workspace.visible_to?(user, context: context) && direct_conversation_members.exists?(user_id: user.id)
      observer_ids = context.memberships.active.observer.select(:user_id)
      return false if context.scope(direct_conversation_members).exists?(user_id: observer_ids)

      if workspace.paused_for?(user, context: context)
        other_ids = direct_conversation_members.where.not(user_id: user.id).pluck(:user_id)
        staff_count = SchoolRecipients.internal(school: context, users: other_ids, roles: SchoolRecipients::STAFF_ROLES).count
        return false if staff_count != other_ids.size
      end

      return true
    end

    return false unless workspace.visible_to?(user) && direct_conversation_members.exists?(user_id: user.id)
    return false if workspace.paused_for?(user) && users.where.not(id: user.id).any? { |recipient| !recipient.staff? }

    true
  end

  def can_post?(user, context: SchoolContext.current)
    if SchoolContext.enabled?
      return false unless active? && visible_to?(user, context: context) && !blocked_for?(user)
      return false if cohort&.completed? || cohort&.archived?
      if cohort && context.student? && context.enrollments_for(user).with_read_access.where(status: :paused).exists?(cohort_id: cohort.id)
        other_ids = direct_conversation_members.where.not(user_id: user.id).pluck(:user_id)
        return false if other_ids.empty?

        staff_ids = SchoolRecipients.cohort_staff(school: context, cohort: cohort).where(id: other_ids).pluck(:id)
        return (other_ids - staff_ids).empty?
      end
      return false if cohort && context.student? && !context.enrollments_for(user).active.exists?(cohort_id: cohort.id)
      return true unless cohort && context.student?

      return context.enrollments_for(user).active.find_by(cohort_id: cohort.id)&.instructor_support_active? || false
    end

    return false unless active? && visible_to?(user) && !blocked_for?(user)
    return false if cohort&.completed? || cohort&.archived?
    if cohort && user.student? && user.enrollments.with_read_access.where(status: :paused).exists?(cohort_id: cohort.id)
      return users.where.not(id: user.id).exists? && users.where.not(id: user.id).all? { |recipient| recipient.staff? && recipient.can_teach_cohort?(cohort) }
    end
    return false if cohort && user.student? && !user.enrollments.active.exists?(cohort_id: cohort.id)
    return true unless cohort && user.student?

    user.enrollments.active.find_by(cohort: cohort)&.instructor_support_active? || false
  end

  def blocked_for?(user)
    other_user_ids = users.where.not(id: user.id).pluck(:id)
    UserBlock.between(user.id, other_user_ids).exists?
  end

  def recipients(context: SchoolContext.current)
    if SchoolContext.enabled?
      sid = effective_school_id(context)
      return User.none unless sid && active? && workspace&.active?

      return User.none unless school_id == sid && workspace.school_id == sid

      members = direct_conversation_members.where(school_id: sid)
      observers = SchoolMembership.active.observer.where(school_id: sid).select(:user_id)
      return User.none if members.exists?(user_id: observers)

      visible = workspace.school_visible_recipient_users.where(id: members.select(:user_id))
      if workspace.cohort?
        paused = SchoolRecipients.internal(school: sid, roles: %w[student],
          users: Enrollment.with_read_access.where(school_id: sid, cohort_id: workspace.cohort_id, status: :paused).select(:user_id))
        staff_ids = SchoolRecipients.staff(school: sid).reorder(nil).select(:id)
        non_staff = direct_conversation_members.where.not(user_id: staff_ids).limit(2).pluck(:user_id)
        # A paused viewer can only see a DM when every other member is staff.
        if non_staff.any?
          allowed_paused_ids = non_staff.one? ? non_staff : []
          visible = visible.where.not(id: paused.where.not(id: allowed_paused_ids).reorder(nil).select(:id))
        end
      end
      return visible
    end

    users.where(id: users.select { |user| visible_to?(user) }.map(&:id))
  end

  # Lists build many titles at once, so use preloaded members when present.
  # Both paths sort by user id: an unordered query follows the heap, which
  # reshuffles whenever a member's row is updated.
  def title_for(user)
    others = users.loaded? ? users.reject { |member| member.id == user.id }.sort_by(&:id) : users.where.not(id: user.id).order(:id)
    others.map(&:full_name).join(", ")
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
end
