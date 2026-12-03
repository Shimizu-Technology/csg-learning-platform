class AttendancePolicy
  def initialize(user, cohort, context:)
    @user = user
    @cohort = cohort
    @context = context
  end

  def take?
    in_school? && @user.can_teach_cohort?(@cohort, context: @context)
  end
  alias_method :edit?, :take?

  def observe?
    @context&.observer? && in_school? && @context.can_access_cohort?(@user, @cohort)
  end

  def read_own?
    in_school? && SchoolContext.role_for(@user, context: @context) == "student"
  end

  private

  def in_school?
    return @context.for_user?(@user) && @context.owns?(@cohort) if @context

    !SchoolContext.enabled? && @cohort.school_id == School::CSG_ID
  end
end
