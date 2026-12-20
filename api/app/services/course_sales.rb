class CourseSales
  def self.changes(cohort)
    changes = cohort.saved_changes.slice("public_checkout_enabled", "checkout_test_student_id")
    if cohort.saved_change_to_settings?
      before, after = cohort.saved_change_to_settings.map { |settings| settings.to_h["offering_price_verified"].present? }
      changes["offering_price_verified"] = [ before, after ] if before != after
    end
    changes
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

  # Called after the cohort has been locked and reloaded.
  def assign!(params, students:)
    if params.key?(:sales_revision) && params[:sales_revision] != revision
      raise ArgumentError, "Sales changed. Reload settings before trying again."
    end
    return unless params.key?(:test_student_email)

    raise ArgumentError, "Reload sales settings before changing the test student." unless params.key?(:sales_revision)
    raise ArgumentError, "Choose a self-paced course." unless @cohort.purchase_terms_required?

    email = params[:test_student_email]
    student = find_student!(students, email) unless email.nil?
    return if @cohort.checkout_test_student_id == student&.id

    reason = unresolved_reason
    raise ArgumentError, reason if reason

    @cohort.checkout_test_student = student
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
    people = AppReviewIsolation.exclude_reviewer(students).where("LEFT(clerk_id, 8) <> 'pending_'")
    student = people.find_by("LOWER(email) = ?", email.strip.downcase) if email.is_a?(String) && email.present?
    raise ArgumentError, "Enter the exact email of an active student at this school." unless student

    student
  end

  def revision
    @cohort.feature_switch_changes.where(%q("after" ? 'public_checkout_enabled' OR "after" ? 'checkout_test_student_id')).maximum(:id) || 0
  end

  def unresolved_reason
    return unless @cohort.checkout_test_student_id
    return if @cohort.course_purchases.where(user_id: @cohort.checkout_test_student_id).all?(&:resolved_for_test_release?)

    "Check Purchases. Wait for each checkout to expire unpaid or fail, or fully refund the payment before changing the test student or opening sales."
  end
end
