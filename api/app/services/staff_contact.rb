# Staff a learner can message right now: the cohort workspace's messageable
# people (Workspace#messageable_users_for, the same list GET
# /direct_conversations/available_users gives the directory and #294's message
# actions), limited to staff. That's its current instructors and admins, or a
# self-paced course's support instructor, not archived, with no block either
# way. Learner pages offer "Message", "Ask about this feedback" and "Ask for a
# plan" only to these people, so the action never ends in a refusal.
#
# Queries: a fixed few (workspace access, blocks, the allowed people), however
# many candidates.
class StaffContact
  def self.eligible_ids(enrollment, candidate_ids, context: SchoolContext.current)
    candidates = candidate_ids.compact.uniq
    return [] if candidates.empty?

    learner = enrollment.user
    workspace = enrollment.cohort.workspace
    if SchoolContext.enabled?
      sid = SchoolRecipients.school_id_for(context) || enrollment.school_id
      return [] unless sid && enrollment.school_id == sid && workspace&.school_id == sid
      return [] unless workspace.visible_to?(learner, context: context)

      people = workspace.messageable_users_for(learner, context: context).where(id: candidates)
      return SchoolRecipients.internal(school: sid, users: people, roles: SchoolRecipients::STAFF_ROLES).reorder(nil).pluck(:id)
    end

    return [] unless workspace&.visible_to?(learner)

    people = workspace.messageable_users_for(learner).where(id: candidates)
    LegacyCsgMembership.staff_recipients(people).reorder(nil).pluck(:id)
  end
end
