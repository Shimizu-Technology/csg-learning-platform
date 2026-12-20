class CoursePurchaseFulfillment
  def self.revoke!(payment_intent_id:, status:, event: nil)
    return if payment_intent_id.blank?

    intent = retrieve_intent(payment_intent_id, event)
    return unless intent
    CoursePaymentMatch.new(intent, intent_id: payment_intent_id, event: event).with_attempt do |purchase, attempt|
      next if attempt.outcome == "refunded" || attempt.outcome == status

      attempt.update!(outcome: status)
      reconcile!(purchase, attempt)
    end
  end

  def self.retrieve_intent(id, event)
    CourseCheckout.client.v1.payment_intents.retrieve(id)
  rescue Stripe::InvalidRequestError, Stripe::PermissionError, Stripe::AuthenticationError, ActiveRecord::ActiveRecordError => error
    raise unless event

    metadata = event.data.object[:metadata].to_h.stringify_keys
    attempt = CoursePaymentAttempt.find_by(stripe_payment_intent_id: id)
    attempt ||= CoursePaymentAttempt.find_by(reference: metadata["course_attempt"]) if metadata["course_attempt"].present?
    purchase = attempt&.course_purchase || CoursePurchase.find_by(stripe_payment_intent_id: id)
    if metadata["course_purchase_id"].present?
      purchase ||= CoursePurchase.find_by(id: metadata["course_purchase_id"])
    end
    if !purchase && error.is_a?(Stripe::InvalidRequestError) && (error.code == "resource_missing" || error.http_status == 404)
      return
    end

    CoursePaymentMatch.report_failure!(event, error, purchase, nil, id)
  end
  private_class_method :retrieve_intent

  def self.fulfill!(session, event: nil)
    CoursePaymentMatch.new(session, event: event).with_attempt do |purchase, attempt|
      next if attempt.reversed? || attempt.outcome == "paid"
      if session.payment_status != "paid"
        if attempt.outcome.in?(%w[pending expired])
          attempt.update!(outcome: "processing", expire_required: false)
          purchase.update!(status: "pending", checkout_url: nil) if attempt.current? && purchase.status.in?(%w[pending expired])
        end
        next
      end

      attempt.update!(outcome: "paid", expire_required: false)
      reconcile!(purchase, attempt)
    end
  end

  # The purchase is locked by the matcher. Serialize decisions about the shared
  # enrollment across purchases, keeping membership locks before the buyer.
  def self.reconcile!(purchase, changed)
    school_id = purchase.school_id || purchase.cohort.school_id
    school = School.lock("FOR KEY SHARE").find_by(id: school_id) if school_id
    purchase.user.with_lock do
      settle_duplicate!(purchase, changed) if changed.reversed?
      held = purchase.payment_attempts.where(outcome: "paid").order(:id).to_a
      previous = purchase.stripe_payment_intent_id
      granting = held.find { |payment| payment.stripe_payment_intent_id == previous }
      if granting
        duplicate!(purchase, changed, previous) if changed.outcome == "paid" && granting != changed
        next
      end

      others = purchase.related_purchases.where.not(id: purchase.id)
      other = others.where(status: "paid").where.not("terms_snapshot ? 'fulfillment_attention'").order(id: :desc).first
      if held.empty?
        next unless changed.current? || previous == changed.stripe_payment_intent_id

        granted = purchase.status == "paid" && !purchase.fulfillment_needs_attention?
        purchase.update!(status: changed.outcome, checkout_url: nil)
        next unless granted && !(other && other.id > purchase.id)

        # An extra payment may have arrived on an earlier purchase after renewal.
        extra = CoursePaymentAttempt.where(course_purchase: others.where.not(status: "paid"), outcome: "paid").order(:id).first
        if extra
          transfer!(extra.course_purchase, extra, previous)
        else
          purchase.user.enrollments.where(cohort_id: purchase.cohort_id).update_all(status: Enrollment.statuses.fetch("dropped"), updated_at: Time.current)
        end
      elsif other && purchase.live_access? && !(previous && other.id < purchase.id)
        duplicate!(purchase, changed, other.stripe_payment_intent_id) if changed.outcome == "paid"
      elsif previous && !purchase.terms_snapshot&.key?("fulfillment_attention") &&
          purchase.user.enrollments.exists?(cohort_id: purchase.cohort_id)
        transfer!(purchase, held.first, previous)
      else
        payment = held.first
        CourseCheckout.close_other_sessions!(purchase)
        payment.apply_terms! unless payment.current?
        grant!(purchase, payment.stripe_payment_intent_id, school)
      end
    end
  end

  def self.transfer!(purchase, payment, previous)
    payment.apply_terms!
    purchase.update!(status: "paid", stripe_payment_intent_id: payment.stripe_payment_intent_id, checkout_url: nil)
    purchase.user.enrollments.where(cohort_id: purchase.cohort_id, status: :dropped)
      .update_all(status: Enrollment.statuses.fetch("active"), updated_at: Time.current)
    settle_duplicate!(purchase, payment)
    CoursePaymentEvent.report!(purchase, "transfer-#{payment.reference}",
      "Payment #{previous} was reversed. Payment #{payment.stripe_payment_intent_id} now gives access. Keep this payment.", resolved_at: Time.current,
      resolution_note: "Access moved", stripe_states: { previous: previous, paid: payment.stripe_payment_intent_id })
  end

  def self.duplicate!(purchase, payment, granting_id)
    CoursePaymentEvent.report!(purchase, "duplicate-#{payment.reference}",
      "Payment #{granting_id} gives access. Check Stripe and refund only the extra payment #{payment.stripe_payment_intent_id} if still outstanding.",
      stripe_payment_intent_id: payment.stripe_payment_intent_id)
  end

  def self.settle_duplicate!(purchase, payment)
    purchase.payment_events.unresolved.find_by(event_key: "duplicate-#{payment.reference}")&.update!(
      resolved_at: Time.current, resolution_note: payment.reversed? ? "Payment #{payment.outcome}" : "Now gives access",
      stripe_states: { payment.stripe_payment_intent_id => payment.outcome })
  end

  def self.grant!(purchase, intent_id, school)
    cohort = purchase.cohort
    school_id = school&.id
    context = nil
    over_capacity = false
    fixed_window_elapsed = false
    fulfilled_at = Time.current

    cohort.with_lock do
      purchase.snapshot_terms
      raise "Checkout purchase is not eligible for in-app checkout" unless purchase.sold_eligible_for_checkout?
      if SchoolContext.enabled?
        unless school && cohort.school_id == school.id && cohort.curriculum.school_id == school.id
          return flag_for_attention!(purchase, intent_id, "school_conflict")
        end
        membership = purchase.user.school_memberships.find_by(school_id: school_id)
        if purchase.user.archived? || (membership && (!membership.active? || membership.observer?))
          purchase.school_id ||= school_id
          return flag_for_attention!(purchase, intent_id, "buyer_membership_unavailable")
        end
        membership ||= purchase.user.school_memberships.create!(school: school, role: :student, state: :active)
        context = SchoolContext.from_membership(membership)
      end
      # Never refuse or drop a paid learner if a late/expired session or
      # concurrent enrollment fills the cap: enroll anyway and alert admins.
      over_capacity = cohort.seat_limit.present? &&
        cohort.seats_taken(excluding_user_id: purchase.user_id) >= cohort.seat_limit
      sold = purchase.sold_terms
      enrollment = Enrollment.find_or_initialize_by(user: purchase.user, cohort: cohort)
      if context
        enrollment.school_id = context.school_id if enrollment.new_record?
        enrollment.curriculum_id = cohort.curriculum_id
      end
      enrollment.status = :active
      if sold[:course_delivery] == "guided"
        # Guided terms (fixed dates or relative months/weeks) apply from the
        # snapshotted purchase terms. Preserve first_opened_at and graded
        # submissions on reactivation; anchor expired relative starts freshly.
        enrollment.apply_guided_purchase_terms(
          access_months: sold[:access_months],
          support_weeks: sold[:support_weeks],
          terms: sold,
          at: fulfilled_at
        )
        fixed_window_elapsed = enrollment.access_expires_at.present? && enrollment.access_expires_at <= fulfilled_at
      else
        # Self-paced support starts on the learner's next first open, so
        # reactivation resets first_opened_at and support_expires_at.
        enrollment.access_expires_at = fulfilled_at + sold[:access_months].months
        enrollment.self_paced_support_weeks = sold[:support_weeks]
        enrollment.first_opened_at = nil
        enrollment.support_expires_at = nil
      end
      enrollment.save!
      if CohortEmails::TriggerRecorder.capture_enabled?(cohort.school_id)
        CohortEmails::TriggerRecorder.record_first_enrollment!(
          enrollment:, cohort:, user: purchase.user, clock: -> { fulfilled_at }
        )
        CohortEmails::TriggerRecorder.record_purchase_fulfilled!(
          enrollment:, cohort:, user: purchase.user, clock: -> { fulfilled_at }
        )
      end
      enrollment.assign_cohort_content_defaults!(context: context)
    end

    snapshot = (purchase.terms_snapshot || {}).dup
    snapshot["fulfilled_after_access_end"] = true if fixed_window_elapsed
    purchase.school_id ||= context.school_id if context
    purchase.update!(
      status: "paid", checkout_url: nil,
      stripe_payment_intent_id: intent_id,
      over_capacity: over_capacity,
      terms_snapshot: snapshot
    )
    if over_capacity
      Rails.logger.warn(
        "[CoursePurchaseFulfillment] over_capacity purchase_id=#{purchase.id} cohort_id=#{cohort.id} " \
        "user_id=#{purchase.user_id} seat_limit=#{cohort.seat_limit}"
      )
    end
    if fixed_window_elapsed
      Rails.logger.warn(
        "[CoursePurchaseFulfillment] fulfilled_after_access_end purchase_id=#{purchase.id} cohort_id=#{cohort.id} " \
        "user_id=#{purchase.user_id}"
      )
    end
    if over_capacity || fixed_window_elapsed
      # Persist durable in-app admin notifications inside the fulfillment
      # transaction so a post-commit crash or delivery error cannot lose them.
      durable_notifications = NotificationDeliveryService.admin_alert(purchase, push: false)
      raise CoursePaymentEvent::DeliveryFailed if durable_notifications.blank?
      PushNotificationJob.perform_later("CoursePurchase", purchase.id, durable_notifications.map(&:id))
    else
      # Deferred until this lock's transaction commits; a webhook replay returns above.
      AdminAlertJob.perform_later("CoursePurchase", purchase.id)
    end
  end

  def self.flag_for_attention!(purchase, intent_id, reason)
    purchase.update!(
      status: "paid", stripe_payment_intent_id: intent_id,
      terms_snapshot: purchase.terms_snapshot.to_h.merge("fulfillment_attention" => reason)
    )
    Rails.logger.warn("[CoursePurchaseFulfillment] needs_attention purchase_id=#{purchase.id} reason=#{reason}")
    # The inbox keeps only one notification per purchase and recipient.
    # A subsequent payment still needs a fresh notice.
    if purchase.notifications.exists?
      return CoursePaymentEvent.unmatched!(purchase, intent_id,
        "Payment #{intent_id} succeeded. Check the buyer’s school membership.", intent_id: intent_id)
    end

    notifications = NotificationDeliveryService.admin_alert(purchase, push: false)
    raise CoursePaymentEvent::DeliveryFailed if notifications.blank?
    PushNotificationJob.perform_later("CoursePurchase", purchase.id, notifications.map(&:id))
  end
  private_class_method :flag_for_attention!, :grant!, :reconcile!, :transfer!, :duplicate!, :settle_duplicate!

  def self.payment_failed!(session, event: nil)
    CoursePaymentMatch.new(session, event: event).with_attempt { |_purchase, attempt| attempt.finish!("failed") }
  end

  def self.expired!(session, event: nil)
    CoursePaymentMatch.new(session, event: event).with_attempt { |_purchase, attempt| attempt.finish!("expired") }
  end
end
