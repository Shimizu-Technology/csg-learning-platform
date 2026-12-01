# Provider callbacks and workers have no authenticated school context. Resolve
# their feature settings from the owner, even when a request context is present.
module GithubSchoolScope
  def self.active_cohorts
    Cohort.joins(:curriculum)
      .where(school_id: School.where(slug: SchoolContext.active_slugs).select(:id))
      .where("curricula.school_id = cohorts.school_id")
  end

  def self.active_cohort?(cohort)
    cohort&.school_id.present? && cohort.curriculum&.school_id == cohort.school_id &&
      School.exists?(id: cohort.school_id, slug: SchoolContext.active_slugs)
  end

  # The legacy organization token is CSG's credential.
  def self.legacy_token_allowed?(cohort)
    !SchoolContext.enabled? || cohort&.school_id == School::CSG_ID
  end

  def self.features(cohort, legacy: nil, read_only: false)
    return FeatureSwitches.for_school_id(cohort.school_id) if SchoolContext.enabled? && cohort&.school_id
    return FeatureSwitches::DEFAULTS if SchoolContext.enabled?

    legacy || FeatureSwitches.school(read_only: read_only)
  end

  def self.owns_enrollment?(cohort, enrollment)
    !SchoolContext.enabled? || (cohort.school_id.present? && enrollment.school_id == cohort.school_id)
  end

  def self.owns_submission?(enrollment, submission)
    !SchoolContext.enabled? || (enrollment.school_id.present? && submission.school_id == enrollment.school_id &&
      submission.enrollment_id == enrollment.id && submission.user_id == enrollment.user_id &&
      submission.curriculum_id == enrollment.curriculum_id && submission.content_block.school_id == enrollment.school_id &&
      submission.content_block.curriculum_id == enrollment.curriculum_id)
  end
end
