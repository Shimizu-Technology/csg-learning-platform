# Applies the school's push budget and spam hold to one PushNotificationJob
# run (W5-SEND-BUDGET #38). The first provider's call decides each
# notification once, with one counter round trip per school however many
# recipients there are; the second provider reuses those decisions, so a
# notification counts once against the budget, not once per provider.
#
# Blocked notifications stay claimed: a paused push is dropped, never
# retried after a release.
class PushSendGate
  def initialize
    @decisions = {}
  end

  # Returns the notifications that may be pushed (a relation stays a
  # relation), or nil when none may. Notifications for `exempt_user_ids`
  # (grade feedback to the learner it is about) are never held or charged.
  def filter(delivery, exempt_user_ids: nil)
    relation = delivery.is_a?(ActiveRecord::Relation)
    rows = relation ? delivery.pluck(:id, :school_id, :user_id) : Array(delivery).map { |notification| [ notification.id, notification.school_id, notification.user_id ] }
    return nil if rows.empty?

    exempt = Array(exempt_user_ids)
    undecided = rows.reject { |id, _, _| @decisions.key?(id) }
    exempt_rows, counted = undecided.partition { |_, _, user_id| exempt.include?(user_id) }
    exempt_rows.each { |id, _, _| @decisions[id] = true }
    pairs = rows.map { |id, school_id, _| [ id, school_id ] }
    counted.map { |id, school_id, _| [ id, school_id ] }.group_by { |_, school_id| budget_school_id(school_id) }.each do |school_id, group|
      # A platform notice (no school once the flag is on, such as a data
      # deletion request) is not any school's send.
      allowed = school_id.nil? || SendBudget.consume(school_id, :push, by: group.size).allowed?
      group.each { |id, _| @decisions[id] = allowed }
    end
    blocked_ids = pairs.filter_map { |id, _| id unless @decisions[id] }
    return delivery if blocked_ids.empty?

    Rails.logger.warn("[PushSendGate] paused notification_ids=#{blocked_ids.join(',')}")
    return nil if blocked_ids.size == pairs.size

    relation ? delivery.where.not(id: blocked_ids) : delivery.reject { |notification| blocked_ids.include?(notification.id) }
  end

  private

  # Legacy rows without a school are CSG's while the flag is off.
  def budget_school_id(school_id)
    school_id || (School::CSG_ID unless SchoolContext.enabled?)
  end
end
