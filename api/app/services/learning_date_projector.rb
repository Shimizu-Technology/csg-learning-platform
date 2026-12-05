# Pure, database-free projector for learning skip dates.
# Given nominal schedules, lessons, authored weekly closes, existing adjustments,
# fixed learner overrides, learner extensions, and the union of school+cohort
# skip dates on the school's IANA calendar, computes projected effective dates,
# frozen historical facts, conflicts, and deadline-shortening warnings.
class LearningDateProjector
  MAX_SEARCH_DAYS = 730

  ModuleInput = Data.define(
    :id, :name, :position, :schedule_days, :day_offset,
    :nominal_start_date, :lessons, :submission_windows
  )
  LessonInput = Data.define(:id, :module_id, :title, :release_day, :position)
  WindowInput = Data.define(:id, :module_id, :week_number, :submissions_close_at)
  OverrideInput = Data.define(:kind, :enrollment_id, :target_id, :module_id, :lesson_id, :unlocked, :unlock_date_override)
  ExtensionInput = Data.define(:enrollment_id, :scope, :module_id, :lesson_id, :week_number, :submissions_close_at)
  SkipDateInput = Data.define(:id, :cohort_id, :skip_on) do
    def initialize(skip_on:, id: nil, cohort_id: nil)
      super(id: id, cohort_id: cohort_id, skip_on: skip_on)
    end
  end

  def self.weekday_index(date)
    (date.wday + 6) % 7
  end

  def initialize(
    cohort:,
    modules:,
    skip_dates:,
    existing_adjustments:,
    school_time_zone:,
    evaluated_at:,
    fixed_overrides: [],
    submitted_lesson_ids: Set.new,
    learner_extensions: [],
    active_enrollment_ids: []
  )
    @cohort = cohort
    # Sequence follows the first nominal teaching slot, with position and ID
    # breaking ties. Staff may author module dates out of curriculum order.
    @modules = modules.sort_by do |mod|
      pattern = CurriculumModule::SCHEDULE_PATTERNS.fetch(mod.schedule_days, CurriculumModule::SCHEDULE_PATTERNS.fetch("weekdays"))
      first_slot = mod.lessons.map(&:release_day).min
      [ first_slot ? mod.nominal_start_date + (first_slot - pattern.min) : mod.nominal_start_date, mod.position, mod.id ]
    end
    @skip_date_inputs = normalize_skip_date_inputs(skip_dates)
    @skip_inputs_by_date = @skip_date_inputs.group_by(&:skip_on)
    @active_skip_date_ids = @skip_date_inputs.filter_map(&:id).to_set
    @skip_dates = @skip_inputs_by_date.keys.to_set
    @existing_adjustments = existing_adjustments || {}
    @school_time_zone = school_time_zone
    @tzinfo = TZInfo::Timezone.get(school_time_zone)
    @time_zone = ActiveSupport::TimeZone[school_time_zone] || Time.find_zone!(school_time_zone)
    @evaluated_at = evaluated_at.utc
    @today = @evaluated_at.in_time_zone(@time_zone).to_date
    @fixed_overrides = fixed_overrides
    @submitted_lesson_ids = submitted_lesson_ids.to_set
    @learner_extensions = learner_extensions
    @active_enrollment_ids = active_enrollment_ids
    @module_slot_specs = nil
    @counterfactual_slot_dates_cache = {}
  end

  def call
    ineligible = ineligible_reason
    if ineligible
      return {
        cohort_id: @cohort.id,
        cohort_name: @cohort.name,
        course_delivery: @cohort.course_delivery,
        cohort_start_date: @cohort.start_date&.iso8601,
        cohort_end_date: @cohort.end_date&.iso8601,
        eligible: false,
        ineligible_reason: ineligible,
        modules: [],
        adjustments: [],
        conflicts: [],
        shortening_warnings: [],
        changed_items_count: 0,
        frozen_items_count: 0
      }
    end

    conflicts = []
    shortening_warnings = []
    adjustments = []
    projected_modules = []
    prior_module_spans = []
    slot_projections_by_module = {}
    lesson_projections_by_id = {}

    @modules.each do |mod|
      pattern = CurriculumModule::SCHEDULE_PATTERNS[mod.schedule_days] || CurriculumModule::SCHEDULE_PATTERNS["weekdays"]
      first_day_index = pattern.min || 0
      lessons_by_day = mod.lessons.group_by(&:release_day)
      release_days = lessons_by_day.keys.sort

      if release_days.empty?
        projected_windows = project_submission_windows(
          mod: mod,
          projected_slots: [],
          slot_causes_by_release_day: {},
          slot_cause_inputs_by_release_day: {},
          adjustments: adjustments,
          conflicts: conflicts,
          shortening_warnings: shortening_warnings
        )
        projected_modules << empty_module_projection(mod, submission_windows: projected_windows)
        next
      end

      nominal_first_date = mod.nominal_start_date + (release_days.first - first_day_index)
      nominal_last_date = mod.nominal_start_date + (release_days.last - first_day_index)

      prior_boundaries = prior_module_spans.filter_map do |span|
        boundary = prior_module_boundary(span, nominal_first_date)
        [ span, boundary ] if boundary
      end
      cross_module_floor = prior_boundaries.map { |span, boundary| span.fetch(boundary) }.max
      cross_module_floor_causes = Set.new
      cross_module_floor_inputs = {}
      if cross_module_floor
        prior_boundaries.each do |span, boundary|
          next unless span.fetch(boundary) == cross_module_floor

          span[:slots].each do |slot|
            next unless Date.iso8601(slot[:effective_date]) == cross_module_floor

            day = slot[:release_day]
            cross_module_floor_causes.merge(span[:causes_by_day].fetch(day, []))
            merge_cause_input_maps!(cross_module_floor_inputs, span[:cause_inputs_by_day].fetch(day, {}))
          end
        end
      end

      last_occupied_date = nil
      last_occupied_causes = Set.new
      last_occupied_cause_inputs = {}
      slot_causes_by_release_day = {}
      slot_cause_inputs_by_release_day = {}
      projected_slots = []
      projected_lessons = []

      release_days.each do |release_day|
        nominal_date = mod.nominal_start_date + (release_day - first_day_index)
        slot_key = CohortLearningDateAdjustment.module_slot_key(mod.id, release_day)
        existing_slot = @existing_adjustments[slot_key]
        previous_slot_date = existing_slot ? Date.iso8601(existing_slot.effective_value) : nominal_date

        slot_frozen = existing_slot&.frozen_at.present? || previous_slot_date <= @today
        slot_frozen_at = if slot_frozen
          existing_slot&.frozen_at&.utc || local_midnight_utc(previous_slot_date)
        end

        if slot_frozen
          effective_date = previous_slot_date
          slot_causes = preserved_frozen_causes(existing_slot)
          projected_slot_causes = slot_causes.map { |c| Date.iso8601(c.fetch("date")) }.uniq.sort
          projected_slot_cause_inputs = cause_inputs_map_from_entries(slot_causes)
          projected_slot_cause_entries = slot_causes
          if cross_module_floor && last_occupied_date.nil? && effective_date <= cross_module_floor
            conflicts << build_conflict(
              code: "impossible_order",
              severity: "blocking",
              module_id: mod.id,
              schedule_item_key: slot_key,
              date: effective_date.iso8601,
              conflicting_date: cross_module_floor.iso8601,
              message: "#{mod.name} already opened on #{effective_date.iso8601}, which conflicts with earlier shifted slots reaching #{cross_module_floor.iso8601}."
            )
          elsif last_occupied_date && effective_date <= last_occupied_date
            conflicts << build_conflict(
              code: "impossible_order",
              severity: "blocking",
              module_id: mod.id,
              schedule_item_key: slot_key,
              date: effective_date.iso8601,
              conflicting_date: last_occupied_date.iso8601,
              message: "Shifting earlier slots in #{mod.name} reaches #{last_occupied_date.iso8601}, which cannot precede the already-released slot on #{effective_date.iso8601}."
            )
          end
        else
          candidates = [ [ nominal_date, Set.new, {} ] ]
          candidates << [ last_occupied_date + 1, last_occupied_causes, last_occupied_cause_inputs ] if last_occupied_date
          candidates << [ cross_module_floor + 1, cross_module_floor_causes, cross_module_floor_inputs ] if last_occupied_date.nil? && cross_module_floor
          min_date = candidates.map(&:first).max
          inherited_causes = Set.new
          inherited_cause_inputs = {}
          if min_date > nominal_date
            candidates.each do |cand_date, cand_causes, cand_inputs|
              next unless cand_date == min_date

              inherited_causes.merge(cand_causes)
              merge_cause_input_maps!(inherited_cause_inputs, cand_inputs)
            end
          end

          if min_date == nominal_date && !@skip_dates.include?(nominal_date)
            effective_date = nominal_date
            direct_skipped = []
          else
            effective_date, direct_skipped = next_eligible_date_with_skipped(min_date, pattern, nominal_date: nominal_date)
            if effective_date.nil?
              effective_date = min_date
              conflicts << build_conflict(
                code: "impossible_order",
                severity: "blocking",
                module_id: mod.id,
                schedule_item_key: slot_key,
                date: min_date.iso8601,
                conflicting_date: nil,
                message: "No eligible teaching day is available for #{mod.name} slot #{release_day} on or after #{min_date.iso8601}."
              )
            end
          end

          effective_direct_skipped = direct_skipped
          effective_inherited_inputs = inherited_cause_inputs
          projected_slot_causes = if effective_date == nominal_date
            effective_direct_skipped = []
            effective_inherited_inputs = {}
            []
          elsif inherited_causes.empty?
            effective_inherited_inputs = {}
            direct_skipped.uniq.sort
          else
            own_effective_date, own_direct_skipped = next_eligible_date_with_skipped(
              nominal_date,
              pattern,
              nominal_date: nominal_date
            )
            if own_effective_date == effective_date
              effective_direct_skipped = own_direct_skipped
              effective_inherited_inputs = {}
              own_direct_skipped.uniq.sort
            else
              filter_inherited_causes(
                slot_key: slot_key,
                effective_date: effective_date,
                inherited_causes: inherited_causes,
                direct_skipped: direct_skipped
              )
            end
          end

          projected_slot_cause_entries, projected_slot_cause_inputs = build_slot_cause_entries(
            slot_key: slot_key,
            nominal_date: nominal_date,
            effective_date: effective_date,
            cause_dates: projected_slot_causes,
            direct_skipped: effective_direct_skipped,
            inherited_inputs_by_date: effective_inherited_inputs
          )
          slot_causes = merge_preserved_past_causes(projected_slot_cause_entries, existing_slot)
        end

        if last_occupied_date.nil? || effective_date > last_occupied_date
          last_occupied_date = effective_date
          last_occupied_causes = projected_slot_causes.to_set
          last_occupied_cause_inputs = dup_cause_input_map(projected_slot_cause_inputs)
        elsif effective_date == last_occupied_date
          last_occupied_causes = last_occupied_causes | projected_slot_causes
          merge_cause_input_maps!(last_occupied_cause_inputs, projected_slot_cause_inputs)
        end
        slot_causes_by_release_day[release_day] = projected_slot_causes
        slot_cause_inputs_by_release_day[release_day] = projected_slot_cause_inputs

        if !slot_frozen && @cohort.end_date.present? && effective_date > @cohort.end_date
          conflicts << build_conflict(
            code: "beyond_cohort_end",
            severity: "warning",
            module_id: mod.id,
            schedule_item_key: slot_key,
            date: effective_date.iso8601,
            conflicting_date: @cohort.end_date.iso8601,
            message: "#{mod.name} teaching slot moves to #{effective_date.iso8601}, past cohort end #{@cohort.end_date.iso8601}."
          )
        end

        slot_changed = effective_date != previous_slot_date
        slot_record = {
          schedule_item_key: slot_key,
          release_day: release_day,
          nominal_date: nominal_date.iso8601,
          previous_effective_date: previous_slot_date.iso8601,
          effective_date: effective_date.iso8601,
          changed: slot_changed,
          frozen: slot_frozen,
          frozen_at: slot_frozen_at&.iso8601
        }
        projected_slots << slot_record

        if should_persist_adjustment?(existing_slot, nominal_date.iso8601, effective_date.iso8601, slot_frozen)
          adjustments << {
            schedule_item_key: slot_key,
            nominal_value: nominal_date.iso8601,
            effective_value: effective_date.iso8601,
            frozen_at: slot_frozen_at,
            causes: slot_causes
          }
        end

        lessons_by_day.fetch(release_day).each do |lesson|
          lesson_key = CohortLearningDateAdjustment.lesson_key(lesson.id)
          existing_lesson = @existing_adjustments[lesson_key]
          previous_lesson_date = existing_lesson ? Date.iso8601(existing_lesson.effective_value) : previous_slot_date
          has_submission = @submitted_lesson_ids.include?(lesson.id)

          lesson_frozen = slot_frozen || existing_lesson&.frozen_at.present? || previous_lesson_date <= @today || has_submission
          lesson_frozen_at = if lesson_frozen
            existing_lesson&.frozen_at&.utc || slot_frozen_at || local_midnight_utc(previous_lesson_date)
          end
          lesson_effective_date = lesson_frozen ? previous_lesson_date : effective_date
          lesson_causes = if lesson_frozen
            if existing_lesson
              preserved_frozen_causes(existing_lesson)
            elsif existing_slot
              preserved_frozen_causes(existing_slot)
            else
              []
            end
          else
            merge_preserved_past_causes(projected_slot_cause_entries, existing_lesson)
          end
          lesson_changed = lesson_effective_date != previous_lesson_date

          lesson_record = {
            schedule_item_key: lesson_key,
            lesson_id: lesson.id,
            title: lesson.title,
            release_day: release_day,
            nominal_date: nominal_date.iso8601,
            previous_effective_date: previous_lesson_date.iso8601,
            effective_date: lesson_effective_date.iso8601,
            changed: lesson_changed,
            frozen: lesson_frozen,
            frozen_at: lesson_frozen_at&.iso8601
          }
          projected_lessons << lesson_record
          lesson_projections_by_id[lesson.id] = lesson_record

          if should_persist_adjustment?(existing_lesson, nominal_date.iso8601, lesson_effective_date.iso8601, lesson_frozen)
            adjustments << {
              schedule_item_key: lesson_key,
              nominal_value: nominal_date.iso8601,
              effective_value: lesson_effective_date.iso8601,
              frozen_at: lesson_frozen_at,
              causes: lesson_causes
            }
          end
        end
      end

      effective_dates = projected_slots.map { |s| Date.iso8601(s[:effective_date]) }
      slot_projections_by_module[mod.id] = projected_slots
      prior_module_spans << {
        module_id: mod.id,
        module_name: mod.name,
        first_slot_key: projected_slots.first[:schedule_item_key],
        nominal_first_date: nominal_first_date,
        nominal_last_date: nominal_last_date,
        effective_first_date: effective_dates.min,
        effective_last_date: effective_dates.max,
        slots: projected_slots,
        causes_by_day: slot_causes_by_release_day,
        cause_inputs_by_day: slot_cause_inputs_by_release_day
      }

      projected_windows = project_submission_windows(
        mod: mod,
        projected_slots: projected_slots,
        slot_causes_by_release_day: slot_causes_by_release_day,
        slot_cause_inputs_by_release_day: slot_cause_inputs_by_release_day,
        adjustments: adjustments,
        conflicts: conflicts,
        shortening_warnings: shortening_warnings
      )

      projected_modules << {
        module_id: mod.id,
        module_name: mod.name,
        schedule_days: mod.schedule_days,
        nominal_start_date: mod.nominal_start_date.iso8601,
        effective_first_slot_date: effective_dates.min&.iso8601,
        effective_last_slot_date: effective_dates.max&.iso8601,
        slots: projected_slots,
        lessons: projected_lessons,
        submission_windows: projected_windows
      }
    end

    collect_cross_module_order_conflicts(
      module_spans: prior_module_spans,
      conflicts: conflicts
    )

    collect_fixed_override_conflicts(
      conflicts: conflicts,
      slot_projections_by_module: slot_projections_by_module,
      lesson_projections_by_id: lesson_projections_by_id
    )

    changed_count = projected_modules.sum do |mod|
      mod[:slots].count { |s| s[:changed] } +
        mod[:lessons].count { |l| l[:changed] } +
        mod[:submission_windows].count { |w| w[:changed] }
    end
    frozen_count = projected_modules.sum do |mod|
      mod[:slots].count { |s| s[:frozen] } +
        mod[:lessons].count { |l| l[:frozen] } +
        mod[:submission_windows].count { |w| w[:frozen] }
    end

    # If the cohort has any changes or existing adjustments, materialize frozen
    # historical rows so future edits can never move already-open/closed facts.
    cohort_touched = changed_count.positive? || @existing_adjustments.any?
    final_adjustments = cohort_touched ? adjustments : []

    {
      cohort_id: @cohort.id,
      cohort_name: @cohort.name,
      course_delivery: @cohort.course_delivery,
      cohort_start_date: @cohort.start_date&.iso8601,
      cohort_end_date: @cohort.end_date&.iso8601,
      eligible: true,
      ineligible_reason: nil,
      modules: projected_modules,
      adjustments: final_adjustments,
      conflicts: conflicts,
      shortening_warnings: shortening_warnings,
      changed_items_count: changed_count,
      frozen_items_count: frozen_count
    }
  end

  private

  def ineligible_reason
    return "self_paced" if @cohort.self_paced?
    return "personal_release" if @cohort.personal_release?
    return "alumni" if @cohort.alumni?

    nil
  end

  def empty_module_projection(mod, submission_windows: [])
    {
      module_id: mod.id,
      module_name: mod.name,
      schedule_days: mod.schedule_days,
      nominal_start_date: mod.nominal_start_date.iso8601,
      effective_first_slot_date: nil,
      effective_last_slot_date: nil,
      slots: [],
      lessons: [],
      submission_windows: submission_windows
    }
  end

  def collect_cross_module_order_conflicts(module_spans:, conflicts:)
    existing_impossible_keys = conflicts
      .select { |c| c[:code] == "impossible_order" }
      .map { |c| c[:schedule_item_key] }
      .to_set
    seen_pairs = Set.new

    module_spans.each do |earlier|
      module_spans.each do |later|
        next if earlier[:module_id] == later[:module_id]

        if earlier[:nominal_last_date] < later[:nominal_first_date]
          next unless earlier[:effective_last_date] >= later[:effective_first_date]
          next if existing_impossible_keys.include?(later[:first_slot_key])
          next unless seen_pairs.add?([ :disjoint, earlier[:module_id], later[:module_id] ])

          conflicts << build_conflict(
            code: "impossible_order",
            severity: "blocking",
            module_id: later[:module_id],
            schedule_item_key: later[:first_slot_key],
            date: later[:effective_first_date].iso8601,
            conflicting_date: earlier[:effective_last_date].iso8601,
            message: "#{later[:module_name]} starts on #{later[:effective_first_date].iso8601}, which conflicts with #{earlier[:module_name]} finishing on #{earlier[:effective_last_date].iso8601}."
          )
        elsif earlier[:nominal_first_date] < later[:nominal_first_date]
          next unless earlier[:effective_first_date] >= later[:effective_first_date]
          next unless seen_pairs.add?([ :start_order, earlier[:module_id], later[:module_id] ])

          conflicts << build_conflict(
            code: "impossible_order",
            severity: "blocking",
            module_id: earlier[:module_id],
            schedule_item_key: earlier[:first_slot_key],
            date: earlier[:effective_first_date].iso8601,
            conflicting_date: later[:effective_first_date].iso8601,
            message: "#{earlier[:module_name]} moves its first slot to #{earlier[:effective_first_date].iso8601}, which is no longer before #{later[:module_name]} starting on #{later[:effective_first_date].iso8601}."
          )
        end
      end
    end
  end

  def next_eligible_date_with_skipped(start_date, pattern, nominal_date: nil)
    return [ nominal_date, [] ] if start_date == nominal_date && !@skip_dates.include?(nominal_date)

    current = start_date
    skipped = []
    MAX_SEARCH_DAYS.times do
      eligible = pattern.include?(self.class.weekday_index(current))
      return [ current, skipped ] if eligible && !@skip_dates.include?(current)

      skipped << current if eligible_skipped_date?(current, pattern, nominal_date: nominal_date)
      current += 1
    end
    [ nil, skipped ]
  end

  def next_eligible_date_only(start_date, pattern, skip_dates_set)
    current = start_date
    MAX_SEARCH_DAYS.times do
      eligible = pattern.include?(self.class.weekday_index(current))
      return current if eligible && !skip_dates_set.include?(current)

      current += 1
    end
    nil
  end

  def eligible_skipped_date?(date, pattern, nominal_date: nil)
    @skip_dates.include?(date) && (pattern.include?(self.class.weekday_index(date)) || date == nominal_date)
  end

  def filter_inherited_causes(slot_key:, effective_date:, inherited_causes:, direct_skipped:)
    direct = direct_skipped.to_set
    candidates = (inherited_causes - direct).to_a.sort
    return direct.to_a.sort if candidates.empty?

    kept = Set.new(direct)
    dropped = []

    candidates.each do |candidate|
      if counterfactual_slot_date(slot_key, @skip_dates - [ candidate ]) != effective_date
        kept.add(candidate)
      else
        dropped << candidate
      end
    end

    if dropped.any?
      without_all_dropped = counterfactual_slot_date(slot_key, @skip_dates - dropped)
      with_only_kept = counterfactual_slot_date(slot_key, kept)
      if without_all_dropped != effective_date || with_only_kept != effective_date
        baseline_skip_dates = with_only_kept != effective_date ? kept : (@skip_dates - dropped)
        baseline_date = with_only_kept != effective_date ? with_only_kept : without_all_dropped
        overdetermining = dropped.select do |candidate|
          counterfactual_slot_date(slot_key, baseline_skip_dates | [ candidate ]) != baseline_date
        end
        kept.merge(overdetermining.any? ? overdetermining : dropped)
      end
    end

    kept.to_a.sort
  end

  def counterfactual_slot_dates(skip_dates_set)
    cache_key = skip_dates_set.to_a.sort
    @counterfactual_slot_dates_cache[cache_key] ||= project_slot_effective_dates(skip_dates_set.to_set)
  end

  def counterfactual_slot_date(slot_key, skip_dates_set)
    counterfactual_slot_dates(skip_dates_set)[slot_key]
  end

  def build_module_slot_specs
    @modules.filter_map do |mod|
      pattern = CurriculumModule::SCHEDULE_PATTERNS[mod.schedule_days] || CurriculumModule::SCHEDULE_PATTERNS["weekdays"]
      first_day_index = pattern.min || 0
      release_days = mod.lessons.map(&:release_day).uniq.sort
      next if release_days.empty?

      nominal_first_date = mod.nominal_start_date + (release_days.first - first_day_index)
      nominal_last_date = mod.nominal_start_date + (release_days.last - first_day_index)
      slots = release_days.map do |release_day|
        nominal_date = mod.nominal_start_date + (release_day - first_day_index)
        slot_key = CohortLearningDateAdjustment.module_slot_key(mod.id, release_day)
        existing_slot = @existing_adjustments[slot_key]
        previous_slot_date = existing_slot ? Date.iso8601(existing_slot.effective_value) : nominal_date
        frozen = existing_slot&.frozen_at.present? || previous_slot_date <= @today
        {
          slot_key: slot_key,
          nominal_date: nominal_date,
          previous_slot_date: previous_slot_date,
          frozen: frozen
        }
      end

      {
        pattern: pattern,
        nominal_first_date: nominal_first_date,
        nominal_last_date: nominal_last_date,
        slots: slots
      }
    end
  end

  def prior_module_boundary(span, nominal_first_date)
    # Disjoint modules must stay disjoint. Overlapping modules may still
    # overlap, provided their distinct nominal start dates stay in order.
    return :effective_last_date if span[:nominal_last_date] < nominal_first_date
    :effective_first_date if span[:nominal_first_date] < nominal_first_date
  end

  def project_slot_effective_dates(skip_dates_set)
    specs = (@module_slot_specs ||= build_module_slot_specs)
    prior_spans = []
    projected = {}

    specs.each do |spec|
      cross_module_floor = prior_spans.filter_map do |span|
        boundary = prior_module_boundary(span, spec[:nominal_first_date])
        span.fetch(boundary) if boundary
      end.max

      last_occupied_date = nil
      module_dates = []

      spec[:slots].each do |slot|
        effective_date = if slot[:frozen]
          slot[:previous_slot_date]
        else
          min_date = slot[:nominal_date]
          min_date = last_occupied_date + 1 if last_occupied_date && last_occupied_date + 1 > min_date
          min_date = cross_module_floor + 1 if last_occupied_date.nil? && cross_module_floor && cross_module_floor + 1 > min_date

          if min_date == slot[:nominal_date] && !skip_dates_set.include?(slot[:nominal_date])
            slot[:nominal_date]
          else
            next_eligible_date_only(min_date, spec[:pattern], skip_dates_set) || min_date
          end
        end

        last_occupied_date = effective_date if last_occupied_date.nil? || effective_date > last_occupied_date
        module_dates << effective_date
        projected[slot[:slot_key]] = effective_date
      end

      prior_spans << {
        nominal_first_date: spec[:nominal_first_date],
        nominal_last_date: spec[:nominal_last_date],
        effective_first_date: module_dates.min,
        effective_last_date: module_dates.max
      }
    end

    projected
  end

  def normalize_skip_date_inputs(skip_dates)
    seen = Set.new
    Array(skip_dates).filter_map do |entry|
      input = case entry
      when SkipDateInput
        entry
      when Date
        SkipDateInput.new(skip_on: entry)
      when Hash
        SkipDateInput.new(
          id: entry[:id] || entry["id"],
          cohort_id: entry[:cohort_id] || entry["cohort_id"],
          skip_on: entry[:skip_on] || entry["skip_on"]
        )
      else
        SkipDateInput.new(id: entry.id, cohort_id: entry.cohort_id, skip_on: entry.skip_on)
      end
      key = input.id.nil? ? [ :pending, input.cohort_id, input.skip_on ] : [ :id, input.id ]
      next unless seen.add?(key)

      input
    end
  end

  def dedupe_skip_date_inputs(inputs)
    seen = Set.new
    inputs.select do |input|
      key = input.id.nil? ? [ :pending, input.cohort_id, input.skip_on ] : [ :id, input.id ]
      seen.add?(key)
    end
  end

  def merge_cause_input_maps!(target, source)
    return if source.blank?

    source.each do |date, inputs|
      target[date] = dedupe_skip_date_inputs((target[date] || []) + inputs)
    end
  end

  def dup_cause_input_map(source)
    source.transform_values(&:dup)
  end

  def cause_inputs_map_from_entries(entries)
    grouped = Hash.new { |h, k| h[k] = [] }
    entries.each do |entry|
      date = Date.iso8601(entry.fetch("date"))
      grouped[date] << SkipDateInput.new(id: entry["skip_date_id"], cohort_id: nil, skip_on: date)
    end
    grouped.transform_values { |inputs| dedupe_skip_date_inputs(inputs) }
  end

  def resolve_cause_inputs_for_date(date, direct_skipped_set:, inherited_inputs_by_date:)
    inputs = []
    inputs.concat(@skip_inputs_by_date.fetch(date, [])) if direct_skipped_set.include?(date)
    if inherited_inputs_by_date && inherited_inputs_by_date.key?(date)
      inputs.concat(inherited_inputs_by_date[date])
    elsif !direct_skipped_set.include?(date)
      inputs.concat(@skip_inputs_by_date.fetch(date, []))
    end
    dedupe_skip_date_inputs(inputs)
  end

  def build_slot_cause_entries(slot_key:, nominal_date:, effective_date:, cause_dates:, direct_skipped:, inherited_inputs_by_date:)
    return [ [], {} ] if cause_dates.empty?

    direct_set = direct_skipped.to_set
    without_by_date = {}
    unreduced_dates = []

    cause_dates.each do |cause_date|
      without_date = counterfactual_slot_date(slot_key, @skip_dates - [ cause_date ])
      if without_date && without_date < effective_date
        without_by_date[cause_date] = without_date
      else
        unreduced_dates << cause_date
      end
    end

    if unreduced_dates.any?
      without_unreduced = counterfactual_slot_date(slot_key, @skip_dates - unreduced_dates)
      fallback_date = (without_unreduced && without_unreduced < effective_date) ? without_unreduced : nominal_date
      unreduced_dates.each { |cause_date| without_by_date[cause_date] = fallback_date }
    end

    inputs_by_date = {}
    entries = cause_dates.flat_map do |cause_date|
      effect_at_iso = local_midnight_utc(without_by_date.fetch(cause_date)).utc.change(usec: 0).iso8601
      inputs = resolve_cause_inputs_for_date(
        cause_date,
        direct_skipped_set: direct_set,
        inherited_inputs_by_date: inherited_inputs_by_date
      )
      inputs_by_date[cause_date] = inputs
      inputs.map do |input|
        {
          "skip_date_id" => input.id,
          "date" => cause_date.iso8601,
          "effect_at" => effect_at_iso
        }
      end
    end

    [ entries, inputs_by_date ]
  end

  def counterfactual_window_close_date(week_slots:, nominal_close_date:, skip_dates_set:)
    slot_dates = counterfactual_slot_dates(skip_dates_set)
    shifted = week_slots.filter_map do |slot|
      cf_date = slot_dates[slot[:schedule_item_key]]
      next unless cf_date

      slot_nominal = Date.iso8601(slot[:nominal_date])
      next if cf_date == slot_nominal

      [ slot[:release_day], (cf_date - slot_nominal).to_i ]
    end
    cf_delay_days = shifted.any? ? shifted.max_by(&:first).last : 0
    advance_close_date_over_skips_only(nominal_close_date + cf_delay_days, skip_dates_set)
  end

  def build_window_cause_entries(
    nominal_close_at:,
    nominal_local:,
    target_date:,
    week_slots:,
    cause_dates:,
    window_direct_skipped:,
    delay_inputs_by_date:
  )
    return [] if cause_dates.empty?

    direct_set = window_direct_skipped.to_set
    without_by_date = {}
    unreduced_dates = []

    cause_dates.each do |cause_date|
      without_date = counterfactual_window_close_date(
        week_slots: week_slots,
        nominal_close_date: nominal_local.to_date,
        skip_dates_set: @skip_dates - [ cause_date ]
      )
      if without_date && without_date < target_date
        without_by_date[cause_date] = without_date
      else
        unreduced_dates << cause_date
      end
    end

    if unreduced_dates.any?
      without_unreduced = counterfactual_window_close_date(
        week_slots: week_slots,
        nominal_close_date: nominal_local.to_date,
        skip_dates_set: @skip_dates - unreduced_dates
      )
      fallback_date = if without_unreduced && without_unreduced < target_date
        without_unreduced
      else
        without_delay = advance_close_date_over_skips_only(nominal_local.to_date, @skip_dates - unreduced_dates)
        without_delay && without_delay < target_date ? without_delay : nominal_local.to_date
      end
      unreduced_dates.each { |cause_date| without_by_date[cause_date] = fallback_date }
    end

    cause_dates.flat_map do |cause_date|
      displaced_date = without_by_date.fetch(cause_date)
      effect_at = if displaced_date == nominal_local.to_date
        nominal_close_at
      else
        resolve_local_wall_time(
          date: displaced_date,
          hour: nominal_local.hour,
          min: nominal_local.min,
          sec: nominal_local.sec
        ).first.utc.change(usec: 0)
      end
      effect_at_iso = effect_at.iso8601

      inputs = resolve_cause_inputs_for_date(
        cause_date,
        direct_skipped_set: direct_set,
        inherited_inputs_by_date: delay_inputs_by_date
      )
      inputs.map do |input|
        {
          "skip_date_id" => input.id,
          "date" => cause_date.iso8601,
          "effect_at" => effect_at_iso
        }
      end
    end
  end

  def preserved_frozen_causes(existing_fact)
    return [] unless existing_fact

    kept = existing_fact.causes.select do |stored|
      CohortLearningDateAdjustment.cause_in_effect?(stored, at: @evaluated_at) ||
        (stored["skip_date_id"].present? && @active_skip_date_ids.include?(stored["skip_date_id"]))
    end
    CohortLearningDateAdjustment.canonicalize_causes(kept)
  end

  # Past causes are append-only: preserve every previously stored cause whose
  # effect_at is at or before evaluated_at (matching the removal guard). Future
  # causes can still be replaced or cleared.
  def merge_preserved_past_causes(projected_causes, existing_fact)
    preserved_by_id = {}
    if existing_fact
      existing_fact.causes.each do |stored|
        next unless CohortLearningDateAdjustment.cause_in_effect?(stored, at: @evaluated_at)

        id = stored["skip_date_id"]
        next unless id

        effect_at = Time.iso8601(stored["effect_at"]).utc.change(usec: 0)
        existing_preserved = preserved_by_id[id]
        if existing_preserved.nil? || effect_at < Time.iso8601(existing_preserved["effect_at"]).utc
          preserved_by_id[id] = {
            "skip_date_id" => id,
            "date" => stored["date"],
            "effect_at" => effect_at.iso8601
          }
        end
      end
    end

    merged_by_id = preserved_by_id.dup
    pending = []

    Array(projected_causes).each do |entry|
      id = entry["skip_date_id"]
      if id.nil?
        pending << entry
      elsif !preserved_by_id.key?(id)
        existing_proj = merged_by_id[id]
        if existing_proj.nil? || Time.iso8601(entry["effect_at"]).utc < Time.iso8601(existing_proj["effect_at"]).utc
          merged_by_id[id] = entry
        end
      end
    end

    (merged_by_id.values + pending).sort_by do |entry|
      [
        entry["skip_date_id"].nil? ? 1 : 0,
        entry["skip_date_id"] || 0,
        entry["date"],
        entry["effect_at"]
      ]
    end
  end

  def advance_close_date_over_skips(start_date)
    target_date = start_date
    skipped = []
    MAX_SEARCH_DAYS.times do
      return [ target_date, skipped ] unless @skip_dates.include?(target_date)

      skipped << target_date
      target_date += 1
    end
    [ nil, skipped ]
  end

  def advance_close_date_over_skips_only(start_date, skip_dates_set)
    target_date = start_date
    MAX_SEARCH_DAYS.times do
      return target_date unless skip_dates_set.include?(target_date)

      target_date += 1
    end
    nil
  end

  def project_submission_windows(mod:, projected_slots:, slot_causes_by_release_day:, slot_cause_inputs_by_release_day:, adjustments:, conflicts:, shortening_warnings:)
    slots_by_week = projected_slots.group_by { |s| SubmissionWindowStatus.week_number_for_release_day(s[:release_day]) }

    mod.submission_windows.sort_by(&:week_number).filter_map do |window|
      next if window.submissions_close_at.blank?

      key = CohortLearningDateAdjustment.week_close_key(mod.id, window.week_number)
      nominal_close_at = window.submissions_close_at.utc.change(usec: 0)
      existing = @existing_adjustments[key]
      previous_close_at = existing ? Time.iso8601(existing.effective_value).utc.change(usec: 0) : nominal_close_at

      window_frozen = existing&.frozen_at.present? || previous_close_at <= @evaluated_at
      window_frozen_at = if window_frozen
        existing&.frozen_at&.utc || previous_close_at
      end

      if window_frozen
        effective_close_at = previous_close_at
        window_causes = preserved_frozen_causes(existing)
      else
        week_slots = slots_by_week.fetch(window.week_number, [])
        shifted_slots = week_slots.select { |s| s[:effective_date] != s[:nominal_date] }
        if shifted_slots.any?
          last_shifted = shifted_slots.max_by { |s| s[:release_day] }
          delay_days = (Date.iso8601(last_shifted[:effective_date]) - Date.iso8601(last_shifted[:nominal_date])).to_i
          delay_causes = slot_causes_by_release_day.fetch(last_shifted[:release_day], [])
          delay_cause_inputs = slot_cause_inputs_by_release_day.fetch(last_shifted[:release_day], {})
        else
          delay_days = 0
          delay_causes = []
          delay_cause_inputs = {}
        end

        nominal_local = nominal_close_at.in_time_zone(@time_zone)
        search_start_date = nominal_local.to_date + delay_days
        target_date, window_direct_skipped = advance_close_date_over_skips(search_start_date)

        if target_date.nil?
          effective_close_at = previous_close_at
          dst_issue = nil
          projected_window_cause_entries = []
          conflicts << build_conflict(
            code: "impossible_order",
            severity: "blocking",
            module_id: mod.id,
            schedule_item_key: key,
            date: search_start_date.iso8601,
            conflicting_date: nil,
            message: "No eligible submission close date is available for #{mod.name} week #{window.week_number} on or after #{search_start_date.iso8601}."
          )
        elsif target_date == nominal_local.to_date
          effective_close_at = nominal_close_at
          dst_issue = nil
          projected_window_cause_entries = []
        else
          effective_close_at, dst_issue = resolve_local_wall_time(
            date: target_date,
            hour: nominal_local.hour,
            min: nominal_local.min,
            sec: nominal_local.sec
          )
          effective_window_direct_skipped = window_direct_skipped
          effective_delay_inputs = delay_cause_inputs
          projected_window_cause_dates = if delay_causes.any?
            own_target_date, own_window_skipped = advance_close_date_over_skips(nominal_local.to_date)
            if own_target_date == target_date
              effective_window_direct_skipped = own_window_skipped
              effective_delay_inputs = {}
              own_window_skipped.uniq.sort
            else
              (Set.new(delay_causes) | window_direct_skipped).to_a.sort
            end
          else
            effective_delay_inputs = {}
            window_direct_skipped.uniq.sort
          end

          projected_window_cause_entries = build_window_cause_entries(
            nominal_close_at: nominal_close_at,
            nominal_local: nominal_local,
            target_date: target_date,
            week_slots: week_slots,
            cause_dates: projected_window_cause_dates,
            window_direct_skipped: effective_window_direct_skipped,
            delay_inputs_by_date: effective_delay_inputs
          )
        end

        window_causes = merge_preserved_past_causes(projected_window_cause_entries, existing)

        if dst_issue == :gap
          conflicts << build_conflict(
            code: "dst_gap",
            severity: "warning",
            module_id: mod.id,
            schedule_item_key: key,
            date: target_date.iso8601,
            conflicting_date: effective_close_at.iso8601,
            message: "#{mod.name} week #{window.week_number} close wall time falls in a daylight-saving gap on #{target_date.iso8601}; adjusted to #{effective_close_at.in_time_zone(@time_zone).strftime('%H:%M %Z')}."
          )
        end
      end

      effective_close_at = effective_close_at.utc.change(usec: 0)
      changed = effective_close_at != previous_close_at
      shortened = !window_frozen && effective_close_at < previous_close_at

      if !window_frozen && target_date.present? && @cohort.end_date.present?
        close_local_date = effective_close_at.in_time_zone(@time_zone).to_date
        if close_local_date > @cohort.end_date
          conflicts << build_conflict(
            code: "beyond_cohort_end",
            severity: "warning",
            module_id: mod.id,
            schedule_item_key: key,
            date: close_local_date.iso8601,
            conflicting_date: @cohort.end_date.iso8601,
            message: "#{mod.name} week #{window.week_number} submission close moves to #{close_local_date.iso8601}, past cohort end #{@cohort.end_date.iso8601}."
          )
        end
      end

      if shortened
        affected_learners = count_shortened_learners(
          module_id: mod.id,
          week_number: window.week_number,
          previous_close_at: previous_close_at,
          proposed_close_at: effective_close_at
        )
        shortening_warnings << {
          cohort_id: @cohort.id,
          cohort_name: @cohort.name,
          module_id: mod.id,
          module_name: mod.name,
          week_number: window.week_number,
          schedule_item_key: key,
          previous_close_at: previous_close_at.iso8601,
          proposed_close_at: effective_close_at.iso8601,
          affected_learners_count: affected_learners,
          message: "#{mod.name} week #{window.week_number} deadline shortens from #{previous_close_at.iso8601} to #{effective_close_at.iso8601}."
        }
      end

      if should_persist_adjustment?(existing, nominal_close_at.iso8601, effective_close_at.iso8601, window_frozen)
        adjustments << {
          schedule_item_key: key,
          nominal_value: nominal_close_at.iso8601,
          effective_value: effective_close_at.iso8601,
          frozen_at: window_frozen_at,
          causes: window_causes
        }
      end

      {
        schedule_item_key: key,
        week_number: window.week_number,
        nominal_close_at: nominal_close_at.iso8601,
        previous_effective_close_at: previous_close_at.iso8601,
        effective_close_at: effective_close_at.iso8601,
        changed: changed,
        frozen: window_frozen,
        frozen_at: window_frozen_at&.iso8601,
        shortened: shortened
      }
    end
  end

  def resolve_local_wall_time(date:, hour:, min:, sec:)
    local = @tzinfo.local_time(date.year, date.month, date.day, hour, min, sec)
    [ local.utc, nil ]
  rescue TZInfo::AmbiguousTime
    # Fall overlap: use the earlier instant deterministically.
    local = @tzinfo.local_time(date.year, date.month, date.day, hour, min, sec) { |periods| periods.first }
    [ local.utc, :overlap ]
  rescue TZInfo::PeriodNotFound
    # Spring gap: advance to the first valid local instant after the gap.
    day_start = Time.utc(date.year, date.month, date.day, 0, 0, 0) - 86_400
    day_end = Time.utc(date.year, date.month, date.day, 23, 59, 59) + 86_400
    transitions = @tzinfo.transitions_up_to(day_end, day_start)
    target_wall = Time.utc(date.year, date.month, date.day, hour, min, sec)
    transition = transitions.find do |item|
      local_end = item.local_end_at.to_time
      local_start = item.local_start_at.to_time
      local_end_wall = Time.utc(local_end.year, local_end.month, local_end.day, local_end.hour, local_end.min, local_end.sec)
      local_start_wall = Time.utc(local_start.year, local_start.month, local_start.day, local_start.hour, local_start.min, local_start.sec)
      local_end_wall <= target_wall && target_wall < local_start_wall
    end || transitions.find do |item|
      item.local_end_at.to_time.to_date == date || item.local_start_at.to_time.to_date == date
    end
    resolved = transition ? transition.at.to_time.utc : @time_zone.local(date.year, date.month, date.day, hour, min, sec).utc
    [ resolved, :gap ]
  end

  def count_shortened_learners(module_id:, week_number:, previous_close_at:, proposed_close_at:)
    return 0 if @active_enrollment_ids.empty?

    ext_by_enrollment = @learner_extensions
      .select { |ext| ext.scope == "module" && ext.module_id == module_id && ext.week_number == week_number }
      .group_by(&:enrollment_id)

    @active_enrollment_ids.count do |enrollment_id|
      ext_max = ext_by_enrollment.fetch(enrollment_id, []).map(&:submissions_close_at).max
      old_visible = [ previous_close_at, ext_max ].compact.max
      new_visible = [ proposed_close_at, ext_max ].compact.max
      new_visible < old_visible
    end
  end

  def collect_fixed_override_conflicts(conflicts:, slot_projections_by_module:, lesson_projections_by_id:)
    seen = Set.new

    @fixed_overrides.each do |override|
      next if override.unlock_date_override.blank?

      override_date = override.unlock_date_override
      if @skip_dates.include?(override_date)
        dedupe_key = [ override.kind, override.module_id, override.lesson_id, override_date.iso8601 ]
        next unless seen.add?(dedupe_key)

        target_label = override.kind == :lesson ? "lesson ##{override.lesson_id}" : "module ##{override.module_id}"
        conflicts << build_conflict(
          code: "fixed_override_conflict",
          severity: "warning",
          module_id: override.module_id,
          lesson_id: override.lesson_id,
          schedule_item_key: override.kind == :lesson ? CohortLearningDateAdjustment.lesson_key(override.lesson_id) : nil,
          date: override_date.iso8601,
          conflicting_date: override_date.iso8601,
          message: "Fixed learner override for #{target_label} falls on skipped date #{override_date.iso8601}; the override will stay unchanged."
        )
      elsif override.kind == :lesson && (proj = lesson_projections_by_id[override.lesson_id])
        effective_date = Date.iso8601(proj[:effective_date])
        if proj[:changed] && override_date != effective_date
          dedupe_key = [ :lesson_drift, override.lesson_id, override_date.iso8601, effective_date.iso8601 ]
          next unless seen.add?(dedupe_key)

          conflicts << build_conflict(
            code: "fixed_override_conflict",
            severity: "warning",
            module_id: override.module_id,
            lesson_id: override.lesson_id,
            schedule_item_key: proj[:schedule_item_key],
            date: effective_date.iso8601,
            conflicting_date: override_date.iso8601,
            message: "Fixed learner override on #{override_date.iso8601} for #{proj[:title]} differs from the shifted cohort date #{effective_date.iso8601}; the override will stay unchanged."
          )
        end
      elsif override.kind == :module && (slots = slot_projections_by_module[override.module_id])
        first_slot = slots.first
        if first_slot && first_slot[:changed] && override_date != Date.iso8601(first_slot[:effective_date])
          dedupe_key = [ :module_drift, override.module_id, override_date.iso8601, first_slot[:effective_date] ]
          next unless seen.add?(dedupe_key)

          conflicts << build_conflict(
            code: "fixed_override_conflict",
            severity: "warning",
            module_id: override.module_id,
            schedule_item_key: first_slot[:schedule_item_key],
            date: first_slot[:effective_date],
            conflicting_date: override_date.iso8601,
            message: "Fixed module override on #{override_date.iso8601} differs from the shifted first slot #{first_slot[:effective_date]}; the override will stay unchanged."
          )
        end
      end
    end
  end

  def should_persist_adjustment?(existing, nominal_str, effective_str, frozen)
    return true if existing.present?
    return true if effective_str != nominal_str
    return true if frozen

    false
  end

  def local_midnight_utc(date)
    resolve_local_wall_time(date: date, hour: 0, min: 0, sec: 0).first.utc.change(usec: 0)
  end

  def build_conflict(code:, severity:, module_id: nil, lesson_id: nil, schedule_item_key: nil, date: nil, conflicting_date: nil, message:)
    {
      code: code,
      severity: severity,
      cohort_id: @cohort.id,
      cohort_name: @cohort.name,
      module_id: module_id,
      lesson_id: lesson_id,
      schedule_item_key: schedule_item_key,
      date: date,
      conflicting_date: conflicting_date,
      message: message
    }
  end
end
