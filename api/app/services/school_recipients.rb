# Canonical school recipient contract for Hafa Wave 2 (slices 4, 5, 6, 8, 9, 10).
#
# Given a school context (SchoolContext, School, Integer school_id, or any
# school-owned record responding to #school_id) and an audience, returns an
# ActiveRecord::Relation of non-archived Users who hold an active
# SchoolMembership in that school.
#
# Under activation (`SchoolContext.enabled?`):
# - Fails closed (User.none) when school_id is missing or when a passed cohort
#   belongs to a different school.
# - Every audience intersects with active SchoolMembership rows for school_id.
#
# With activation off (`ACTIVE_SCHOOL_SLUGS` empty):
# - Preserves existing CSG recipient semantics via LegacyCsgMembership.
class SchoolRecipients
  AUDIENCES = %i[school_wide staff admins cohort cohort_staff internal user].freeze
  STAFF_ROLES = %w[instructor admin].freeze
  ALL_ROLES = SchoolMembership::ROLES

  class << self
    def for(audience:, school: SchoolContext.current, cohort: nil, roles: nil, user: nil, users: nil,
      exclude: nil, include_paused: false, all_members: false)
      audience = audience.to_sym
      raise ArgumentError, "Unknown school recipient audience: #{audience.inspect}" unless AUDIENCES.include?(audience)

      relation = if SchoolContext.enabled?
        scoped_for(audience:, school_id: school_id_for(school), cohort:, roles:, user:, users:,
          include_paused:, all_members:)
      else
        legacy_for(audience:, cohort:, roles:, user:, users:, include_paused:)
      end

      apply_exclusions(relation, exclude)
    end

    def school_wide(school: SchoolContext.current, **options)
      self.for(audience: :school_wide, school: school, **options)
    end

    def staff(school: SchoolContext.current, roles: STAFF_ROLES, **options)
      self.for(audience: :staff, school: school, roles: roles, **options)
    end

    def admins(school: SchoolContext.current, **options)
      self.for(audience: :admins, school: school, **options)
    end

    def cohort(cohort:, school: SchoolContext.current, **options)
      self.for(audience: :cohort, school: school, cohort: cohort, **options)
    end

    def cohort_staff(cohort:, school: SchoolContext.current, **options)
      self.for(audience: :cohort_staff, school: school, cohort: cohort, **options)
    end

    def internal(users:, school: SchoolContext.current, roles: nil, **options)
      self.for(audience: :internal, school: school, users: users, roles: roles, **options)
    end

    def user(user:, school: SchoolContext.current, roles: nil, cohort: nil, **options)
      self.for(audience: :user, school: school, user: user, roles: roles, cohort: cohort, **options)
    end

    def eligible?(user:, school: SchoolContext.current, roles: nil, cohort: nil)
      return false if user.nil?

      self.user(user: user, school: school, roles: roles, cohort: cohort).exists?
    end

    def school_id_for(school)
      case school
      when nil then nil
      when Integer then school
      when School then school.id
      when SchoolContext then school.school_id
      else
        school.respond_to?(:school_id) ? school.school_id : nil
      end
    end

    # Returns { user_id => role } for active memberships in `school`.
    # Only used under activation; flag-off callers keep user.role directly.
    def roles_by_user_id(user_ids:, school: SchoolContext.current)
      sid = school_id_for(school)
      ids = Array(user_ids).compact.uniq
      return {} if sid.nil? || ids.empty?

      SchoolMembership.active.where(school_id: sid, user_id: ids).pluck(:user_id, :role).to_h
    end

    private

    def scoped_for(audience:, school_id:, cohort:, roles:, user:, users:, include_paused:, all_members:)
      return User.none unless school_id

      case audience
      when :school_wide
        scoped_school_wide(school_id, all_members: all_members)
      when :staff
        scoped_members(school_id, roles: normalize_roles(roles, default: STAFF_ROLES))
      when :admins
        scoped_members(school_id, roles: %w[admin])
      when :cohort
        scoped_cohort(school_id, cohort, include_paused: include_paused)
      when :cohort_staff
        scoped_cohort_staff(school_id, cohort)
      when :internal
        scoped_internal(school_id, users, roles: roles)
      when :user
        scoped_user(school_id, user, roles: roles, cohort: cohort)
      end
    end

    def scoped_members(school_id, roles: nil)
      memberships = SchoolMembership.active.where(school_id: school_id)
      memberships = memberships.where(role: roles) if roles
      User.not_archived.where(id: memberships.select(:user_id))
    end

    def scoped_school_wide(school_id, all_members:)
      return scoped_members(school_id) if all_members

      enrolled_ids = Enrollment.active.where(school_id: school_id).select(:user_id)
      active_students = scoped_members(school_id).where(id: enrolled_ids)
      active_staff = scoped_members(school_id, roles: STAFF_ROLES)
      active_students.or(active_staff)
    end

    def scoped_cohort(school_id, cohort, include_paused:)
      return User.none unless cohort && cohort_matches_school?(cohort, school_id)

      enrollments = cohort.enrollments
      enrollments = enrollments.where(school_id: school_id) if cohort.school_id.present?
      enrollments = if include_paused
        enrollments.with_read_access.where(status: %i[active paused])
      else
        enrollments.active
      end

      scoped_members(school_id).where(id: enrollments.select(:user_id))
    end

    def scoped_cohort_staff(school_id, cohort)
      admins = scoped_members(school_id, roles: %w[admin])
      return admins unless cohort
      return User.none unless cohort_matches_school?(cohort, school_id)

      assignments = cohort.cohort_instructor_assignments
      assignments = assignments.where(school_id: school_id) if cohort.school_id.present?
      instructors = scoped_members(school_id, roles: %w[instructor]).where(id: assignments.select(:user_id))
      admins.or(instructors)
    end

    def scoped_internal(school_id, users, roles:)
      candidate_ids = extract_user_ids(users)
      return User.none if candidate_ids.is_a?(Array) && candidate_ids.empty?

      requested_roles = roles ? normalize_roles(roles, default: ALL_ROLES) : nil
      scoped_members(school_id, roles: requested_roles).where(id: candidate_ids)
    end

    def scoped_user(school_id, user, roles:, cohort:)
      target_id = extract_single_id(user)
      return User.none unless target_id

      if cohort
        return User.none unless cohort_matches_school?(cohort, school_id)

        if roles && (normalize_roles(roles, default: ALL_ROLES) - STAFF_ROLES).empty?
          return scoped_cohort_staff(school_id, cohort).where(id: target_id)
        end

        return scoped_cohort(school_id, cohort, include_paused: false)
          .or(scoped_cohort_staff(school_id, cohort))
          .where(id: target_id)
      end

      requested_roles = roles ? normalize_roles(roles, default: ALL_ROLES) : nil
      scoped_members(school_id, roles: requested_roles).where(id: target_id)
    end

    def legacy_for(audience:, cohort:, roles:, user:, users:, include_paused:)
      case audience
      when :school_wide
        active_student_ids = Enrollment.active.select(:user_id)
        User.not_archived.where(id: active_student_ids).or(LegacyCsgMembership.staff_recipients(User.not_archived)).distinct
      when :staff
        LegacyCsgMembership.staff_recipients(User.not_archived, roles: normalize_roles(roles, default: STAFF_ROLES).map(&:to_sym))
      when :admins
        LegacyCsgMembership.staff_recipients(User.not_archived, roles: :admin)
      when :cohort
        return User.none unless cohort

        enrollments = include_paused ? cohort.enrollments.with_read_access.where(status: %i[active paused]) : cohort.enrollments.active
        User.not_archived.where(id: enrollments.select(:user_id))
      when :cohort_staff
        LegacyCsgMembership.cohort_staff_recipients(cohort)
      when :internal
        candidate_ids = extract_user_ids(users)
        return User.none if candidate_ids.is_a?(Array) && candidate_ids.empty?

        people = User.not_archived.where(id: candidate_ids)
        roles ? LegacyCsgMembership.staff_recipients(people, roles: normalize_roles(roles, default: STAFF_ROLES).map(&:to_sym)) : people
      when :user
        target_id = extract_single_id(user)
        return User.none unless target_id

        people = User.not_archived.where(id: target_id)
        roles ? LegacyCsgMembership.staff_recipients(people, roles: normalize_roles(roles, default: STAFF_ROLES).map(&:to_sym)) : people
      end
    end

    def cohort_matches_school?(cohort, school_id)
      cohort.school_id.nil? || cohort.school_id == school_id
    end

    def normalize_roles(roles, default:)
      return default if roles.nil?

      Array(roles).map(&:to_s) & ALL_ROLES
    end

    def extract_single_id(value)
      case value
      when User then value.id
      when Integer then value
      when String then value.match?(/\A\d+\z/) ? value.to_i : nil
      end
    end

    def extract_user_ids(values)
      return [] if values.nil?
      return values.reorder(nil).select(:id) if values.is_a?(ActiveRecord::Relation) && values.klass == User
      return values if values.is_a?(ActiveRecord::Relation)

      Array(values).filter_map { |item| extract_single_id(item) }.uniq
    end

    def apply_exclusions(relation, exclude)
      return relation if exclude.nil?

      excluded_ids = Array(exclude).filter_map { |item| extract_single_id(item) }.uniq
      excluded_ids.empty? ? relation : relation.where.not(id: excluded_ids)
    end
  end
end
