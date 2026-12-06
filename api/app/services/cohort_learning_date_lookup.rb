# Read-only batched lookup contract for published learning date adjustments.
# Downstream consumers (B1-01b release readers, B1-02 deadline readers, A2
# schedule milestones, B2 calendar feeds) read committed facts through this
# contract even when the `learning_skip_dates` school switch is turned off.
class CohortLearningDateLookup
  ACTIVE_CAUSES = Arel.sql(<<~SQL.squish)
    COALESCE((
      SELECT jsonb_agg(entry.cause ORDER BY entry.position)
      FROM jsonb_array_elements(cohort_learning_date_adjustments.causes) WITH ORDINALITY AS entry(cause, position)
      WHERE EXISTS (
        SELECT 1
        FROM learning_skip_dates
        WHERE learning_skip_dates.id = (entry.cause->>'skip_date_id')::bigint
          AND learning_skip_dates.school_id = cohort_learning_date_adjustments.school_id
          AND (learning_skip_dates.cohort_id IS NULL OR learning_skip_dates.cohort_id = cohort_learning_date_adjustments.cohort_id)
      )
    ), '[]'::jsonb) AS causes
  SQL

  Fact = Data.define(:schedule_item_key, :nominal_value, :effective_value, :frozen_at, :causes) do
    def initialize(schedule_item_key:, nominal_value:, effective_value:, frozen_at:, causes: [])
      super(
        schedule_item_key: schedule_item_key,
        nominal_value: nominal_value,
        effective_value: effective_value,
        frozen_at: frozen_at,
        causes: Array(causes).map { |entry| entry.is_a?(Hash) ? entry.stringify_keys.freeze : entry }.freeze
      )
    end

    def frozen? = frozen_at.present?
    def effective_date = Date.iso8601(effective_value)
    def nominal_date = Date.iso8601(nominal_value)
    def effective_time = Time.iso8601(effective_value).utc
    def nominal_time = Time.iso8601(nominal_value).utc
  end

  def self.for_cohorts(cohort_ids, school_id: nil)
    ids = Array(cohort_ids).filter_map { |id| Integer(id.to_s, 10, exception: false) }.uniq
    return {} if ids.empty?

    scope = CohortLearningDateAdjustment.where(cohort_id: ids)
    scope = scope.where(school_id: school_id) if school_id
    grouped = ids.index_with { {} }
    scope.pluck(:cohort_id, :schedule_item_key, :nominal_value, :effective_value, :frozen_at, ACTIVE_CAUSES).each do |cid, key, nominal, effective, frozen_at, causes|
      grouped[cid][key] = Fact.new(
        schedule_item_key: key,
        nominal_value: nominal,
        effective_value: effective,
        frozen_at: frozen_at,
        causes: causes
      )
    end
    grouped
  end

  def self.for_cohort(cohort_id, school_id: nil)
    id = Integer(cohort_id.to_s, 10, exception: false)
    for_cohorts([ id ], school_id: school_id).fetch(id, {})
  end

  # Release readers only need effective dates. Keep deadline and cause data
  # out of these reads, and scope even a mixed-school batch to each row's cohort.
  def self.releases_for_cohorts(cohorts)
    ids = cohorts.compact.reject { |cohort| cohort.school_id.nil? || cohort.self_paced? || cohort.personal_release? || cohort.alumni? }.map(&:id).uniq
    return {} if ids.empty?

    scope = CohortLearningDateAdjustment.joins(:cohort).where(cohort_id: ids)
      .where("cohort_learning_date_adjustments.school_id = cohorts.school_id")
      .where.not("schedule_item_key LIKE ?", "%:close")
    dates = ids.index_with { {} }
    scope.pluck(:cohort_id, :schedule_item_key, :effective_value).each do |id, key, value|
      dates.fetch(id)[key] = value
    end
    dates
  end

  def self.releases_for_cohort(cohort)
    releases_for_cohorts([ cohort ]).fetch(cohort.id, {})
  end

  Close = Data.define(:effective_at, :updated_at)

  # Weekly closes are published instants. Read them without filtering on the school switch or current skip dates.
  def self.closes_for_cohorts(cohorts)
    ids = cohorts.reject { |cohort| cohort.school_id.nil? || cohort.self_paced? || cohort.personal_release? || cohort.alumni? }.map(&:id).uniq
    return {} if ids.empty?

    scope = CohortLearningDateAdjustment.joins(:cohort).where(cohort_id: ids)
      .where("cohort_learning_date_adjustments.school_id = cohorts.school_id")
      .where("schedule_item_key LIKE ?", "module:%:close")
    closes = ids.index_with { {} }
    scope.pluck(:cohort_id, :schedule_item_key, :effective_value, :updated_at).each do |id, key, value, updated_at|
      closes.fetch(id)[key] = Close.new(effective_at: Time.iso8601(value).utc, updated_at: updated_at)
    end
    closes
  end

  def self.closes_for_cohort(cohort)
    closes_for_cohorts([ cohort ]).fetch(cohort.id, {})
  end

  # Published teaching-slot effective dates for one cohort, keyed by
  # `module:<id>:slot:<release_day>`. Reads committed rows even when the
  # `learning_skip_dates` school switch is turned off.
  def self.slot_dates_for_cohort(cohort)
    return {} if cohort.nil? || cohort.school_id.nil? || cohort.self_paced? || cohort.personal_release? || cohort.alumni?
    return {} unless CohortLearningDateAdjustment.table_exists?

    CohortLearningDateAdjustment.where(school_id: cohort.school_id, cohort_id: cohort.id)
      .where("schedule_item_key LIKE ?", "module:%:slot:%")
      .pluck(:schedule_item_key, :effective_value)
      .to_h
  end

  # Lazily batch-loads a cohort's published slot adjustments, module schedules,
  # and published lesson release days on first module lookup (zero queries when
  # no module-bound phase anchors are resolved). Returns `Array<Date>` for
  # modules with published lessons, or `nil` when a module has no published
  # lessons so callers fall back to nominal schedule/total_days bounds.
  def self.teaching_slots_reader(cohort, module_ids: nil, context: SchoolContext.current)
    loaded = false
    slot_adjustments = nil
    release_days_by_module = nil
    schedules_by_module = nil

    lambda do |target_cohort, mod|
      unless loaded
        loaded = true
        ids = module_ids ? Array(module_ids).compact.uniq : nil
        if ids&.empty?
          slot_adjustments = {}
          release_days_by_module = {}
          schedules_by_module = {}
        else
          slot_adjustments = slot_dates_for_cohort(target_cohort)
          lesson_scope = Lesson.where(archived_at: nil, published: true)
          if target_cohort.school_id
            lesson_scope = lesson_scope.where(school_id: target_cohort.school_id)
            lesson_scope = lesson_scope.where(curriculum_id: target_cohort.curriculum_id) if target_cohort.curriculum_id
          end
          lesson_scope = ids ? lesson_scope.where(module_id: ids) : lesson_scope.where(curriculum_id: target_cohort.curriculum_id)
          release_days_by_module = Hash.new { |h, k| h[k] = [] }
          lesson_scope.distinct.pluck(:module_id, :release_day).each do |mid, day|
            release_days_by_module[mid] << day
          end
          release_days_by_module.each_value(&:sort!)

          schedule_scope = target_cohort.teaching_schedules(context: context)
          if ids && !schedule_scope.is_a?(Array) && !schedule_scope.loaded?
            schedule_scope = schedule_scope.where(module_id: ids)
          end
          schedules_by_module = schedule_scope.index_by(&:module_id)
        end
      end

      days = release_days_by_module[mod.id]
      next nil if days.blank?

      start_date = schedules_by_module[mod.id]&.start_date ||
        (target_cohort.start_date && mod.legacy_start_date_for(target_cohort))
      next nil unless start_date

      first_day_index = mod.first_scheduled_day_index
      days.map do |day|
        adjusted = slot_adjustments[CohortLearningDateAdjustment.module_slot_key(mod.id, day)]
        adjusted ? Date.iso8601(adjusted) : start_date + (day - first_day_index)
      end
    end
  end

  # Adapt the joined effective value (lesson override or slot fallback) to the
  # same input shape as a cohort's batched release lookup.
  def self.single_lesson_release(lesson, effective_value)
    { CohortLearningDateAdjustment.lesson_key(lesson.id) => effective_value }
  end

  def self.release_keys(lesson)
    [ CohortLearningDateAdjustment.lesson_key(lesson.id),
      CohortLearningDateAdjustment.module_slot_key(lesson.module_id, lesson.release_day) ]
  end

  def self.release_date(cohort, lesson, dates: nil)
    return unless cohort.school_id && lesson.school_id == cohort.school_id
    return if cohort.self_paced? || cohort.personal_release? || cohort.alumni?

    keys = release_keys(lesson)
    dates ||= CohortLearningDateAdjustment.where(school_id: cohort.school_id, cohort_id: cohort.id, schedule_item_key: keys)
      .pluck(:schedule_item_key, :effective_value).to_h
    value = dates[keys.first] || dates[keys.last]
    Date.iso8601(value) if value
  end

  # Uses the same keys and school/cohort scope as release_date, in the strict
  # enrollment lookup's existing SQL. Only the effective date is selected.
  def self.join_lesson_release(relation, lesson)
    keys = release_keys(lesson)
    %w[lesson_release slot_release].zip(keys).reduce(relation) do |scope, (table, key)|
      scope.joins(CohortLearningDateAdjustment.sanitize_sql_array([ <<~SQL.squish, key ]))
        LEFT JOIN cohort_learning_date_adjustments AS #{table}
          ON #{table}.cohort_id = cohorts.id AND #{table}.school_id = cohorts.school_id
          AND #{table}.schedule_item_key = ?
      SQL
    end.select("COALESCE(lesson_release.effective_value, slot_release.effective_value) AS effective_release_date")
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
