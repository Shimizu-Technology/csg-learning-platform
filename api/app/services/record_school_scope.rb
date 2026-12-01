# The viewer's role and school for the record services built for one viewer:
# search, peek cards, related panels, usage and detail pages (Wave 2, slice 7).
#
# Flag off: the stored role and the legacy relations, unchanged. Under
# activation: the role the viewer holds in the request's school, and every
# lookup starts from that school's rows. A request without a school for this
# viewer has no role, so every staff check fails and every scope is empty.
module RecordSchoolScope
  private

  def school_scoped? = SchoolContext.enabled?

  def school_context
    return @school_context if defined?(@school_context)

    context = SchoolContext.current if school_scoped?
    @school_context = context if context&.for_user?(@viewer)
  end

  def viewer_role
    school_scoped? ? school_context&.role : @viewer&.role
  end

  def viewer_staff? = %w[admin instructor].include?(viewer_role)
  def viewer_admin? = viewer_role == "admin"

  # `model`'s rows in the school under activation; every row flag off.
  def school_rows(model)
    return model.all unless school_scoped?

    school_context ? school_context.scope(model) : model.none
  end

  # The viewer's own enrollments, in the school under activation.
  def viewer_enrollments
    return @viewer.enrollments unless school_scoped?

    school_context ? school_context.enrollments_for(@viewer) : Enrollment.none
  end

  # Users holding one of `roles` in the school, or the stored role flag off.
  def users_with_school_role(*roles)
    return User.where(role: roles) unless school_scoped?
    return User.none unless school_context

    User.where(id: school_context.memberships.where(role: roles.map(&:to_s)).select(:user_id))
  end

  # SQL for "this users column is an admin": the stored role flag off, an
  # admin membership in the school under activation.
  def admin_user_sql(column)
    unless school_scoped?
      return ApplicationRecord.sanitize_sql_array([ "EXISTS (SELECT 1 FROM users admin_users WHERE admin_users.id = #{column} AND admin_users.role = ?)", User.roles[:admin] ])
    end
    return "FALSE" unless school_context

    ApplicationRecord.sanitize_sql_array([
      "EXISTS (SELECT 1 FROM school_memberships WHERE school_memberships.user_id = #{column} AND school_memberships.school_id = ? AND school_memberships.role = 'admin')",
      school_context.school_id
    ])
  end
end
