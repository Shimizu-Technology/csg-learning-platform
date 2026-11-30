# Derive keys from the authorized parent for model writers. Bulk writers must
# include the same keys explicitly. Existing unowned rows remain nullable.
module TeachingSpineOwnership
  extend ActiveSupport::Concern

  class_methods do
    def teaching_spine_parent(association)
      attr_readonly :school_id

      before_validation if: -> { SchoolContext.enabled? } do
        canonical = public_send(association)
        if canonical&.school_id && (new_record? || school_id)
          self.school_id ||= canonical.school_id
          self.curriculum_id = canonical.curriculum_id if has_attribute?(:curriculum_id)
        end
      end
    end
  end
end
