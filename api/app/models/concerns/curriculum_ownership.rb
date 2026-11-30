# Derive school_id and curriculum_id from the authorized parent for model
# writers. Bulk writers must stamp the same keys explicitly. Existing unowned
# rows remain nullable until backfill.
module CurriculumOwnership
  extend ActiveSupport::Concern

  class_methods do
    def curriculum_owned_by(association)
      attr_readonly :school_id

      before_validation do
        canonical = public_send(association)
        if canonical&.school_id && (new_record? || school_id)
          self.school_id ||= canonical.school_id
          if has_attribute?(:curriculum_id)
            target_curriculum_id = canonical.is_a?(Curriculum) ? canonical.id : canonical.curriculum_id
            self.curriculum_id = target_curriculum_id if target_curriculum_id
          end
        end
      end
    end
  end
end
