module CohortEmails
  class SignerResolver
    SCHOOL_ROLE = "school".freeze

    def self.staff_for(cohort)
      assigned = CohortInstructorAssignment.where(school_id: cohort.school_id, cohort_id: cohort.id).select(:user_id)
      memberships = SchoolMembership.active.where(school_id: cohort.school_id)
      memberships = memberships.admin.or(memberships.instructor.where(user_id: assigned))
      User.where(archived_at: nil, id: memberships.select(:user_id))
        .where("users.clerk_id IS NULL OR left(users.clerk_id, 8) <> ?", "pending_")
        .where.not(id: DataDeletionRequest.status_completed.select(:user_id))
    end

    def self.assignments_for(cohort)
      CohortEmailRoleAssignment.where(school_id: cohort.school_id, cohort_id: cohort.id)
    end

    def initialize(cohort, school:, setting:, assignments: nil, locked_users: nil)
      @cohort = cohort
      @school = school
      @assignments = assignments
      @locked_users = locked_users
      @roles = SchoolDefaults.new(setting&.cohort_email_defaults).roles.deep_merge(ClassDefaults.for(cohort).fetch("roles", {}))
    end

    attr_reader :roles

    def resolve(role_keys)
      role_keys.uniq.map { |key| resolve_role(key) }
    end

    def staff
      @staff ||= if @locked_users
        eligible_ids = self.class.staff_for(@cohort).where(id: @locked_users.map(&:id)).pluck(:id).to_set
        @locked_users.select { |user| eligible_ids.include?(user.id) }.index_by(&:id)
      else
        self.class.staff_for(@cohort).order(:first_name, :last_name, :id).index_by(&:id)
      end
    end

    def revision
      rows = assignments.values.sort_by(&:id).map do |assignment|
        [ assignment.id, assignment.role_key, assignment.staff_user_id, assignment.title_override, assignment.updated_at.iso8601(6) ]
      end
      Digest::SHA256.hexdigest([ @cohort.id, rows ].to_json)
    end

    private

    def assignments
      @assignments ||= self.class.assignments_for(@cohort).index_by(&:role_key)
    end

    def resolve_role(key)
      role = roles[key]
      assignment = assignments[key] unless key == SCHOOL_ROLE
      result = { role_key: key, staff_user_id: assignment&.staff_user_id, title_override: assignment&.title_override,
        signature: nil, issue: nil }

      result.merge!(
        if !role
          { issue: issue("unknown_sender_role", "Choose a sender role from this school.") }
        elsif key == SCHOOL_ROLE
          { signature: { name: SchoolBranding.for_school(@school).name, title: role["title"] } }
        elsif !assignment
          { issue: issue("unmapped_signer", "Choose a signer for #{role.fetch('label')}.") }
        elsif (person = staff[assignment.staff_user_id])
          { signature: { name: person.full_name, title: assignment.title_override || role["title"] } }
        else
          { issue: issue("unavailable_signer", "Choose a current staff member for #{role.fetch('label')}.") }
        end
      )
    end

    def issue(code, message) = { code: code, message: message }
  end
end
