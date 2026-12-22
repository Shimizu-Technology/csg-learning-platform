class CoursePurchaseFulfillment
  CLEARED_DISPUTES = %w[won warning_closed].freeze

  def self.revoke!(payment_intent_id:, status:, event:, intent: nil, session_id: nil)
    return if payment_intent_id.blank?

    intent ||= retrieve_intent(payment_intent_id, event)
    return unless intent
    CoursePaymentMatch.new(intent, intent_id: payment_intent_id, session_id: session_id, event: event).with_attempt do |purchase, attempt|
      next if attempt.outcome == "refunded"
      # A checkout lookup may have read the dispute before its closing event finished, so ask again here.
      dispute = status == "disputed" || event[:type].in?(%w[charge.dispute.created charge.dispute.closed])
      if dispute
        # One payment can have more than one dispute. Access returns when all are cleared.
        if disputes_cleared?(payment_intent_id) { |found| report_dispute!(purchase, payment_intent_id, found) }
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
      if dispute
        CoursePaymentEvent.optional_delivery { reconcile!(purchase, attempt, reinstated: status == "paid") }
      else
        reconcile!(purchase, attempt, reinstated: status == "paid")
      end
    end
  end

  def self.disputes_cleared?(intent_id)
    disputes = CourseCheckout.client.v1.disputes.list({ payment_intent: intent_id })
    disputes.data.each { |dispute| yield dispute } if block_given?
    !disputes.has_more && disputes.data.any? && disputes.data.all? { |dispute| dispute.status.in?(CLEARED_DISPUTES) }
  end

  def self.report_dispute!(purchase, intent, dispute)
    return if dispute.status.in?(CLEARED_DISPUTES) || dispute.id.blank?

    lost = dispute.status == "lost"
    state = lost ? "lost" : "opened"
    message = lost ? "The school lost the dispute on payment #{intent}." : "A dispute opened on payment #{intent}. Check Stripe for the response deadline."
    CoursePaymentEvent.report!(purchase, "dispute-#{state}-#{intent}-#{dispute.id}", message,
      stripe_payment_intent_id: intent, resolved_at: Time.current, resolution_note: "Dispute #{state}",
      stripe_states: { dispute: dispute.id, status: dispute.status }, required: false)
  end
  private_class_method :report_dispute!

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
          purchase.update!(status: "pending", checkout_url: nil, checkout_expires_at: purchase.seat_deadline || purchase.checkout_expires_at) if attempt.current? && purchase.status.in?(%w[pending expired])
        end
        next
      end

      attempt.update!(outcome: "paid", expire_required: false)
      reconcile!(purchase, attempt)
    end
  end

  # The purchase is locked by the matcher. Serialize decisions about the shared
  # enrollment across purchases, keeping membership locks before the buyer.
  #
  # Access changes on its own only in clear cases: a new payment gives access, and a refund or
  # dispute of a payment counted for the current period removes it unless another payment for
  # that period stands. A refund or dispute never adds access, and a dispute closed in the
  # school's favor (`reinstated`) on a payment that already counted only tells staff. A payment
  # disputed before it was confirmed has never given access, so its win counts as a new payment. After every change, the purchases' records
  # and the refund prompts follow the payments that stand.
  def self.reconcile!(purchase, changed, reinstated: false)
    school_id = purchase.school_id || purchase.cohort.school_id
    school = School.lock("FOR KEY SHARE").find_by(id: school_id) if school_id
    purchase.user.with_lock do
      record_earlier_periods!(purchase)
      decide!(purchase, changed, reinstated, school)
      sync_family!(purchase)
    end
  end

  def self.decide!(purchase, changed, reinstated, school)
    settle_duplicate!(purchase, changed) if changed.reversed?
    current_term = purchase.current_access_term
    held = purchase.payment_attempts.where(outcome: "paid").order(:id).to_a
    # With recorded periods, only payments for the current period (or not yet placed) decide access.
    held = held.select { |attempt| [ nil, current_term ].include?(attempt.access_period) } if current_term
    previous = purchase.stripe_payment_intent_id
    others = purchase.related_purchases.where.not(id: purchase.id)
    # A payment whose dispute closed before it was ever counted is treated as a new payment.
    return dispute_won!(purchase, changed, current_term) if reinstated && counted?(purchase, changed)

    granting = purchase.granting_attempt
    if granting&.outcome == "paid" && (!current_term || [ nil, current_term ].include?(granting.access_period))
      duplicate!(purchase, changed, previous) if changed.outcome == "paid" && granting != changed
      return
    end
    return reversed!(purchase, changed, held, current_term, others, previous) if changed.reversed?

    # A new payment.
    holder = current_term && takeover_payment(others, current_term)
    if holder && !holder.course_purchase.access_period_ended?(holder)
      duplicate!(purchase, changed, holder.stripe_payment_intent_id) if changed.outcome == "paid"
    else
      payment = held.first
      recorded = purchase.payment_attempts.find_by(stripe_payment_intent_id: previous) if previous.present?
      transfer = current_term && recorded&.reversed? && recorded.access_period == current_term && !flagged?(purchase)
      CourseCheckout.close_other_sessions!(purchase)
      payment.apply_terms! unless payment.current?
      grant!(purchase, payment, school, transfer_from: (previous if transfer))
      unless purchase.fulfillment_needs_attention?
        purchase.payment_events.unmatched.where("event_key LIKE 'unmatched-held-%'").each do |alert|
          alert.update!(resolved_at: Time.current, resolution_note: "Course access granted.",
            stripe_states: { paid: payment.stripe_payment_intent_id })
        end
        held.drop(1).each { |extra| duplicate!(purchase, extra, payment.stripe_payment_intent_id) }
      end
    end
  end

  # A refund or dispute. Access lasts only while a payment for the current period stands: another
  # standing payment takes over without touching the enrollment, and with none left access ends.
  # A payment that never counted, or counted for a period that has ended, never changes access.
  def self.reversed!(purchase, changed, held, current_term, others, previous)
    recorded = previous.present? && previous == changed.stripe_payment_intent_id
    gave_access = purchase.status == "paid" && !purchase.fulfillment_needs_attention? && recorded
    # A purchase counts as paid only while one of its payments stands.
    if purchase.payment_attempts.none? { |attempt| attempt.outcome == "paid" } &&
        (purchase.status.in?(%w[paid disputed refunded]) || changed.current? || recorded)
      purchase.update!(status: changed.outcome, checkout_url: nil)
    end
    return unless current_term && changed.access_period == current_term

    if held.any?
      hand_over!(purchase, held.first, previous) if gave_access
      return
    end
    extra = takeover_payment(others, current_term, except: changed)
    if extra
      hand_over!(extra.course_purchase, extra, previous) if gave_access
    else
      purchase.user.enrollments.where(cohort_id: purchase.cohort_id).update_all(status: Enrollment.statuses.fetch("dropped"), updated_at: Time.current)
    end
  end

  # A dispute closed in the school's favor: the payment counts again and staff get a note. Access
  # stays as it is; a second payment for the same period gets a refund prompt from the sync.
  def self.dispute_won!(purchase, changed, current_term)
    intent = changed.stripe_payment_intent_id
    # A purchase waiting for staff stays waiting, paid again, so it can still be fulfilled.
    if flagged?(purchase) && changed.outcome == "paid" && purchase.stripe_payment_intent_id == intent && purchase.status.in?(%w[disputed refunded])
      purchase.update!(status: "paid", checkout_url: nil)
    end
    ended = changed.access_period && changed.access_period != current_term
    access = if ended || purchase.live_access?
      "Course access did not change."
    else
      "The learner doesn’t have access now. Restore it if they should."
    end
    CoursePaymentEvent.report!(purchase, "dispute-won-#{changed.reference}-#{Time.current.to_i}",
      "The dispute on payment #{intent} closed in the school’s favor. #{access}",
      stripe_payment_intent_id: intent, resolved_at: Time.current, resolution_note: "Staff decide about access", stripe_states: { paid: intent })
  end

  # Whether a payment already counted for this purchase: it gave access, carried it or was flagged as extra.
  def self.counted?(purchase, attempt)
    intent = attempt.stripe_payment_intent_id
    return true if (intent.present? && purchase.stripe_payment_intent_id == intent) || purchase.access_periods.key?(attempt.reference) ||
      purchase.payment_events.exists?(event_key: "duplicate-#{attempt.reference}")

    # A payment that handed access to another one, or took it over, counted too.
    like = ActiveRecord::Base.method(:sanitize_sql_like)
    handovers = CoursePaymentEvent.where(course_purchase_id: purchase.related_purchases.select(:id))
    handovers.where("event_key LIKE ?", "transfer-#{like.call(attempt.reference)}-%").exists? ||
      (intent.present? && handovers.where("event_key LIKE ?", "transfer-%-#{like.call(intent)}").exists?)
  end

  # Purchases from before access periods were recorded: each purchase's own payment counts for a
  # period of its own, in purchase order, so later decisions use one set of rules.
  def self.record_earlier_periods!(purchase)
    family = purchase.related_purchases.order(:id).to_a.map { |item| item.id == purchase.id ? purchase : item }
    legacy = family.none? { |item| item.access_periods.any? }

    family.each do |item|
      next unless item.status.in?(%w[paid refunded disputed]) && item.stripe_payment_intent_id && !flagged?(item)
      # Once periods are recorded, only a purchase a previous release settled during a rollback
      # (paid, with no period of its own) still needs one.
      next unless legacy || (item.status == "paid" && item.access_periods.empty?)

      # Purchases from before this release may have no payment rows yet, or rows a previous release
      # never settled.
      payment = item.payment_attempts.detect { |attempt| attempt.stripe_payment_intent_id == item.stripe_payment_intent_id }
      payment ||= CoursePaymentAttempt.capture!(item) if item.payment_attempts.empty?
      # A previous release may have settled the open checkout before its payment was saved on it.
      if payment.nil? && !CoursePaymentAttempt.exists?(stripe_payment_intent_id: item.stripe_payment_intent_id)
        payment = item.payment_attempts.detect do |attempt|
          attempt.current? && attempt.stripe_payment_intent_id.blank? &&
            (attempt.stripe_session_id.blank? || item.stripe_session_id.blank? || attempt.stripe_session_id == item.stripe_session_id)
        end
        payment&.stripe_payment_intent_id = item.stripe_payment_intent_id
      end
      next unless payment

      payment.assign_attributes(outcome: item.status, expire_required: false) if payment.outcome.in?(%w[pending processing expired])
      payment.save! if payment.changed?
      item.assign_access_period(payment, item.created_at.utc.iso8601(6))
      item.save!
    end

    # An extra payment flagged before periods were recorded duplicated the newest period.
    term = family.flat_map { |item| item.access_periods.values }.max
    return unless legacy && term

    family.each do |item|
      extras = item.payment_attempts.select do |attempt|
        attempt.outcome.in?(%w[paid refunded disputed]) && !item.access_periods.key?(attempt.reference) &&
          item.payment_events.exists?(event_key: "duplicate-#{attempt.reference}")
      end
      next if extras.empty?

      extras.each { |attempt| item.assign_access_period(attempt, term) }
      item.save!
    end
  end

  # Each purchase is paid while one of its payments stands, and records a standing payment when it
  # can. For each period, one standing payment covers it and every other one has a refund prompt.
  # Access is never changed here.
  def self.sync_family!(purchase)
    family = purchase.related_purchases.order(:id).to_a.map { |item| item.id == purchase.id ? purchase : item }
    term = purchase.current_access_term
    return unless term

    family.each { |item| item.payment_attempts.reset }
    family.each do |item|
      next if flagged?(item) || !item.status.in?(%w[paid refunded disputed])

      paid = item.payment_attempts.select { |attempt| attempt.outcome == "paid" }
      recorded = if item.stripe_payment_intent_id.present?
        item.payment_attempts.detect { |attempt| attempt.stripe_payment_intent_id == item.stripe_payment_intent_id }
      end
      if paid.empty?
        # Only a recorded refund or dispute says how the purchase ended.
        item.update!(status: recorded.outcome, checkout_url: nil) if recorded&.reversed? && item.status != recorded.outcome
        next
      end
      if recorded.nil? || recorded.reversed?
        replacement = paid.select { |attempt| attempt.access_period == term }.min_by(&:id)
        covered = family.any? { |other| other != item && other.granting_attempt&.access_period == term }
        if replacement && !covered
          # The purchase records the payment that now covers it, with the terms it was sold with.
          replacement.association(:course_purchase).target = item
          replacement.apply_terms!
          item.assign_attributes(stripe_payment_intent_id: replacement.stripe_payment_intent_id)
        end
      end
      item.update!(status: "paid", checkout_url: nil) if item.status != "paid" || item.changed?
    end

    standing = family.flat_map { |item| item.payment_attempts.select { |attempt| attempt.outcome == "paid" && attempt.access_period } }
    recorded = family.filter_map(&:granting_attempt)
    extras = standing.group_by(&:access_period).flat_map do |_period, payments|
      carrier = (recorded & payments).min_by(&:id) || payments.min_by(&:id)
      (payments - [ carrier ]).each { |extra| duplicate!(extra.course_purchase, extra, carrier.stripe_payment_intent_id) }
      payments - [ carrier ]
    end
    family.each do |item|
      item.payment_events.unresolved.where("event_key LIKE 'duplicate-%'").find_each do |prompt|
        payment = item.payment_attempts.detect { |attempt| prompt.event_key == "duplicate-#{attempt.reference}" }
        next if payment.nil? || extras.include?(payment) || (payment.outcome == "paid" && payment.access_period.nil?)

        prompt.update!(resolved_at: Time.current, resolution_note: payment.reversed? ? "Payment #{payment.outcome}" : "Now covers the period",
          stripe_states: { payment.stripe_payment_intent_id => payment.outcome })
      end
    end
  end

  # A purchase staff were asked to check before it gave access, whatever its status is now.
  def self.flagged?(purchase)
    purchase.terms_snapshot.to_h.key?("fulfillment_attention")
  end

  # A held payment for the current period, on any of the given purchases, that can carry it.
  def self.takeover_payment(purchases, period, except: nil)
    purchases.to_a.flat_map(&:payment_attempts)
      .select { |attempt| attempt != except && attempt.outcome == "paid" && attempt.access_period == period }
      .min_by(&:id)
  end

  # Another standing payment now counts for the purchase. Only a new payment (`reactivate`) brings
  # back access; otherwise the enrollment is left as it is and staff hear when the learner has none.
  def self.hand_over!(purchase, payment, previous, reactivate: false, over_capacity: false)
    term = purchase.current_access_term
    unless reactivate
      CourseCheckout.close_other_sessions!(purchase)
      payment.apply_terms!
    end
    purchase.assign_access_period(payment, term) if term
    purchase.update!(status: "paid", stripe_payment_intent_id: payment.stripe_payment_intent_id, checkout_url: nil,
      **(over_capacity ? { over_capacity: true } : {}))
    settle_duplicate!(purchase, payment)
    enrollments = purchase.user.enrollments.where(cohort_id: purchase.cohort_id)
    enrollments.where(status: :dropped).update_all(status: Enrollment.statuses.fetch("active"), updated_at: Time.current) if reactivate
    intent = payment.stripe_payment_intent_id
    message = if enrollments.with_read_access.exists?
      "Payment #{previous} was reversed. Payment #{intent} now gives access. Keep this payment."
    elsif purchase.access_period_ended?(payment)
      "Payment #{previous} was reversed. Payment #{intent} now covers this purchase's ended course period. Keep this payment."
    else
      "Payment #{previous} was reversed. Payment #{intent} now covers this purchase, but the learner doesn’t have access now. " \
        "Keep this payment, and restore access if they should have it."
    end
    message += " Over capacity: review enrollment." if over_capacity
    CoursePaymentEvent.report!(purchase, "transfer-#{payment.reference}-#{previous}", message,
      resolved_at: Time.current, resolution_note: "Access moved", stripe_states: { previous: previous, paid: intent })
  end

  def self.duplicate!(purchase, payment, granting_id)
    # An extra payment counts for the period it duplicates, so it can carry that period later.
    term = purchase.current_access_term
    purchase.assign_access_period(payment, term) if term && payment.access_period.nil?
    # The buyer has paid, but only the purchase carrying the period records a granting intent.
    if purchase.status.in?(CoursePurchase::OPEN_ATTEMPT_STATUSES)
      purchase.assign_attributes(status: "paid", checkout_url: nil, checkout_expires_at: nil)
    end
    purchase.save! if purchase.changed?
    key = "duplicate-#{payment.reference}"
    # A dispute win can make a previously settled duplicate outstanding again.
    previous = purchase.payment_events.find_by(event_key: key)
    previous.update!(event_key: "settled-#{previous.id}") if previous&.resolved_at
    message = "Payment #{granting_id} covers this course period. Check Stripe and refund only the extra payment #{payment.stripe_payment_intent_id} if still outstanding."
    unless purchase.live_access? || purchase.access_period_ended?(payment)
      message += " The learner doesn’t have access now. Restore it if they should."
    end
    event = CoursePaymentEvent.report!(purchase, key, message, stripe_payment_intent_id: payment.stripe_payment_intent_id)
    # An open prompt keeps up when another payment comes to cover the period. Staff were already told.
    event.update!(message: message) if !event.previously_new_record? && event.resolved_at.nil? && event.message != message
    event
  end

  def self.settle_duplicate!(purchase, payment)
    purchase.payment_events.unresolved.find_by(event_key: "duplicate-#{payment.reference}")&.update!(
      resolved_at: Time.current, resolution_note: payment.reversed? ? "Payment #{payment.outcome}" : "Now gives access",
      stripe_states: { payment.stripe_payment_intent_id => payment.outcome })
  end

  def self.grant!(purchase, payment, school, transfer_from:)
    intent_id = payment.stripe_payment_intent_id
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
        CheckoutGuidelineReceipt.copy_to_membership!(membership)
        context = SchoolContext.from_membership(membership)
      end
      # Never refuse or drop a paid learner if a late/expired session or
      # concurrent enrollment fills the cap: enroll anyway and alert admins.
      over_capacity = cohort.seat_limit.present? &&
        cohort.seats_taken(excluding_user_id: purchase.user_id) >= cohort.seat_limit
      if transfer_from && purchase.user.enrollments.unexpired.exists?(cohort_id: cohort.id)
        return hand_over!(purchase, payment, transfer_from, reactivate: true, over_capacity: over_capacity)
      end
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
    # Each grant starts a new access period for the payment that pays for it.
    snapshot[CoursePurchase::ACCESS_PERIODS] = purchase.access_periods.merge(payment.reference => fulfilled_at.utc.iso8601(6))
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
      report_granted!(purchase, intent_id, over_capacity, fixed_window_elapsed)
    elsif over_capacity || fixed_window_elapsed
      # Persist durable in-app admin notifications inside the fulfillment
      # transaction so a post-commit crash or delivery error cannot lose them.
      durable_notifications = NotificationDeliveryService.admin_alert(purchase, push: false)
      if durable_notifications.present?
        PushNotificationJob.perform_later("CoursePurchase", purchase.id, durable_notifications.map(&:id))
      elsif CoursePaymentEvent.optional_delivery?
        # During a dispute with no admin to tell, keep the review in the payment inbox.
        report_granted!(purchase, intent_id, over_capacity, fixed_window_elapsed)
      else
        raise CoursePaymentEvent::DeliveryFailed
      end
    else
      # Deferred until this lock's transaction commits; a webhook replay returns above.
      AdminAlertJob.perform_later("CoursePurchase", purchase.id)
    end
  end

  # Informational: it never holds up a later checkout.
  def self.report_granted!(purchase, intent_id, over_capacity, fixed_window_elapsed)
    notes = [ ("Over capacity: review enrollment." if over_capacity),
      ("The fixed access window ended before payment settled: review or extend enrollment." if fixed_window_elapsed) ].compact
    CoursePaymentEvent.report!(purchase, "granted-#{intent_id}", "Payment #{intent_id} now gives access. #{notes.join(' ')}",
      stripe_payment_intent_id: intent_id, resolved_at: Time.current, resolution_note: "Access granted; review enrollment",
      stripe_states: { paid: intent_id })
  end

  def self.flag_for_attention!(purchase, intent_id, reason)
    purchase.update!(
      status: "paid", stripe_payment_intent_id: intent_id,
      terms_snapshot: purchase.terms_snapshot.to_h.merge("fulfillment_attention" => reason)
    )
    Rails.logger.warn("[CoursePurchaseFulfillment] needs_attention purchase_id=#{purchase.id} reason=#{reason}")
    ids = purchase.payment_attempts.where(outcome: "paid").order(:id).pluck(:stripe_payment_intent_id)
    # A hold saved during a dispute with no admin to tell has its review but no notification.
    if purchase.notifications.exists? || purchase.payment_events.exists?([ "event_key LIKE ?", "unmatched-held-%" ])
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
    if notifications.present?
      PushNotificationJob.perform_later("CoursePurchase", purchase.id, notifications.map(&:id))
    elsif CoursePaymentEvent.optional_delivery?
      # During a dispute with no admin to tell, the review above stays in the payment inbox.
      Rails.logger.error("[CoursePurchaseFulfillment] undelivered needs_attention purchase_id=#{purchase.id}")
    else
      raise CoursePaymentEvent::DeliveryFailed
    end
  end
  private_class_method :flag_for_attention!, :report_granted!, :grant!, :reconcile!, :decide!, :reversed!, :dispute_won!, :counted?, :record_earlier_periods!, :sync_family!, :flagged?, :takeover_payment, :hand_over!, :duplicate!, :settle_duplicate!

  def self.payment_failed!(session, event:)
    CoursePaymentMatch.new(session, event: event).with_attempt { |_purchase, attempt| attempt.finish!("failed") }
  end

  def self.expired!(session, event:)
    CoursePaymentMatch.new(session, event: event).with_attempt { |_purchase, attempt| attempt.finish!("expired") }
  end
end
