class CourseSales
  def self.changes(cohort)
    changes = cohort.saved_changes.slice("public_checkout_enabled", "checkout_test_student_id")
    if cohort.saved_change_to_settings?
      before, after = cohort.saved_change_to_settings.map { |settings| settings.to_h["offering_price_verified"].present? }
      changes["offering_price_verified"] = [ before, after ] if before != after
    end
    changes
  end

  def self.lock_student!(students, email)
    student = student_by_email(students, email)
    User.lock("FOR KEY SHARE").find_by(id: student.id) if student
  end

  def self.student_by_email(students, email)
    return unless email.is_a?(String) && email.present?

    AppReviewIsolation.exclude_reviewer(students).where("LEFT(clerk_id, 8) <> 'pending_'")
      .find_by("LOWER(email) = ?", email.strip.downcase)
  end

  def initialize(cohort)
    @cohort = cohort
  end

  def details
    {
      revision: revision,
      test_student_email: @cohort.checkout_test_student&.email,
      blocked_reason: unresolved_reason
    }
  end

  STALE = "Sales changed. Reload settings before trying again."

  # A close from an older page saves nothing else. Call once every field is assigned.
  def check_stale_close!
    raise ArgumentError, STALE if @stale_close && (@cohort.changed - %w[public_checkout_enabled]).any?
  end

  # Called after the cohort has been locked and reloaded.
  def assign!(params, students:)
    # Closing never needs a current page: it only stops new checkouts.
    closing = params.key?(:public_checkout_enabled) && !@cohort.public_checkout_enabled? && !params.key?(:test_student_email)
    if params.key?(:sales_revision) && params[:sales_revision] != revision
      raise ArgumentError, STALE unless closing

      @stale_close = true
    end
    return unless params.key?(:test_student_email)

    raise ArgumentError, "Reload sales settings before changing the test student." unless params.key?(:sales_revision)
    raise ArgumentError, "Choose a self-paced course." unless @cohort.purchase_terms_required?

    email = params[:test_student_email]
    student = find_student!(students, email) unless email.nil?
    return if @cohort.checkout_test_student_id == student&.id
    if student && (student.enrollments.with_read_access.exists?(cohort: @cohort) ||
        !@cohort.course_purchases.where(user_id: student.id).all?(&:resolved_for_test_release?))
      raise ArgumentError, "This student already has this course or a purchase in progress. Choose another student."
    end

    reason = unresolved_reason
    raise ArgumentError, reason if reason

    @cohort.checkout_test_student = student
  end

  # A course that starts selling as self-paced, or that comes back after being
  # archived or finished, opens again from Course sales, after its terms and
  # readiness are checked.
  def close_when_no_longer_for_sale!
    stopped = (@cohort.will_save_change_to_status? || @cohort.will_save_change_to_start_date?) && !@cohort.active?
    return unless stopped || @cohort.will_save_change_to_course_delivery? || @cohort.will_save_change_to_cohort_type?

    @cohort.public_checkout_enabled = false if @cohort.public_checkout_enabled_in_database && @cohort.purchase_terms_required?
  end

  # Opening sales always answers the confirmation staff just read. Closing
  # never needs one, so nothing stands in the way of stopping new checkouts.
  def require_confirmation!(params)
    warning = payment_warning
    raise ArgumentError, warning if warning
    return if !@cohort.purchase_terms_required? || params.key?(:sales_revision)

    raise ArgumentError, "Reload settings, then open sales from Course sales."
  end

  def record!(actor)
    changes = self.class.changes(@cohort)
    return if changes.empty?

    before, after = changes.transform_values(&:first), changes.transform_values(&:last)
    @cohort.feature_switch_changes.create!(actor: actor, school_id: @cohort.school_id || School.csg&.id,
      before: before, after: after)
  end

  private

  def find_student!(students, email)
    self.class.student_by_email(students, email) ||
      raise(ArgumentError, "Enter the exact email of an active student at this school.")
  end

  def revision
    @cohort.feature_switch_changes.where(%q("after" ? 'public_checkout_enabled' OR "after" ? 'checkout_test_student_id')).maximum(:id) || 0
  end

  def payment_warning
    if CoursePaymentEvent.unmatched.where(course_purchase: @cohort.course_purchases).exists?
      "Check the payment alerts in Purchases before opening sales."
    end
  end

  def unresolved_reason
    warning = payment_warning
    return warning if warning
    return unless @cohort.checkout_test_student_id
    return if @cohort.course_purchases.includes(:payment_attempts, :payment_events).where(user_id: @cohort.checkout_test_student_id).all?(&:resolved_for_test_release?)

    "Check Purchases. Wait for each checkout to expire unpaid or fail, or fully refund the payment before changing the test student or opening sales."
  end
end
