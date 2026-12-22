class CoursePaymentEvent < ApplicationRecord
  class DeliveryFailed < StandardError; end

  belongs_to :course_purchase, optional: true
  belongs_to :school, optional: true
  belongs_to :resolved_by, class_name: "User", optional: true

  scope :unresolved, -> { where(resolved_at: nil) }
  scope :unmatched, -> { unresolved.where("event_key LIKE 'unmatched-%'") }

  # Without a known school, only the platform owner can decide whose payment it is.
  def owner_alert?
    return false if school_id

    !course_purchase&.cohort&.school_id || course_purchase.fulfillment_needs_attention?
  end

  def reviewable?
    !resolved_at && event_key.start_with?("unmatched-")
  end

  def self.unmatched!(purchase, key, reason, session_id: nil, intent_id: nil)
    access = if purchase
      purchase.live_access? ? "The buyer has access." : "The buyer does not have access."
    else
      "We could not identify the buyer."
    end
    reference = key.to_s.start_with?("evt_") ? "event #{key}" : (intent_id || session_id || key)
    report!(purchase, "unmatched-#{key}", "#{reason} #{access} Check Stripe #{reference} before taking another payment.",
      stripe_session_id: session_id, stripe_payment_intent_id: intent_id)
  end

  OPTIONAL_DELIVERY_KEY = :course_payment_event_optional_delivery

  # Notices reported inside the block are kept in Purchases even when no admin can receive
  # them, so a dispute and what follows from it are never held up waiting for staff.
  def self.optional_delivery
    previous = ActiveSupport::IsolatedExecutionState[OPTIONAL_DELIVERY_KEY]
    ActiveSupport::IsolatedExecutionState[OPTIONAL_DELIVERY_KEY] = true
    yield
  ensure
    ActiveSupport::IsolatedExecutionState[OPTIONAL_DELIVERY_KEY] = previous
  end

  def self.optional_delivery?
    ActiveSupport::IsolatedExecutionState[OPTIONAL_DELIVERY_KEY] == true
  end

  def self.report!(purchase, key, message, required: !optional_delivery?, **attributes)
    transaction do
      event = create_or_find_by!(event_key: key) do |record|
        record.assign_attributes(attributes)
        record.course_purchase = purchase
        record.school_id = purchase ? purchase.school_id : (School.csg&.id unless SchoolContext.enabled?)
        record.message = message
      end
      if event.previously_new_record? && NotificationDeliveryService.admin_alert(event).blank?
        raise DeliveryFailed if required

        Rails.logger.error("[CoursePaymentEvent] undelivered event_id=#{event.id} event_key=#{key}")
      end
      event
    end
  rescue ActiveRecord::ActiveRecordError => error
    raise DeliveryFailed, error.class.name
  end
end
