# Read-only batched lookup contract for published learning date adjustments.
# Downstream consumers (B1-01b release readers, B1-02 deadline readers, A2
# schedule milestones, B2 calendar feeds) read committed facts through this
# contract even when the `learning_skip_dates` school switch is turned off.
class CohortLearningDateLookup
  Fact = Data.define(:schedule_item_key, :nominal_value, :effective_value, :frozen_at, :caused_by_skip_dates) do
    def initialize(schedule_item_key:, nominal_value:, effective_value:, frozen_at:, caused_by_skip_dates: [])
      super(
        schedule_item_key: schedule_item_key,
        nominal_value: nominal_value,
        effective_value: effective_value,
        frozen_at: frozen_at,
        caused_by_skip_dates: Array(caused_by_skip_dates).freeze
      )
    end

    def frozen? = frozen_at.present?
    def effective_date = Date.iso8601(effective_value)
    def nominal_date = Date.iso8601(nominal_value)
    def effective_time = Time.iso8601(effective_value).utc
    def nominal_time = Time.iso8601(nominal_value).utc
  end

  def self.for_cohorts(cohort_ids, school_id: nil)
    ids = Array(cohort_ids).compact.uniq
    return {} if ids.empty?

    scope = CohortLearningDateAdjustment.where(cohort_id: ids)
    scope = scope.where(school_id: school_id) if school_id
    grouped = ids.index_with { {} }
    scope.pluck(:cohort_id, :schedule_item_key, :nominal_value, :effective_value, :frozen_at, :caused_by_skip_dates).each do |cid, key, nominal, effective, frozen_at, caused_by_skip_dates|
      grouped[cid][key] = Fact.new(
        schedule_item_key: key,
        nominal_value: nominal,
        effective_value: effective,
        frozen_at: frozen_at,
        caused_by_skip_dates: caused_by_skip_dates || []
      )
    end
    grouped
  end

  def self.for_cohort(cohort_id, school_id: nil)
    for_cohorts([ cohort_id ], school_id: school_id).fetch(cohort_id, {})
  end

  # Computes a module's effective first and last teaching slot dates by merging
  # stored slot adjustments with the module's nominal slots.
  #
  # Pass either:
  # - `nominal_slots:` as `{ release_day => Date }` or `{ schedule_item_key => Date }`
  # - `cohort:` and `curriculum_module:` (optional `release_days:` / `nominal_start_date:`)
  def self.effective_module_slot_bounds(module_id: nil, adjustments:, nominal_slots: nil, cohort: nil, curriculum_module: nil, release_days: nil, nominal_start_date: nil)
    if module_id.present? && curriculum_module.present? && module_id.to_i != curriculum_module.id
      raise ArgumentError, "module_id (#{module_id}) does not match curriculum_module.id (#{curriculum_module.id})"
    end

    resolved_module_id = module_id || curriculum_module&.id
    raise ArgumentError, "module_id or curriculum_module is required" if resolved_module_id.nil?

    if nominal_slots.nil?
      raise ArgumentError, "nominal_slots or cohort context is required" if cohort.nil?

      resolved_module = curriculum_module || CurriculumModule.find_by(id: resolved_module_id)
      raise ArgumentError, "curriculum_module #{resolved_module_id} could not be resolved for cohort context" if resolved_module.nil?

      start_date = nominal_start_date || resolved_module.start_date_for(cohort)
      first_day_index = resolved_module.first_scheduled_day_index
      days = if release_days
        Array(release_days).map(&:to_i).uniq.sort
      else
        Lesson.where(module_id: resolved_module_id, school_id: resolved_module.school_id, archived_at: nil, published: true)
          .distinct
          .pluck(:release_day)
          .sort
      end
      nominal_slots = days.index_with { |day| start_date + (day - first_day_index) }
    elsif !nominal_slots.is_a?(Hash)
      raise ArgumentError, "nominal_slots must be a Hash"
    end

    merged = {}
    nominal_slots.each do |slot_ref, date|
      next if date.nil?

      key = slot_ref.is_a?(String) ? slot_ref : CohortLearningDateAdjustment.module_slot_key(resolved_module_id, slot_ref.to_i)
      merged[key] = date.is_a?(Date) ? date : Date.iso8601(date.to_s)
    end

    prefix = "module:#{resolved_module_id}:slot:"
    adjustments.each do |key, fact|
      next unless key.start_with?(prefix)
      next unless merged.key?(key)

      merged[key] = fact.effective_date
    end

    dates = merged.values
    return { effective_first_slot_date: nil, effective_last_slot_date: nil } if dates.empty?

    {
      effective_first_slot_date: dates.min,
      effective_last_slot_date: dates.max
    }
  end
end
