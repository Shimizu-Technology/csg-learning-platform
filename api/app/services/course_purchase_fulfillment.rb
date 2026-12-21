class CoursePurchaseFulfillment
  CLEARED_DISPUTES = %w[won warning_closed].freeze
  # Set on a purchase whose refund or dispute removed live access. Only then may a later
  # payment for the same period turn the course back on; a drop by staff stays.
  REMOVED = "access_removed_by_reversal".freeze

  def self.revoke!(payment_intent_id:, status:, event:, intent: nil, session_id: nil)
    return if payment_intent_id.blank?

    intent ||= retrieve_intent(payment_intent_id, event)
    return unless intent
    CoursePaymentMatch.new(intent, intent_id: payment_intent_id, session_id: session_id, event: event).with_attempt do |purchase, attempt|
      next if attempt.outcome == "refunded"
      # A checkout lookup may have read the dispute before its closing event finished, so ask again here.
      if status == "disputed" || event[:type].in?(%w[charge.dispute.created charge.dispute.closed])
        # One payment can have more than one dispute. Access returns when all are cleared.
        if disputes_cleared?(payment_intent_id)
          next unless attempt.outcome == "disputed"
          unless intent.amount == attempt.price_cents && intent.currency == "usd"
            raise ActiveRecord::RecordNotSaved, "Payment total does not match"
          end
          # The refund event may arrive after this one, so read the charge itself.
          charge = CourseCheckout.client.v1.payment_intents.retrieve(payment_intent_id, { expand: [ "latest_charge" ] }).latest_charge
          raise ActiveRecord::RecordNotSaved, "Charge is unavailable" if charge.nil? || charge.is_a?(String)

          status = CourseCheckout.fully_refunded?(charge) ? "refunded" : "paid"
        end
      end
      next if attempt.outcome == status

      attempt.update!(outcome: status)
      reconcile!(purchase, attempt, reinstated: status == "paid")
    end
  end

  def self.disputes_cleared?(intent_id)
    disputes = CourseCheckout.client.v1.disputes.list({ payment_intent: intent_id })
    !disputes.has_more && disputes.data.any? && disputes.data.all? { |dispute| dispute.status.in?(CLEARED_DISPUTES) }
  end

  def self.retrieve_intent(id, event)
    CourseCheckout.client.v1.payment_intents.retrieve(id)
  rescue Stripe::InvalidRequestError, Stripe::PermissionError, Stripe::AuthenticationError, ActiveRecord::ActiveRecordError => error
    raise unless event[:id]

    metadata = event.data.object[:metadata].to_h.stringify_keys
    attempt = CoursePaymentAttempt.find_by(stripe_payment_intent_id: id)
    attempt ||= CoursePaymentAttempt.find_by(reference: metadata["course_attempt"]) if metadata["course_attempt"].present?
    purchase = attempt&.course_purchase || CoursePurchase.find_by(stripe_payment_intent_id: id)
    if metadata["course_purchase_id"].to_s.match?(/\A[1-9]\d*\z/)
      purchase ||= CoursePurchase.find_by(id: metadata["course_purchase_id"])
    end
    if !purchase && error.is_a?(Stripe::InvalidRequestError) && (error.code == "resource_missing" || error.http_status == 404)
      return
    end

    CoursePaymentMatch.report_failure!(event, error, purchase, nil, id)
  end
  private_class_method :retrieve_intent

  def self.fulfill!(session, event:)
    CoursePaymentMatch.new(session, event: event).with_attempt do |purchase, attempt|
      next if attempt.reversed?
      if attempt.outcome == "paid"
        reconcile!(purchase, attempt) if purchase.fulfillment_needs_attention? && session.payment_status == "paid"
        next
      end
      if session.payment_status != "paid"
        if attempt.outcome.in?(%w[pending expired])
          CourseCheckout.close_other_sessions!(purchase) if attempt.outcome == "expired"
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
  # `reinstated`: the payment counts again after a dispute closed in the school's favor, not a new payment.
  def self.reconcile!(purchase, changed, reinstated: false)
    school_id = purchase.school_id || purchase.cohort.school_id
    school = School.lock("FOR KEY SHARE").find_by(id: school_id) if school_id
    purchase.user.with_lock do
      settle_duplicate!(purchase, changed) if changed.reversed?
      held = purchase.payment_attempts.where(outcome: "paid").order(:id).to_a
      previous = purchase.stripe_payment_intent_id
      granting = purchase.granting_attempt
      if granting&.outcome == "paid"
        duplicate!(purchase, changed, previous) if changed.outcome == "paid" && granting != changed
        next
      end

      others = purchase.related_purchases.where.not(id: purchase.id)
      other = others.where(status: "paid").where.not("terms_snapshot ? 'fulfillment_attention'").order(id: :desc).first
      current_term = purchase.current_access_term
      if held.empty?
        next unless changed.current? || previous == changed.stripe_payment_intent_id

        granted = purchase.status == "paid" && !purchase.fulfillment_needs_attention?
        purchase.update!(status: changed.outcome, checkout_url: nil)
        next unless granted

        if current_term
          # Only the reversal of a payment covering the current access period changes access.
          next unless purchase.access_term == current_term

          extra = takeover_payment(others, current_term)
        else
          # Purchases from before access periods were recorded.
          next if other && other.id > purchase.id

          # An extra payment may have arrived on an earlier purchase after renewal.
          extra = CoursePaymentAttempt.where(course_purchase: others.where.not(status: "paid"), outcome: "paid").order(:id).first
        end
        if extra
          transfer!(extra.course_purchase, extra, previous, reinstated: true)
        else
          live = purchase.live_access?
          purchase.user.enrollments.where(cohort_id: purchase.cohort_id).update_all(status: Enrollment.statuses.fetch("dropped"), updated_at: Time.current)
          purchase.update!(terms_snapshot: purchase.terms_snapshot.to_h.merge(REMOVED => true)) if live
        end
      elsif purchase.status == "disputed" && changed.outcome == "paid" && previous == changed.stripe_payment_intent_id && current_term
        # A dispute closed in the school's favor. The payment counts again for the period it covered.
        purchase.update!(status: "paid", checkout_url: nil)
        if purchase.access_term != current_term
          CoursePaymentEvent.report!(purchase, "dispute-won-#{changed.reference}",
            "The dispute on payment #{previous} closed in the school’s favor. A later purchase replaced this one, so course access did not change.",
            resolved_at: Time.current, resolution_note: "No access change", stripe_states: { paid: previous })
        elsif purchase.live_access?
          holder = others.find { |item| item.status == "paid" && item.access_term == current_term }
          duplicate!(purchase, changed, holder&.stripe_payment_intent_id || "on another purchase")
        else
          transfer!(purchase, changed, previous, reinstated: true)
        end
      elsif other && purchase.live_access? && !(previous && other.id < purchase.id)
        duplicate!(purchase, changed, other.stripe_payment_intent_id) if changed.outcome == "paid"
      elsif (previous || (current_term && purchase.access_term == current_term)) &&
          !purchase.terms_snapshot&.key?("fulfillment_attention") && purchase.user.enrollments.exists?(cohort_id: purchase.cohort_id)
        # A payment already counted for this period (for example an extra one whose dispute closed in
        # the school's favor) keeps the period's dates; it never starts a new one.
        transfer!(purchase, held.first, previous || held.first.stripe_payment_intent_id, reinstated:)
      else
        payment = held.first
        CourseCheckout.close_other_sessions!(purchase)
        payment.apply_terms! unless payment.current?
        grant!(purchase, payment.stripe_payment_intent_id, school)
        unless purchase.fulfillment_needs_attention?
          purchase.payment_events.unmatched.where("event_key LIKE 'unmatched-held-%'").each do |alert|
            alert.update!(resolved_at: Time.current, resolution_note: "Course access granted.",
              stripe_states: { paid: payment.stripe_payment_intent_id })
          end
          held.drop(1).each { |extra| duplicate!(purchase, extra, payment.stripe_payment_intent_id) }
        end
      end
    end
  end

  # A held payment already counted for the current period, which can carry it.
  def self.takeover_payment(others, term)
    candidates = others.select { |item| item.access_term == term }
    CoursePaymentAttempt.where(course_purchase: candidates, outcome: "paid").order(:id).first
  end

  # A new payment always gives access. A payment that only counts again (a dispute win, or an
  # existing payment taking over after a refund) turns access back on only where a refund or
  # dispute removed it; a removal by staff stays.
  def self.transfer!(purchase, payment, previous, reinstated: false)
    term = purchase.current_access_term
    removed = purchase.related_purchases.where.not(id: purchase.id).select do |item|
      item.terms_snapshot.to_h[REMOVED] && (term.nil? || item.access_term == term)
    end
    removed_here = purchase.terms_snapshot.to_h[REMOVED] && (term.nil? || purchase.access_term == term)
    CourseCheckout.close_other_sessions!(purchase)
    payment.apply_terms!
    purchase.terms_snapshot = purchase.terms_snapshot.to_h.except(REMOVED)
    purchase.terms_snapshot = purchase.terms_snapshot.merge("access_term" => term) if term
    purchase.update!(status: "paid", stripe_payment_intent_id: payment.stripe_payment_intent_id, checkout_url: nil)
    dropped = purchase.user.enrollments.where(cohort_id: purchase.cohort_id, status: :dropped)
    kept_off = reinstated && dropped.exists? && !(removed_here || removed.any?)
    unless kept_off
      dropped.update_all(status: Enrollment.statuses.fetch("active"), updated_at: Time.current)
      removed.each { |item| item.update!(terms_snapshot: item.terms_snapshot.except(REMOVED)) }
    end
    settle_duplicate!(purchase, payment)
    message = if previous == payment.stripe_payment_intent_id
      "The dispute on payment #{previous} closed in the school’s favor. The original course dates apply."
    else
      "Payment #{previous} was reversed. Payment #{payment.stripe_payment_intent_id} now gives access. Keep this payment."
    end
    message += " Course access was removed outside a refund or dispute, so it stays off." if kept_off
    CoursePaymentEvent.report!(purchase, "transfer-#{payment.reference}", message, resolved_at: Time.current,
      resolution_note: "Access moved", stripe_states: { previous: previous, paid: payment.stripe_payment_intent_id })
  end

  def self.duplicate!(purchase, payment, granting_id)
    # An extra payment counts for the period it duplicates, so it can carry that period later.
    term = purchase.current_access_term
    purchase.update!(terms_snapshot: purchase.terms_snapshot.to_h.merge("access_term" => term)) if term && purchase.access_term.nil?
    key = "duplicate-#{payment.reference}"
    # A dispute win can make a previously settled duplicate outstanding again.
    previous = purchase.payment_events.find_by(event_key: key)
    previous.update!(event_key: "settled-#{previous.id}") if previous&.resolved_at
    CoursePaymentEvent.report!(purchase, key,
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
      return flag_for_attention!(purchase, intent_id, "ineligible_course") unless purchase.sold_eligible_for_checkout?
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

    snapshot = purchase.terms_snapshot.to_h.except("fulfillment_attention")
    # Each grant starts a new access period; later reversals compare against it.
    snapshot["access_term"] = fulfilled_at.utc.iso8601(6)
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
    if (over_capacity || fixed_window_elapsed) && purchase.notifications.exists?
      # Staff already hold this purchase's one notification (an earlier alert), so a
      # second one can't be created. Put the review in the payment inbox instead.
      notes = [ ("Over capacity: review enrollment." if over_capacity),
        ("The fixed access window ended before payment settled: review or extend enrollment." if fixed_window_elapsed) ].compact
      # Informational: it never holds up a later checkout.
      CoursePaymentEvent.report!(purchase, "granted-#{intent_id}", "Payment #{intent_id} now gives access. #{notes.join(' ')}",
        stripe_payment_intent_id: intent_id, resolved_at: Time.current, resolution_note: "Access granted; review enrollment",
        stripe_states: { paid: intent_id })
    elsif over_capacity || fixed_window_elapsed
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
    ids = purchase.payment_attempts.where(outcome: "paid").order(:id).pluck(:stripe_payment_intent_id)
    if purchase.notifications.exists?
      return if ids.one? && purchase.payment_events.unmatched.exists?(stripe_payment_intent_id: intent_id)

      summary = ids.many? ? "Neither payment gives access (#{ids.join(', ')})." : "Payment #{intent_id} succeeded."
      return CoursePaymentEvent.unmatched!(purchase, ids.join("-"),
        "#{summary} #{purchase.fulfillment_instruction}", intent_id: intent_id)
    end

    # The purchase notification already reaches the correct school or owner.
    # Keep the review in Purchases without sending another notification.
    purchase.payment_events.create!(event_key: "unmatched-held-#{intent_id}", school_id: purchase.school_id,
      stripe_payment_intent_id: intent_id, message: "Payment #{intent_id} did not grant access. #{purchase.fulfillment_instruction}")
    notifications = NotificationDeliveryService.admin_alert(purchase, push: false)
    raise CoursePaymentEvent::DeliveryFailed if notifications.blank?
    PushNotificationJob.perform_later("CoursePurchase", purchase.id, notifications.map(&:id))
  end
  private_class_method :flag_for_attention!, :grant!, :reconcile!, :takeover_payment, :transfer!, :duplicate!, :settle_duplicate!

  def self.payment_failed!(session, event:)
    CoursePaymentMatch.new(session, event: event).with_attempt { |_purchase, attempt| attempt.finish!("failed") }
  end

  def self.expired!(session, event:)
    CoursePaymentMatch.new(session, event: event).with_attempt { |_purchase, attempt| attempt.finish!("expired") }
  end
end
