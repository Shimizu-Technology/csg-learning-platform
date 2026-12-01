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
  # relation), or nil when none may.
  def filter(delivery)
    relation = delivery.is_a?(ActiveRecord::Relation)
    pairs = relation ? delivery.pluck(:id, :school_id) : Array(delivery).map { |notification| [ notification.id, notification.school_id ] }
    return nil if pairs.empty?

    pairs.reject { |id, _| @decisions.key?(id) }.group_by { |_, school_id| school_id || School::CSG_ID }.each do |school_id, rows|
      allowed = SendBudget.consume(school_id, :push, by: rows.size).allowed?
      rows.each { |id, _| @decisions[id] = allowed }
    end
    blocked_ids = pairs.filter_map { |id, _| id unless @decisions[id] }
    return delivery if blocked_ids.empty?

    Rails.logger.warn("[PushSendGate] paused notification_ids=#{blocked_ids.join(',')}")
    return nil if blocked_ids.size == pairs.size

    relation ? delivery.where.not(id: blocked_ids) : delivery.reject { |notification| blocked_ids.include?(notification.id) }
  end
end
