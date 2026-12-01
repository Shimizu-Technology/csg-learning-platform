# Canonical school recipient contract for Hafa Wave 2 (slices 4, 5, 6, 8, 9, 10).
#
# Given a school context (SchoolContext, School, Integer school_id, or any
# school-owned record responding to #school_id) and an audience, returns an
# ActiveRecord::Relation of non-archived Users who hold an active
# SchoolMembership in that school.
#
# Under activation (`SchoolContext.enabled?`):
# - Fails closed (User.none) when school_id is missing or when a passed cohort
#   is unowned (`cohort.school_id.nil?`) or belongs to a different school.
# - Missing `cohort:` on `:cohort_staff` raises ArgumentError; any school-wide
#   admin fallback must be explicit at the caller via `SchoolRecipients.admins`.
# - Empty or unknown `roles:` lists raise ArgumentError; valid role filters are
#   intersected after resolving the audience (including cohort audiences).
# - Every audience intersects with active SchoolMembership rows for school_id.
#
# With activation off (`ACTIVE_SCHOOL_SLUGS` empty):
# - Preserves existing CSG recipient semantics via LegacyCsgMembership.
class SchoolRecipients
  AUDIENCES = %i[school_wide staff admins cohort cohort_staff internal user].freeze
  STAFF_ROLES = %w[instructor admin].freeze
  ALL_ROLES = SchoolMembership::ROLES - %w[observer]

  class << self
    def for(audience:, school: SchoolContext.current, cohort: nil, roles: nil, user: nil, users: nil,
      exclude: nil, include_paused: false, all_members: false)
      audience = audience.to_sym
      raise ArgumentError, "Unknown school recipient audience: #{audience.inspect}" unless AUDIENCES.include?(audience)
      raise ArgumentError, "cohort is required for :cohort_staff audience" if audience == :cohort_staff && cohort.nil?

      requested_roles = roles.nil? ? nil : validate_roles!(roles)

      relation = if SchoolContext.enabled?
        scoped_for(audience:, school_id: school_id_for(school), cohort:, roles: requested_roles, user:, users:,
          include_paused:, all_members:)
      else
        legacy_for(audience:, cohort:, roles: requested_roles, user:, users:, include_paused:)
          .where.not(id: legacy_observer_ids)
      end

      relation = AppReviewIsolation.exclude_reviewer(relation) if audience == :school_wide
      apply_exclusions(relation, exclude)
    end

    def school_wide(school: SchoolContext.current, roles: nil, **options)
      self.for(audience: :school_wide, school: school, roles: roles, **options)
    end

    def staff(school: SchoolContext.current, roles: STAFF_ROLES, **options)
      self.for(audience: :staff, school: school, roles: roles, **options)
    end

    def admins(school: SchoolContext.current, **options)
      self.for(audience: :admins, school: school, **options)
    end

    def cohort(cohort:, school: SchoolContext.current, roles: nil, **options)
      self.for(audience: :cohort, school: school, cohort: cohort, roles: roles, **options)
    end

    def cohort_staff(cohort:, school: SchoolContext.current, roles: nil, **options)
      self.for(audience: :cohort_staff, school: school, cohort: cohort, roles: roles, **options)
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

    def legacy_observer_ids
      legacy_members = SchoolMembership.where(school_id: School::CSG_ID).where.not(role: :observer)
      SchoolMembership.observer.where.not(user_id: legacy_members.select(:user_id)).select(:user_id)
    end

    private

    def scoped_for(audience:, school_id:, cohort:, roles:, user:, users:, include_paused:, all_members:)
      return User.none unless school_id

      case audience
      when :school_wide
        intersect_roles(scoped_school_wide(school_id, all_members: all_members), school_id, roles)
      when :staff
        effective_roles = roles ? (roles & STAFF_ROLES) : STAFF_ROLES
        return User.none if effective_roles.empty?

        scoped_members(school_id, roles: effective_roles)
      when :admins
        effective_roles = roles ? (roles & %w[admin]) : %w[admin]
        return User.none if effective_roles.empty?

        scoped_members(school_id, roles: effective_roles)
      when :cohort
        intersect_roles(scoped_cohort(school_id, cohort, include_paused: include_paused), school_id, roles)
      when :cohort_staff
        intersect_roles(scoped_cohort_staff(school_id, cohort), school_id, roles)
      when :internal
        scoped_internal(school_id, users, roles: roles)
      when :user
        scoped_user(school_id, user, roles: roles, cohort: cohort)
      end
    end

    def scoped_members(school_id, roles: nil)
      memberships = SchoolMembership.active.where(school_id: school_id).where.not(role: :observer)
      memberships = memberships.where(role: roles) if roles
      User.not_archived.where(id: memberships.select(:user_id))
    end

    def intersect_roles(relation, school_id, roles)
      return relation if roles.nil?

      relation.where(id: scoped_members(school_id, roles: roles).select(:id))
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

      enrollments = cohort.enrollments.where(school_id: school_id)
      enrollments = if include_paused
        enrollments.with_read_access.where(status: %i[active paused])
      else
        enrollments.active
      end

      scoped_members(school_id).where(id: enrollments.select(:user_id))
    end

    def scoped_cohort_staff(school_id, cohort)
      return User.none unless cohort && cohort_matches_school?(cohort, school_id)

      admins = scoped_members(school_id, roles: %w[admin])
      assignments = cohort.cohort_instructor_assignments.where(school_id: school_id)
      instructors = scoped_members(school_id, roles: %w[instructor]).where(id: assignments.select(:user_id))
      admins.or(instructors)
    end

    def scoped_internal(school_id, users, roles:)
      candidate_ids = extract_user_ids(users)
      return User.none if candidate_ids.is_a?(Array) && candidate_ids.empty?

      scoped_members(school_id, roles: roles).where(id: candidate_ids)
    end

    def scoped_user(school_id, user, roles:, cohort:)
      target_id = extract_single_id(user)
      return User.none unless target_id

      if cohort
        return User.none unless cohort_matches_school?(cohort, school_id)

        audience = scoped_cohort(school_id, cohort, include_paused: false)
          .or(scoped_cohort_staff(school_id, cohort))
          .where(id: target_id)
        return intersect_roles(audience, school_id, roles)
      end

      scoped_members(school_id, roles: roles).where(id: target_id)
    end

    def legacy_for(audience:, cohort:, roles:, user:, users:, include_paused:)
      case audience
      when :school_wide
        active_student_ids = Enrollment.active.select(:user_id)
        base = User.not_archived.where(id: active_student_ids).or(LegacyCsgMembership.staff_recipients(User.not_archived)).distinct
        roles ? LegacyCsgMembership.with_role(base, roles.map(&:to_sym)) : base
      when :staff
        effective_roles = roles ? (roles & STAFF_ROLES) : STAFF_ROLES
        return User.none if effective_roles.empty?

        LegacyCsgMembership.staff_recipients(User.not_archived, roles: effective_roles.map(&:to_sym))
      when :admins
        effective_roles = roles ? (roles & %w[admin]) : %w[admin]
        return User.none if effective_roles.empty?

        LegacyCsgMembership.staff_recipients(User.not_archived, roles: :admin)
      when :cohort
        return User.none unless cohort

        enrollments = include_paused ? cohort.enrollments.with_read_access.where(status: %i[active paused]) : cohort.enrollments.active
        base = User.not_archived.where(id: enrollments.select(:user_id))
        roles ? LegacyCsgMembership.with_role(base, roles.map(&:to_sym)) : base
      when :cohort_staff
        base = LegacyCsgMembership.cohort_staff_recipients(cohort)
        roles ? LegacyCsgMembership.with_role(base, roles.map(&:to_sym)) : base
      when :internal
        candidate_ids = extract_user_ids(users)
        return User.none if candidate_ids.is_a?(Array) && candidate_ids.empty?

        people = User.not_archived.where(id: candidate_ids)
        roles ? LegacyCsgMembership.with_role(people, roles.map(&:to_sym)) : people
      when :user
        target_id = extract_single_id(user)
        return User.none unless target_id

        people = User.not_archived.where(id: target_id)
        roles ? LegacyCsgMembership.with_role(people, roles.map(&:to_sym)) : people
      end
    end

    def cohort_matches_school?(cohort, school_id)
      cohort.school_id.present? && cohort.school_id == school_id
    end

    def validate_roles!(roles)
      raw = Array(roles).map(&:to_s)
      raise ArgumentError, "roles must not be empty" if raw.empty?

      invalid = raw - ALL_ROLES
      raise ArgumentError, "Unknown school recipient roles: #{invalid.join(', ')}" if invalid.any?

      raw.uniq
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
