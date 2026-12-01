# Authorization for an already verified platform principal. The request
# snapshot carries IDs and frozen values, never a mutable User or membership.
class SchoolContext < Data.define(:user_id, :school_id, :school_slug, :membership_id, :state, :role)
  SELECTOR_HEADER = "X-School-Slug".freeze
  SELECTABLE_BRAND_FIELDS = %w[
    source school_id slug name product_name abbreviation short_name
    support_email logo_url accent_color time_zone time_zone_label platform_name
  ].freeze

  class Denied < StandardError
    attr_reader :code, :schools

    def initialize(message = "School access required", code: "school_access_required", schools: nil)
      super(message)
      @code = code
      @schools = schools
    end
  end

  # Raised in development and test when a school-scoped helper runs under
  # activation with no school: a job, webhook or console call that forgot to
  # pass one. Production reports it and fails closed instead.
  class MissingContext < StandardError; end

  # `resolved` marks a request whose school-scoped authorization already chose
  # the school, possibly none (an optional action). Anywhere else (jobs,
  # webhooks, public and account actions) a helper needs the school explicitly.
  class Request < ActiveSupport::CurrentAttributes
    attribute :context, :legacy_csg_cache, :resolved
  end

  def self.current = Request.context

  # Under activation, returns the context a school-scoped helper should use,
  # or nil to fail closed. A request that resolved no school is a real answer
  # (nil). Anywhere else, a missing context is a caller bug: derive the school
  # from the record being processed and pass it, or wrap the work in
  # SchoolContext::Request.set(context: ...).
  def self.required(context, helper)
    return context if context || Request.resolved

    error = MissingContext.new("#{helper} needs an explicit school context under activation")
    raise error if Rails.env.local?

    Rails.logger.error("[SchoolContext] #{error.message}")
    Rails.error.report(error, handled: true, source: "school_context", context: { helper: helper })
    nil
  end

  # A context for a user acting in a school outside a request: the user's
  # active membership there, or nil.
  def self.for_school(user, school_id)
    return unless user && school_id

    membership = user.school_memberships.active.includes(:school).find_by(school_id: school_id)
    from_membership(membership) if membership
  end

  def self.active_slugs
    ENV.fetch("ACTIVE_SCHOOL_SLUGS", "").split(",").map(&:strip).reject(&:empty?)
  end

  def self.enabled? = active_slugs.any?

  def self.role_for(user, context: current)
    return user&.role unless enabled?

    context.role if context&.for_user?(user)
  end

  # A supplied selector (including an empty header) must match precisely.
  # Disabled schools do not participate in implicit selection.
  def self.resolve(user:, selector: nil, optional: false, invitation: nil)
    slugs = active_slugs
    return if slugs.empty?
    raise Denied unless user&.persisted? && !user.archived? && School.csg

    if invitation
      SchoolInvitation.redeem!(user: user, selector: selector, token: invitation, active_slugs: slugs)
    end

    eligible = active_memberships(user, slugs: slugs).includes(:school).order("schools.id ASC")
    if selector.nil?
      memberships = eligible.to_a
      if memberships.size > 1
        raise Denied.new(
          "Select a school to continue",
          code: "school_selection_required",
          schools: serialize_selectable_schools(memberships, pending_for: user)
        )
      end
      membership = memberships.first
      return if optional && membership.nil?
    else
      membership = eligible.where(schools: { slug: selector }).first
    end
    raise Denied unless membership

    from_membership(membership)
  end

  def self.from_membership(membership)
    new(user_id: membership.user_id, school_id: membership.school_id, school_slug: membership.school.slug.dup.freeze,
      membership_id: membership.id, state: membership.state.dup.freeze, role: membership.role.dup.freeze)
  end

  def self.selectable_schools_for(user, slugs: active_slugs, pending: false)
    return [] if slugs.empty?
    return [] unless user&.persisted? && !user.archived? && School.csg

    serialize_selectable_schools(active_memberships(user, slugs: slugs).includes(:school).order("schools.id ASC"), pending_for: pending ? user : nil)
  end

  def self.serialize_selectable_schools(memberships, pending_for: nil)
    counts_by_school = if pending_for && memberships.size > 1
      Notification.pending_counts_for(pending_for, contexts: memberships.map { |membership| from_membership(membership) })
    else
      {}
    end

    memberships.map do |membership|
      school = membership.school
      brand = SchoolBranding.for_school(school)
      {
        **counts_by_school.fetch(school.id, {}),
        id: school.id,
        slug: school.slug,
        name: brand.name,
        short_name: brand.short_name,
        logo_url: brand.logo_url,
        accent_color: brand.accent_color,
        role: membership.role,
        brand: brand.as_json.slice(*SELECTABLE_BRAND_FIELDS)
      }
    end
  end
  private_class_method :serialize_selectable_schools

  def self.unambiguous_csg?(user)
    active_memberships(user).limit(2).pluck(:school_id) == [ School::CSG_ID ]
  end

  def self.active_memberships(user, slugs: active_slugs)
    user.school_memberships.active.joins(:school).where(schools: { slug: slugs })
  end
  private_class_method :active_memberships

  def csg? = school_id == School::CSG_ID
  def admin? = role == "admin"
  def instructor? = role == "instructor"
  def student? = role == "student"
  def observer? = role == "observer"
  def staff? = admin? || instructor?

  # Learner disclosure hook. Wire this into learner views only after Leon and
  # Jay approve the disclosure. It is intentionally absent from session data.
  def learner_observer_disclosure = nil

  def for_user?(user)
    user&.id == user_id && !user.archived?
  end

  def memberships = SchoolMembership.where(school_id: school_id)

  # Ownership columns arrive with the domain migrations. Refuse unowned rows
  # even for CSG admins. The flag-off controller paths have their own legacy scopes.
  def scope(model)
    return model.none unless model.column_names.include?("school_id")

    model.where(school_id: school_id)
  end

  def owns?(record)
    record&.has_attribute?(:school_id) && record[:school_id] == school_id
  end

  def cohorts = scope(Cohort).where(curriculum_id: scope(Curriculum).select(:id))

  def enrollments_for(user)
    Enrollment.for_school(context: self).where(user_id: user.id)
  end

  def assignments_for(user)
    scope(CohortInstructorAssignment).where(user_id: user.id, cohort_id: cohorts.select(:id))
  end

  def accessible_cohorts(user)
    return Cohort.none unless for_user?(user)
    return cohorts if admin? || observer?
    return cohorts.where(id: assignments_for(user).select(:cohort_id)) if instructor?

    cohorts.where(id: enrollments_for(user).with_read_access.select(:cohort_id))
  end

  def can_access_cohort?(user, cohort)
    return false unless for_user?(user) && owns?(cohort)
    accessible_cohorts(user).exists?(cohort.id)
  end
end
