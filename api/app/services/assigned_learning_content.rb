# The learner's discoverable content, including explicit lesson-only assignments.
# Availability is evaluated separately; scheduled/locked assigned lessons stay visible.
class AssignedLearningContent
  attr_reader :module_assignments, :lesson_assignments, :modules

  def initialize(enrollment, modules: enrollment.cohort.curriculum.modules, zone: nil, release_dates: nil)
    @enrollment = enrollment
    school_id = SchoolContext.enabled? ? enrollment.school_id : nil
    modules = modules.to_a
    modules = modules.select { |mod| mod.school_id == school_id } if school_id
    ActiveRecord::Associations::Preloader.new(records: modules, associations: { lessons: :content_blocks }).call
    @module_assignments = checked_assignments(enrollment.module_assignments, school_id).index_by(&:module_id)
    # A personal-pace start (ModuleAssignment#effective_start_date) reads the
    # enrollment; hand it over rather than load it once per module.
    @module_assignments.each_value { |assignment| assignment.association(:enrollment).target = enrollment }
    @lesson_assignments = checked_assignments(enrollment.lesson_assignments, school_id).index_by(&:lesson_id)
    if enrollment.paused?
      release_dates ||= CohortLearningDateLookup.releases_for_cohort(enrollment.cohort)
    end
    @lessons_by_module = modules.each_with_object({}) do |mod, index|
      lessons = mod.lessons.select { |lesson| @module_assignments.key?(mod.id) || @lesson_assignments.key?(lesson.id) }
      lessons = lessons.select { |lesson| lesson.school_id == school_id && lesson.curriculum_id == enrollment.curriculum_id } if school_id
      lessons = lessons.select { |lesson| enrollment.lesson_available_for_read?(lesson, @module_assignments[mod.id], @lesson_assignments[lesson.id], zone: zone, release_dates: release_dates) } if enrollment.paused?
      index[mod.id] = lessons if @module_assignments.key?(mod.id) || lessons.any?
    end
    @modules = modules.select { |mod| @lessons_by_module.key?(mod.id) }
  end

  def lessons_for(mod)
    @lessons_by_module.fetch(mod.id, [])
  end

  def completion_block_ids(required_only: false)
    modules.flat_map { |mod| lessons_for(mod).select { |lesson| !required_only || @enrollment.lesson_required?(lesson) }.flat_map(&:completion_block_ids) }
  end

  private

  def checked_assignments(assignments, school_id)
    return assignments unless school_id

    assignments.select { |assignment| assignment.school_id == school_id && assignment.curriculum_id == @enrollment.curriculum_id }
  end
end
