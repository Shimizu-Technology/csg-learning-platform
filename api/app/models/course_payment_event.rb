# Each incident is a separate source for the existing admin inbox.
class CoursePaymentEvent < ApplicationRecord
  class DeliveryFailed < StandardError; end

  belongs_to :course_purchase, optional: true
  belongs_to :school, optional: true

  def self.report!(purchase, key, message)
    transaction do
      if purchase && !purchase.school_id && purchase.cohort.school_id
        purchase.update!(school_id: purchase.cohort.school_id)
      end
      event = create_or_find_by!(event_key: key) do |record|
        record.course_purchase = purchase
        record.school_id = purchase&.school_id || purchase&.cohort&.school_id || School.csg&.id
        record.message = message
      end
      if event.previously_new_record?
        notifications = NotificationDeliveryService.admin_alert(event, push: false)
        raise DeliveryFailed if notifications.blank?
      end
    end
  rescue ActiveRecord::ActiveRecordError => error
    raise DeliveryFailed, error.class.name
  end
end
