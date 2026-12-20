class CoursePurchaseFulfillment
  def self.revoke!(payment_intent_id:, status:, event: nil)
    return if payment_intent_id.blank?

    intent = CourseCheckout.client.v1.payment_intents.retrieve(payment_intent_id)
    CoursePaymentMatch.new(intent, intent_id: payment_intent_id, event: event).with_attempt do |purchase, attempt|
      return if attempt.outcome == "refunded" || attempt.outcome == status

      attempt.update!(outcome: status)
      if purchase.stripe_payment_intent_id.present?
        return unless purchase.stripe_payment_intent_id == payment_intent_id
      else
        return unless attempt.current?
      end

      was_paid = purchase.status == "paid" && !purchase.fulfillment_needs_attention?
      if purchase.status.in?(CoursePurchase::OPEN_ATTEMPT_STATUSES)
        purchase.terms_snapshot = purchase.terms_snapshot.to_h.merge("reversed_before_confirmation" => true)
      end
      purchase.stripe_payment_intent_id ||= payment_intent_id
      purchase.update!(status: status)
      if was_paid
        purchase.user.with_lock do
          # Never drop an enrollment that has since been renewed by a newer paid purchase.
          newer_paid = CoursePurchase.where(user_id: purchase.user_id, cohort_id: purchase.cohort_id, status: "paid")
            .where("id > ?", purchase.id).exists?
          unless newer_paid
            purchase.user.enrollments.where(cohort: purchase.cohort).update_all(status: Enrollment.statuses.fetch("dropped"), updated_at: Time.current)
          end
        end
      end
    end
  end

  def self.fulfill!(session, event: nil)
    CoursePaymentMatch.new(session, event: event).with_attempt do |purchase, attempt|
      return if attempt.reversed? || attempt.outcome == "paid"
      if session.payment_status != "paid"
        attempt.update!(outcome: "processing") if attempt.outcome == "pending"
        return
      end

      attempt.update!(outcome: "paid")
      if purchase.status.in?(%w[paid refunded disputed]) && !purchase.terms_snapshot&.[]("reversed_before_confirmation")
        return if purchase.stripe_payment_intent_id == session.payment_intent

        return CoursePaymentEvent.report!(purchase, "duplicate-#{attempt.reference}",
          "Extra payment #{session.payment_intent}. Check its refund status in Stripe and refund only this payment if still outstanding.")
      end
      unless attempt.current?
        CourseCheckout.close_other_sessions!(purchase)
        attempt.apply_terms!
      end
      cohort = purchase.cohort
      # Membership writers lock the school before the user. Hold the FK's
      # lock in that order when a paid sale may have to restore membership.
      if SchoolContext.enabled? && (school_id = purchase.school_id || cohort.school_id)
        school = School.lock("FOR KEY SHARE").find_by(id: school_id)
      end
      context = nil
      over_capacity = false
      fixed_window_elapsed = false
      fulfilled_at = Time.current

      purchase.user.with_lock do
        cohort.with_lock do
          purchase.snapshot_terms
          raise "Checkout purchase is not eligible for in-app checkout" unless purchase.sold_eligible_for_checkout?
          # The payer may use a different receipt email. Entitlement follows the verified Clerk account that
          # created this signed Checkout Session, not the payer's receipt address.
          raise "Checkout total changed" unless session.currency == "usd" && session.amount_subtotal == purchase.price_cents

          if SchoolContext.enabled?
            unless school && cohort.school_id == school.id && cohort.curriculum.school_id == school.id
              return flag_for_attention!(purchase, session, "school_conflict")
            end

            membership = purchase.user.school_memberships.find_by(school_id: school_id)
            if purchase.user.archived? || (membership && (!membership.active? || membership.observer?))
              purchase.school_id ||= school_id
              return flag_for_attention!(purchase, session, "buyer_membership_unavailable")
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
      end

      snapshot = (purchase.terms_snapshot || {}).dup
      snapshot["fulfilled_after_access_end"] = true if fixed_window_elapsed
      purchase.school_id ||= context.school_id if context
      purchase.update!(
        status: "paid",
        stripe_payment_intent_id: session.payment_intent,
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
        if durable_notifications.any?
          PushNotificationJob.perform_later("CoursePurchase", purchase.id, durable_notifications.map(&:id))
        end
      else
        # Deferred until this lock's transaction commits; a webhook replay returns above.
        AdminAlertJob.perform_later("CoursePurchase", purchase.id)
      end
    end
  end

  def self.flag_for_attention!(purchase, session, reason)
    purchase.update!(
      status: "paid", stripe_payment_intent_id: session.payment_intent,
      terms_snapshot: purchase.terms_snapshot.to_h.merge("fulfillment_attention" => reason)
    )
    Rails.logger.warn("[CoursePurchaseFulfillment] needs_attention purchase_id=#{purchase.id} reason=#{reason}")
    notifications = NotificationDeliveryService.admin_alert(purchase, push: false)
    if notifications.any?
      PushNotificationJob.perform_later("CoursePurchase", purchase.id, notifications.map(&:id))
    end
  end
  private_class_method :flag_for_attention!

  def self.payment_failed!(session, event: nil)
    CoursePaymentMatch.new(session, event: event).with_attempt { |_purchase, attempt| attempt.finish!("failed") }
  end

  def self.expired!(session, event: nil)
    CoursePaymentMatch.new(session, event: event).with_attempt { |_purchase, attempt| attempt.finish!("expired") }
  end
end
