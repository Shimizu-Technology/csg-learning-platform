class CoursePurchase < ApplicationRecord
  PENDING_SEAT_HOLD_WINDOW = 24.hours
  OPEN_ATTEMPT_STATUSES = %w[pending failed expired].freeze

  has_many :payment_attempts, class_name: "CoursePaymentAttempt", inverse_of: :course_purchase
  has_many :payment_events, class_name: "CoursePaymentEvent"
  belongs_to :user
  belongs_to :cohort
  belongs_to :school, optional: true

  before_validation(on: :create) { self.school_id ||= cohort&.school_id }
  validate :school_matches_cohort, if: -> { new_record? || will_save_change_to_school_id? || will_save_change_to_cohort_id? }
  # Admin alerts about this record (NotificationDeliveryService.admin_alert).
  has_many :notifications, as: :notifiable, dependent: :destroy

  # Older in-flight checkouts kept the deadline only in the saved request.
  # Fall back to the legacy window when neither expiry was recorded.
  scope :holding_seat, ->(at: Time.current, use_saved_expiry: false) {
    where(status: "pending").where(
      "(course_purchases.checkout_expires_at IS NOT NULL AND course_purchases.checkout_expires_at > :now) " \
      "OR (course_purchases.checkout_expires_at IS NULL AND CASE " \
      "WHEN :use_saved_expiry AND jsonb_typeof(course_purchases.checkout_attempt #> '{params,expires_at}') = 'number' " \
      "THEN (course_purchases.checkout_attempt #>> '{params,expires_at}')::numeric > :epoch " \
      "ELSE course_purchases.updated_at > :cutoff END)",
      use_saved_expiry: use_saved_expiry, now: at, epoch: at.to_i, cutoff: at - PENDING_SEAT_HOLD_WINDOW
    )
  }

  before_validation :snapshot_terms
  validates :access_months, :support_weeks, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true

  def self.terms_snapshot_for(cohort)
    return {} unless cohort

    {
      "course_delivery" => cohort.course_delivery,
      "cohort_type" => cohort.cohort_type,
      "access_months" => cohort.guided? ? (cohort.guided_access_ends_on.present? ? nil : cohort.guided_access_months) : cohort.self_paced_access_months,
      "support_weeks" => cohort.guided? ? (cohort.guided_support_ends_on.present? ? nil : cohort.guided_support_weeks) : cohort.self_paced_support_weeks,
      "guided_access_ends_on" => cohort.guided? ? cohort.guided_access_ends_on&.iso8601 : nil,
      "guided_support_ends_on" => cohort.guided? ? cohort.guided_support_ends_on&.iso8601 : nil,
      "guided_access_ends_at" => cohort.guided? ? cohort.guided_access_ends_at&.iso8601 : nil,
      "guided_support_ends_at" => cohort.guided? ? cohort.guided_support_ends_at&.iso8601 : nil,
      "guided_access_months" => cohort.guided? ? cohort.guided_access_months : nil,
      "guided_support_weeks" => cohort.guided? ? cohort.guided_support_weeks : nil,
      # The review promised at sale, kept with the purchase.
      **(cohort.has_attribute?(:review_offer) ? cohort.course_review.transform_keys(&:to_s) : {})
    }
  end

  def snapshot_terms
    return unless cohort

    caught_up_access = access_months.nil?
    caught_up_support = support_weeks.nil?
    if cohort.guided?
      self.access_months ||= cohort.guided_access_months unless cohort.guided_access_ends_on.present?
      self.support_weeks ||= cohort.guided_support_weeks unless cohort.guided_support_ends_on.present?
    else
      self.access_months ||= cohort.self_paced_access_months
      self.support_weeks ||= cohort.self_paced_support_weeks
    end
    if terms_snapshot.blank?
      snap = self.class.terms_snapshot_for(cohort)
      # Preserve terms already saved on pre-upgrade purchases even if staff later
      # edited the cohort's current defaults.
      snap["access_months"] = access_months if access_months.present?
      snap["support_weeks"] = support_weeks if support_weeks.present?
      if cohort.guided?
        snap["guided_access_months"] = access_months if access_months.present? && snap["guided_access_ends_on"].blank?
        snap["guided_support_weeks"] = support_weeks if support_weeks.present? && snap["guided_support_ends_on"].blank?
      end
      self.terms_snapshot = snap
    elsif !cohort.guided? && (caught_up_access || caught_up_support)
      snap = terms_snapshot.dup
      snap["access_months"] = access_months if caught_up_access
      snap["support_weeks"] = support_weeks if caught_up_support
      self.terms_snapshot = snap
    end
  end

  def sold_terms
    snap = terms_snapshot.is_a?(Hash) ? terms_snapshot : {}
    if snap.key?("course_delivery")
      {
        course_delivery: snap["course_delivery"],
        cohort_type: snap["cohort_type"],
        access_months: snap["course_delivery"] == "guided" ? snap["access_months"] : (access_months || snap["access_months"]),
        support_weeks: snap["course_delivery"] == "guided" ? snap["support_weeks"] : (support_weeks || snap["support_weeks"]),
        guided_access_ends_on: parse_snapshot_date(snap["guided_access_ends_on"]),
        guided_support_ends_on: parse_snapshot_date(snap["guided_support_ends_on"]),
        guided_access_ends_at: parse_snapshot_time(snap["guided_access_ends_at"]),
        guided_support_ends_at: parse_snapshot_time(snap["guided_support_ends_at"]),
        guided_access_months: snap["guided_access_months"],
        guided_support_weeks: snap["guided_support_weeks"]
      }
    else
      {
        course_delivery: cohort&.course_delivery,
        cohort_type: cohort&.cohort_type,
        access_months: access_months || (cohort&.guided? ? (cohort.guided_access_ends_on.present? ? nil : cohort.guided_access_months) : cohort&.self_paced_access_months),
        support_weeks: support_weeks || (cohort&.guided? ? (cohort.guided_support_ends_on.present? ? nil : cohort.guided_support_weeks) : cohort&.self_paced_support_weeks),
        guided_access_ends_on: cohort&.guided? ? cohort.guided_access_ends_on : nil,
        guided_support_ends_on: cohort&.guided? ? cohort.guided_support_ends_on : nil,
        guided_access_ends_at: cohort&.guided? ? cohort.guided_access_ends_at : nil,
        guided_support_ends_at: cohort&.guided? ? cohort.guided_support_ends_at : nil,
        guided_access_months: cohort&.guided? ? (access_months || cohort.guided_access_months) : nil,
        guided_support_weeks: cohort&.guided? ? (support_weeks || cohort.guided_support_weeks) : nil
      }
    end
  end

  def sold_course_delivery
    sold_terms[:course_delivery]
  end

  def sold_eligible_for_checkout?
    terms = sold_terms
    Cohort::CHECKOUT_DELIVERIES.include?(terms[:course_delivery]) && terms[:cohort_type] != "alumni"
  end

  def fulfilled_after_access_end?
    ActiveModel::Type::Boolean.new.cast(terms_snapshot&.[]("fulfilled_after_access_end")) == true
  end

  def purchase_terms_required?
    terms = sold_terms
    terms[:course_delivery] == "self_paced" && terms[:cohort_type] != "alumni" && cohort&.csg_offering? == true
  end

  def checkout_attempt_identifier
    attempt_key = checkout_attempt.is_a?(Hash) ? (checkout_attempt["key"] || checkout_attempt[:key]) : nil
    attempt_key.is_a?(String) && attempt_key.present? ? attempt_key : stripe_session_id.presence
  end

  def purchase_terms_accepted?
    return false unless has_attribute?(:purchase_terms_acceptance)

    attempt_id = checkout_attempt_identifier
    return false unless attempt_id

    PurchaseTermsAcceptance.recorded?(purchase_terms_acceptance, attempt_id: attempt_id)
  end

  # Use the saved policy even if staff later add or remove a seat limit.
  def seat_deadline
    return unless checkout_attempt&.[]("limited_seats")

    Time.at(checkout_attempt.fetch("params").fetch("expires_at"))
  end

  def seat_deadline_reached?
    seat_deadline && seat_deadline <= Time.current
  end

  def missing_session_deadline
    seat_deadline if status == "pending" && stripe_session_id.blank?
  end

  # A request with no returned session is uncertain, never proof of non-payment.
  # Leave a minute above Stripe's minimum lifetime on short checkouts.
  # For other requests keep the original margin before key pruning.
  def checkout_resumable?
    status == "pending" && stripe_session_id.blank? && checkout_attempt.present? &&
      checkout_attempt["key"].present? && checkout_attempt["params"].present? &&
      (seat_deadline ? seat_deadline > 31.minutes.from_now : Time.iso8601(checkout_attempt.fetch("requested_at")) > 23.hours.ago)
  rescue ArgumentError, KeyError, TypeError
    false
  end

  scope :needs_fulfillment_attention, -> { where(status: "paid").where("terms_snapshot ? 'fulfillment_attention'") }

  def fulfillment_needs_attention?
    status == "paid" && terms_snapshot&.key?("fulfillment_attention")
  end

  def fulfillment_instruction
    case terms_snapshot["fulfillment_attention"]
    when "school_conflict" then "Check the school assigned to this course and curriculum. Correct it and resend the payment event, or refund in Stripe."
    when "ineligible_course" then "This course cannot be sold here. Check the course and refund the payment in Stripe."
    else "Restore the buyer’s school membership and resend the payment event, or refund the payment in Stripe."
    end
  end

  def fulfillment_alert_recipients
    return SchoolRecipients.admins(school: school_id) if school_id

    User.where(id: PlatformOwner.user&.id)
  end

  def granting_attempt
    return unless stripe_payment_intent_id && status == "paid" && !fulfillment_needs_attention?

    # Only a payment that still stands; a reversed one no longer counts for the purchase.
    payment_attempts.detect { |attempt| attempt.stripe_payment_intent_id == stripe_payment_intent_id && attempt.outcome == "paid" }
  end

  def resolved_for_test_release?
    return false unless payment_attempts.all?(&:resolved?)
    return false if unmatched_payment?
    return true if status == "refunded"
    return false if stripe_payment_intent_id.present? || checkout_url.present?

    return true if payment_attempts.any? { |attempt| attempt.current? && attempt.outcome == status }

    case status
    when "expired" then stripe_session_id.present?
    when "failed" then stripe_session_id.present? || checkout_attempt.blank?
    else false
    end
  end

  def unmatched_payment?
    payment_events.any?(&:reviewable?)
  end

  # Each payment's access period, by attempt reference: set when the payment grants access,
  # duplicates the current period, or takes it over. Payments from before periods were recorded have none.
  ACCESS_PERIODS = "access_periods".freeze

  def access_periods
    periods = terms_snapshot.is_a?(Hash) ? terms_snapshot[ACCESS_PERIODS] : nil
    periods.is_a?(Hash) ? periods : {}
  end

  def assign_access_period(attempt, period)
    self.terms_snapshot = terms_snapshot.to_h.merge(ACCESS_PERIODS => access_periods.merge(attempt.reference => period))
  end

  # The newest period granted to this buyer for this course, nil when none is recorded.
  def current_access_term
    related_purchases.flat_map { |item| item.access_periods.values }.max
  end

  # A paid payment whose recorded period is over: an older period, or the current one after access ended.
  def access_period_ended?(attempt)
    period = access_periods[attempt.reference]
    return false unless period

    period != current_access_term || user.enrollments.where(cohort_id: cohort_id).where("access_expires_at <= ?", Time.current).exists?
  end

  def covers_access_period?(period)
    payment_attempts.any? { |attempt| attempt.outcome == "paid" && access_periods[attempt.reference] == period }
  end

  def related_purchases
    CoursePurchase.where(user_id: user_id, cohort_id: cohort_id, school_id: [ nil, school_id || cohort.school_id ])
  end

  def term_ended?
    current = current_access_term
    replaced = if current && access_periods.any?
      !covers_access_period?(current)
    else
      # Purchases from before access periods were recorded.
      related_purchases.where("id > ?", id).where.not(stripe_payment_intent_id: nil).exists?
    end
    replaced || user.enrollments.where(cohort_id: cohort_id).where("access_expires_at <= ?", Time.current).exists?
  end

  def live_access?
    user.enrollments.with_read_access.exists?(cohort_id: cohort_id)
  end

  def checkout_state
    return "needs_help" if status == "pending" && stripe_session_id.nil? && checkout_attempt.present? && !seat_deadline && !checkout_resumable?
    return "refunded" if status == "refunded"
    return "needs_help" if unmatched_payment? && status != "paid"
    if status != "paid" && payment_attempts.any?(&:processing?)
      return "processing"
    end
    return "needs_attention" if fulfillment_needs_attention?

    return "setup_failed" if status == "failed" && stripe_session_id.blank?
    return "starting" if status == "pending" && stripe_session_id.blank?

    status
  end

  validates :status, inclusion: { in: %w[pending paid expired failed refunded disputed] }
  validates :stripe_price_id, presence: true
  validates :price_cents, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :user_id,
    uniqueness: { scope: :cohort_id, conditions: -> { where(status: OPEN_ATTEMPT_STATUSES) } },
    if: -> { OPEN_ATTEMPT_STATUSES.include?(status) }
  validate :purchase_terms_acceptance_is_valid,
    if: -> { has_attribute?(:purchase_terms_acceptance) && will_save_change_to_purchase_terms_acceptance? && purchase_terms_acceptance.present? }

  private

  def purchase_terms_acceptance_is_valid
    errors.add(:purchase_terms_acceptance, "is incomplete") unless PurchaseTermsAcceptance.recorded?(purchase_terms_acceptance)
  end

  def school_matches_cohort
    errors.add(:school, "must match the cohort's school") if school_id && school_id != cohort&.school_id
  end

  def parse_snapshot_date(value)
    return nil if value.blank?

    Date.iso8601(value.to_s)
  rescue ArgumentError
    nil
  end

  def parse_snapshot_time(value)
    return nil if value.blank?

    Time.iso8601(value.to_s)
  rescue ArgumentError
    nil
  end
end
