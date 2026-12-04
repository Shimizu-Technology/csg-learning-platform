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
    active_enrollment_ids: [],
    orphaned_lesson_module_ids: {},
    module_patterns_by_id: {}
  )
    @cohort = cohort
    @modules = modules
    @skip_dates = skip_dates.to_set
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
    @orphaned_lesson_module_ids = orphaned_lesson_module_ids || {}
    @module_patterns_by_id = module_patterns_by_id || {}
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
          adjustments: adjustments,
          conflicts: conflicts,
          shortening_warnings: shortening_warnings
        )
        projected_modules << empty_module_projection(mod, submission_windows: projected_windows)
        next
      end

      nominal_first_date = mod.nominal_start_date + (release_days.first - first_day_index)
      nominal_last_date = mod.nominal_start_date + (release_days.last - first_day_index)

      cross_module_floor = prior_module_spans
        .select { |span| span[:nominal_last_date] < nominal_first_date }
        .map { |span| span[:effective_last_date] }
        .max

      last_occupied_date = nil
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
          min_date = [
            nominal_date,
            last_occupied_date ? last_occupied_date + 1 : nil,
            (last_occupied_date.nil? && cross_module_floor) ? cross_module_floor + 1 : nil
          ].compact.max

          if min_date == nominal_date && !@skip_dates.include?(nominal_date)
            effective_date = nominal_date
          else
            effective_date, _skipped_dates = next_eligible_date_with_skipped(min_date, pattern, nominal_date: nominal_date)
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
        end

        last_occupied_date = [ last_occupied_date, effective_date ].compact.max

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
            frozen_at: slot_frozen_at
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
              frozen_at: lesson_frozen_at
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
        effective_last_date: effective_dates.max
      }

      projected_windows = project_submission_windows(
        mod: mod,
        projected_slots: projected_slots,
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

  # Attributes published shifts in @existing_adjustments to the specific dates
  # in @skip_dates that the projector actually skipped (eligible teaching days
  # per the module's pattern, a legacy off-pattern slot's own nominal_date, or
  # consecutive skipped dates advancing a weekly submission close).
  def affected_skip_dates
    return Set.new if ineligible_reason || @existing_adjustments.empty? || @skip_dates.empty?

    affected = Set.new
    visited_keys = Set.new
    prior_module_spans = []
    patterns_by_module_id = @module_patterns_by_id.dup

    @modules.each do |mod|
      pattern = CurriculumModule::SCHEDULE_PATTERNS[mod.schedule_days] || CurriculumModule::SCHEDULE_PATTERNS["weekdays"]
      patterns_by_module_id[mod.id] = pattern
      first_day_index = pattern.min || 0
      lessons_by_day = mod.lessons.group_by(&:release_day)
      release_days = lessons_by_day.keys.sort

      if release_days.empty?
        collect_affected_window_skip_dates(
          mod: mod,
          slot_entries: [],
          affected: affected,
          visited_keys: visited_keys
        )
        next
      end

      nominal_first_date = mod.nominal_start_date + (release_days.first - first_day_index)
      nominal_last_date = mod.nominal_start_date + (release_days.last - first_day_index)

      cross_module_floor = prior_module_spans
        .select { |span| span[:nominal_last_date] < nominal_first_date }
        .map { |span| span[:effective_last_date] }
        .max

      last_occupied_date = nil
      slot_entries = []

      release_days.each do |release_day|
        nominal_date = mod.nominal_start_date + (release_day - first_day_index)
        slot_key = CohortLearningDateAdjustment.module_slot_key(mod.id, release_day)
        visited_keys.add(slot_key)

        existing_slot = @existing_adjustments[slot_key]
        slot_nominal = existing_slot ? (parse_local_date(existing_slot.nominal_value) || nominal_date) : nominal_date
        slot_effective = existing_slot ? (parse_local_date(existing_slot.effective_value) || slot_nominal) : slot_nominal

        min_date = [
          slot_nominal,
          last_occupied_date ? last_occupied_date + 1 : nil,
          (last_occupied_date.nil? && cross_module_floor) ? cross_module_floor + 1 : nil
        ].compact.max

        if slot_effective > slot_nominal
          walk_start = min_date <= slot_effective ? min_date : slot_nominal
          collect_skipped_eligible_dates(walk_start, slot_effective, pattern, nominal_date: slot_nominal, into: affected)
        end

        lessons_by_day.fetch(release_day).each do |lesson|
          lesson_key = CohortLearningDateAdjustment.lesson_key(lesson.id)
          visited_keys.add(lesson_key)

          existing_lesson = @existing_adjustments[lesson_key]
          next unless existing_lesson

          lesson_nominal = parse_local_date(existing_lesson.nominal_value) || slot_nominal
          lesson_effective = parse_local_date(existing_lesson.effective_value) || lesson_nominal
          next unless lesson_effective > lesson_nominal && lesson_effective > slot_effective

          walk_start = min_date <= lesson_effective ? min_date : lesson_nominal
          collect_skipped_eligible_dates(walk_start, lesson_effective, pattern, nominal_date: lesson_nominal, into: affected)
        end

        last_occupied_date = [ last_occupied_date, slot_effective ].compact.max
        slot_entries << {
          release_day: release_day,
          nominal_date: slot_nominal,
          effective_date: slot_effective
        }
      end

      effective_dates = slot_entries.map { |s| s[:effective_date] }
      prior_module_spans << {
        nominal_last_date: nominal_last_date,
        effective_last_date: effective_dates.max
      }

      collect_affected_window_skip_dates(
        mod: mod,
        slot_entries: slot_entries,
        affected: affected,
        visited_keys: visited_keys
      )
    end

    collect_orphaned_affected_skip_dates(
      visited_keys: visited_keys,
      patterns_by_module_id: patterns_by_module_id,
      affected: affected
    )

    affected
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

  def eligible_skipped_date?(date, pattern, nominal_date: nil)
    @skip_dates.include?(date) && (pattern.include?(self.class.weekday_index(date)) || date == nominal_date)
  end

  def collect_skipped_eligible_dates(start_date, end_date, pattern, nominal_date:, into:)
    current = start_date
    while current < end_date
      into.add(current) if eligible_skipped_date?(current, pattern, nominal_date: nominal_date)
      current += 1
    end
  end

  def collect_affected_window_skip_dates(mod:, slot_entries:, affected:, visited_keys:)
    slots_by_week = slot_entries.group_by { |s| SubmissionWindowStatus.week_number_for_release_day(s[:release_day]) }

    mod.submission_windows.sort_by(&:week_number).each do |window|
      next if window.submissions_close_at.blank?

      key = CohortLearningDateAdjustment.week_close_key(mod.id, window.week_number)
      visited_keys.add(key)

      existing = @existing_adjustments[key]
      next unless existing

      nominal_date = parse_local_date(existing.nominal_value)
      effective_date = parse_local_date(existing.effective_value)
      next if nominal_date.nil? || effective_date.nil? || effective_date <= nominal_date

      week_slots = slots_by_week.fetch(window.week_number, [])
      shifted_slots = week_slots.select { |s| s[:effective_date] != s[:nominal_date] }
      delay_days = if shifted_slots.any?
        last_shifted = shifted_slots.max_by { |s| s[:release_day] }
        (last_shifted[:effective_date] - last_shifted[:nominal_date]).to_i
      else
        0
      end

      delayed_start = nominal_date + delay_days
      start_date = delayed_start <= effective_date ? delayed_start : nominal_date

      # Mirrors project_submission_windows's `while @skip_dates.include?(target_date)`:
      # collect consecutive skipped dates advancing target_date toward effective_date.
      current = start_date
      while current < effective_date && @skip_dates.include?(current)
        affected.add(current)
        current += 1
      end
    end
  end

  def collect_orphaned_affected_skip_dates(visited_keys:, patterns_by_module_id:, affected:)
    @existing_adjustments.each do |key, fact|
      next if visited_keys.include?(key)

      nominal_date = parse_local_date(fact.nominal_value)
      effective_date = parse_local_date(fact.effective_value)
      next if nominal_date.nil? || effective_date.nil? || effective_date <= nominal_date

      case key
      when /\Amodule:(\d+):slot:\d+\z/
        pattern = patterns_by_module_id[$1.to_i]
        collect_orphaned_slot_dates(nominal_date, effective_date, pattern, into: affected)
      when /\Alesson:(\d+)\z/
        module_id = @orphaned_lesson_module_ids[$1.to_i]
        pattern = module_id ? patterns_by_module_id[module_id] : nil
        collect_orphaned_slot_dates(nominal_date, effective_date, pattern, into: affected)
      when /\Amodule:\d+:week:\d+:close\z/
        current = nominal_date
        while current < effective_date
          affected.add(current) if @skip_dates.include?(current)
          current += 1
        end
      end
    end
  end

  def collect_orphaned_slot_dates(nominal_date, effective_date, pattern, into:)
    if pattern
      collect_skipped_eligible_dates(nominal_date, effective_date, pattern, nominal_date: nominal_date, into: into)
    else
      current = nominal_date
      while current < effective_date
        into.add(current) if @skip_dates.include?(current)
        current += 1
      end
    end
  end

  def parse_local_date(raw_value)
    return nil if raw_value.blank?

    if raw_value.include?("T")
      Time.iso8601(raw_value).in_time_zone(@time_zone).to_date
    else
      Date.iso8601(raw_value)
    end
  rescue ArgumentError
    nil
  end

  def project_submission_windows(mod:, projected_slots:, adjustments:, conflicts:, shortening_warnings:)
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
      else
        week_slots = slots_by_week.fetch(window.week_number, [])
        shifted_slots = week_slots.select { |s| s[:effective_date] != s[:nominal_date] }
        delay_days = if shifted_slots.any?
          last_shifted = shifted_slots.max_by { |s| s[:release_day] }
          (Date.iso8601(last_shifted[:effective_date]) - Date.iso8601(last_shifted[:nominal_date])).to_i
        else
          0
        end

        nominal_local = nominal_close_at.in_time_zone(@time_zone)
        target_date = nominal_local.to_date + delay_days
        advanced = 0
        while @skip_dates.include?(target_date) && advanced < MAX_SEARCH_DAYS
          target_date += 1
          advanced += 1
        end

        if target_date == nominal_local.to_date
          effective_close_at = nominal_close_at
          dst_issue = nil
        else
          effective_close_at, dst_issue = resolve_local_wall_time(
            date: target_date,
            hour: nominal_local.hour,
            min: nominal_local.min,
            sec: nominal_local.sec
          )
        end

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

      if !window_frozen && @cohort.end_date.present?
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
          frozen_at: window_frozen_at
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
    transition = transitions.find do |item|
      item.local_end_at.to_date == date || item.local_start_at.to_date == date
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
    @tzinfo.local_time(date.year, date.month, date.day, 0, 0, 0).utc
  rescue TZInfo::AmbiguousTime
    @tzinfo.local_time(date.year, date.month, date.day, 0, 0, 0) { |periods| periods.first }.utc
  rescue TZInfo::PeriodNotFound
    @time_zone.local(date.year, date.month, date.day, 0, 0, 0).utc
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
