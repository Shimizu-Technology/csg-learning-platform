# Read-only batched lookup contract for published learning date adjustments.
# Downstream consumers (B1-01b release readers, B1-02 deadline readers, A2
# schedule milestones, B2 calendar feeds) read committed facts through this
# contract even when the `learning_skip_dates` school switch is turned off.
class CohortLearningDateLookup
  Fact = Data.define(:schedule_item_key, :nominal_value, :effective_value, :frozen_at) do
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
    scope.pluck(:cohort_id, :schedule_item_key, :nominal_value, :effective_value, :frozen_at).each do |cid, key, nominal, effective, frozen_at|
      grouped[cid][key] = Fact.new(
        schedule_item_key: key,
        nominal_value: nominal,
        effective_value: effective,
        frozen_at: frozen_at
      )
    end
    grouped
  end

  def self.for_cohort(cohort_id, school_id: nil)
    for_cohorts([ cohort_id ], school_id: school_id).fetch(cohort_id, {})
  end

  def self.effective_module_slot_bounds(module_id:, adjustments:)
    prefix = "module:#{module_id}:slot:"
    dates = adjustments.each_with_object([]) do |(key, fact), list|
      next unless key.start_with?(prefix)

      list << fact.effective_date
    end
    return { effective_first_slot_date: nil, effective_last_slot_date: nil } if dates.empty?

    {
      effective_first_slot_date: dates.min,
      effective_last_slot_date: dates.max
    }
  end
end
