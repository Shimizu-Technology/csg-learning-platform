# Derive school_id (and checked curriculum_id / cohort_id / rubric_id keys)
# from the canonical parent ONLY when school isolation is active.
# With ACTIVE_SCHOOL_SLUGS empty, legacy writes leave these columns nil so
# flag-off behavior and rollback writes (even for a global admin without a
# membership) stay identical to the base release.
module LearnerWorkOwnership
  extend ActiveSupport::Concern

  class_methods do
    def learner_work_owned_by(*associations, curriculum: false, cohort: false, rubric: false)
      attr_readonly :school_id

      before_validation if: -> { SchoolContext.enabled? } do
        canonical = associations.lazy.filter_map { |assoc| public_send(assoc) }.find { |parent| parent&.school_id }
        next unless canonical&.school_id && (new_record? || school_id)

        self.school_id ||= canonical.school_id
        if curriculum && has_attribute?(:curriculum_id)
          target_curriculum_id = canonical.respond_to?(:curriculum_id) ? canonical.curriculum_id : nil
          self.curriculum_id = target_curriculum_id if target_curriculum_id
        end
        if cohort && has_attribute?(:cohort_id)
          target_cohort_id = canonical.respond_to?(:cohort_id) ? canonical.cohort_id : nil
          self.cohort_id ||= target_cohort_id if target_cohort_id
        end
        if rubric && has_attribute?(:rubric_id)
          target_rubric_id = canonical.respond_to?(:rubric_id) ? canonical.rubric_id : nil
          self.rubric_id ||= target_rubric_id if target_rubric_id
        end
      end
    end
  end
end
