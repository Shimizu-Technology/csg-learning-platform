require "digest"
require "json"

# Batch loader, preview projector, fingerprint verifier, and locked publisher
# for school-wide holidays and cohort-specific learning skip dates (B1-01a).
class LearningSkipDateBatchService
  MAX_LOCK_ATTEMPTS = 3

  class Error < StandardError
    attr_reader :code, :status, :details

    def initialize(message, code:, status: :unprocessable_entity, details: {})
      super(message)
      @code = code
      @status = status
      @details = details
    end
  end

  class BusyError < Error
    def initialize(message = "Another schedule or curriculum change is in progress. Nothing was applied. Try again in a moment.")
      super(message, code: "busy", status: :conflict)
    end
  end

  # Internal signal to abort the current transaction and restart lock
  # acquisition from scratch when a cohort changes curriculum before its
  # lock is taken. Never escapes apply!.
  class LockRetryNeeded < StandardError; end

  class FeatureDisabledError < Error
    def initialize(message = "Learning skip dates are turned off for this school.")
      super(message, code: "feature_disabled", status: :forbidden, details: { feature: "learning_skip_dates" })
    end
  end

  class StalePreviewError < Error
    attr_reader :preview

    def initialize(preview: nil, message: "Schedule data or skip dates changed since this preview was generated. Review the updated preview before applying.")
      @preview = preview
      super(message, code: "stale_preview", status: :conflict)
    end
  end

  class PastDateLockedError < Error
    def initialize(message = "Past skip dates that affected a cohort cannot be removed or edited.")
      super(message, code: "past_skip_date_locked", status: :unprocessable_entity)
    end
  end

  class BlockingConflictError < Error
    def initialize(message = "Resolve blocking schedule order conflicts before applying skip dates.")
      super(message, code: "impossible_order", status: :unprocessable_entity)
    end
  end

  class ConfirmationRequiredError < Error; end
  class ValidationError < Error
    def initialize(message)
      super(message, code: "invalid_skip_date", status: :unprocessable_entity)
    end
  end

  def initialize(context:, now: Time.current)
    @context = context
    @now = now.utc
    @school = School.find(context.school_id)
    @school_time_zone = LearningCalendar.time_zone(school_id: @school.id)
    @today = LearningCalendar.today(at: @now, school_id: @school.id)
  end

  def index(cohort_id: nil)
    ApplicationRecord.with_connection do |connection|
      if connection.transaction_open?
        # A caller's existing transaction cannot change isolation. In that
        # case, exclude publishers using the same school row they lock.
        School.find(@school.id).with_lock("FOR SHARE") { build_index(cohort_id:) }
      else
        ApplicationRecord.transaction(isolation: :repeatable_read) { build_index(cohort_id:) }
      end
    end
  end

  def preview(cohort_id: nil, add: [], remove_ids: [])
    build_preview(cohort_id: cohort_id, add: add, remove_ids: remove_ids, evaluated_at: @now)
  end

  private def build_index(cohort_id:)
    cohort = resolve_optional_cohort!(cohort_id)
    feature_enabled = learning_skip_dates_enabled?
    existing_skip_dates = load_school_skip_dates
    visible_skip_dates = if cohort
      existing_skip_dates.select { |row| row.cohort_id.nil? || row.cohort_id == cohort.id }
    else
      existing_skip_dates
    end

    cohorts = load_target_cohorts(scope_cohort: cohort, affected_cohort_ids: nil)
    dataset = load_cohort_dataset(cohorts)
    projections = build_published_projections(cohorts: cohorts, dataset: dataset)

    {
      feature_enabled: feature_enabled,
      school_time_zone: @school_time_zone,
      today: @today.iso8601,
      evaluated_at: @now.iso8601,
      skip_dates: visible_skip_dates.map { |row| serialize_skip_date(row) },
      cohorts: projections
    }
  end

  # Acquires row locks in canonical order (School -> SchoolSetting -> Curricula ->
  # User -> Cohorts -> Enrollments -> Modules -> Lessons -> Schedules -> Windows) inside a transaction.
  # When a transaction_wrapper block (e.g., `with_school_admin_write`) is given,
  # each retry attempt opens and aborts its own top-level transaction.
  def apply!(cohort_id: nil, add: [], remove_ids: [], fingerprint:, cutoff_date: nil, confirm_conflicts: false, confirm_shortening: false, actor:, &transaction_wrapper)
    extra_recipient_ids = []
    attempts = 0
    begin
      attempts += 1
      run_attempt = proc do
        ActiveRecord::Base.uncached do
          apply_once!(
            cohort_id: cohort_id,
            add: add,
            remove_ids: remove_ids,
            fingerprint: fingerprint,
            cutoff_date: cutoff_date,
            confirm_conflicts: confirm_conflicts,
            confirm_shortening: confirm_shortening,
            actor: actor,
            extra_recipient_ids: extra_recipient_ids
          )
        end
      end

      if transaction_wrapper
        transaction_wrapper.call(&run_attempt)
      else
        School.find(@school.id).with_lock("FOR NO KEY UPDATE", requires_new: true, &run_attempt)
      end
    rescue LockRetryNeeded
      retry if attempts < MAX_LOCK_ATTEMPTS

      raise BusyError
    rescue CohortEmails::ScheduleApprover::MissingRecipientLocks => error
      extra_recipient_ids |= error.user_ids
      retry if attempts < MAX_LOCK_ATTEMPTS

      raise BusyError
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
      raise BusyError
    end
  end

  private

  def apply_once!(cohort_id:, add:, remove_ids:, fingerprint:, cutoff_date:, confirm_conflicts:, confirm_shortening:, actor:, extra_recipient_ids: [])
    setting = SchoolSetting.find_or_create_for_context!(@context)
    setting.lock!
    unless FeatureSwitches.enabled?(:learning_skip_dates, school: FeatureSwitches.for_setting(setting, school_id: @school.id, school_slug: @school.slug))
      raise FeatureDisabledError
    end

    @school_time_zone = LearningCalendar.time_zone(school_id: @school.id)
    @today = LearningCalendar.today(at: Time.current.utc, school_id: @school.id)
    reject_old_cutoff!(cutoff_date, @today)

    prelim_cohort = resolve_optional_cohort!(cohort_id)
    prelim_adds = normalize_adds(add, scope_cohort: prelim_cohort)
    prelim_remove_ids = normalize_remove_ids(remove_ids)

    prelim_skip_dates = load_school_skip_dates
    prelim_removed_rows = resolve_removals!(prelim_skip_dates, prelim_remove_ids, scope_cohort: prelim_cohort)
    affected_cohort_ids = affected_cohort_ids_for(scope_cohort: prelim_cohort, adds: prelim_adds, removed_rows: prelim_removed_rows)

    locked_cohorts, locked_curriculum_ids, locked_actor, locked_signer_review_recipients = lock_batch_resources!(
      scope_cohort_id: prelim_cohort&.id,
      affected_cohort_ids: affected_cohort_ids,
      actor: actor,
      extra_recipient_ids: extra_recipient_ids
    )
    locked_scope_cohort = if prelim_cohort
      locked_cohorts.find { |cohort| cohort.id == prelim_cohort.id } ||
        raise(ActiveRecord::RecordNotFound, "Couldn't find Cohort with 'id'=#{prelim_cohort.id}")
    end

    commit_time = Time.current.utc
    @today = LearningCalendar.today(at: commit_time, school_id: @school.id)
    reject_old_cutoff!(cutoff_date, @today)

    fresh_preview, raw_projections, normalized_add, normalized_remove_ids, removed_rows, existing_adjustments_by_cohort = build_preview_with_raw(
      cohort_id: locked_scope_cohort&.id,
      add: add,
      remove_ids: remove_ids,
      evaluated_at: commit_time,
      locked_cohorts: locked_cohorts,
      locked_scope_cohort: locked_scope_cohort,
      locked_curriculum_ids: locked_curriculum_ids
    )

    if fingerprint.blank? || !secure_fingerprint_match?(fresh_preview[:fingerprint], fingerprint.to_s)
      raise StalePreviewError.new(preview: fresh_preview)
    end

    if fresh_preview[:summary][:blocking_conflicts_count].positive?
      raise BlockingConflictError
    end

    if fresh_preview[:requires_conflict_confirmation] && !confirm_conflicts
      raise ConfirmationRequiredError.new(
        "Review and confirm schedule conflicts before applying.",
        code: "conflict_confirmation_required",
        details: { conflicts: fresh_preview[:conflicts] }
      )
    end

    if fresh_preview[:requires_shortening_confirmation] && !confirm_shortening
      raise ConfirmationRequiredError.new(
        "Confirm shortened learner deadlines before applying.",
        code: "shortening_confirmation_required",
        details: { shortening_warnings: fresh_preview[:shortening_warnings] }
      )
    end

    write_time = Time.current.utc
    validate_no_past_affected_removals!(removed_rows, evaluated_at: write_time)
    validate_no_past_affected_clears!(
      raw_projections: raw_projections,
      existing_adjustments_by_cohort: existing_adjustments_by_cohort,
      evaluated_at: write_time
    )
    cutoff_check_time = Time.current.utc
    reject_old_cutoff!(fresh_preview[:cutoff_date], LearningCalendar.today(at: cutoff_check_time, school_id: @school.id))
    reject_newly_closed_windows!(raw_projections, at: cutoff_check_time)

    if normalized_remove_ids.any?
      LearningSkipDate.where(school_id: @school.id, id: normalized_remove_ids).delete_all
    end

    inserted_ids_by_scope_date = Hash.new { |h, k| h[k] = [] }
    if normalized_add.any?
      timestamp = commit_time
      rows_to_insert = normalized_add.map do |item|
        {
          school_id: @school.id,
          cohort_id: item[:cohort_id],
          skip_on: item[:skip_on],
          label: item[:label],
          created_by_id: locked_actor.id,
          created_at: timestamp,
          updated_at: timestamp
        }
      end
      inserted = LearningSkipDate.insert_all!(rows_to_insert, returning: %i[id cohort_id skip_on])
      inserted.rows.each do |id, item_cohort_id, skip_on|
        cid = item_cohort_id.nil? ? nil : item_cohort_id.to_i
        date_str = skip_on.is_a?(Date) ? skip_on.iso8601 : skip_on.to_s
        inserted_ids_by_scope_date[[ cid, date_str ]] << id.to_i
      end
    end

    adjustment_rows = []
    raw_projections.each do |proj|
      next unless proj[:eligible]

      proj[:adjustments].each do |adj|
        resolved_causes = resolve_persisted_causes(
          adj[:causes],
          cohort_id: proj[:cohort_id],
          inserted_ids_by_scope_date: inserted_ids_by_scope_date
        )
        adjustment_rows << {
          school_id: @school.id,
          cohort_id: proj[:cohort_id],
          schedule_item_key: adj[:schedule_item_key],
          nominal_value: adj[:nominal_value],
          effective_value: adj[:effective_value],
          causes: resolved_causes,
          frozen_at: adj[:frozen_at],
          created_at: commit_time,
          updated_at: commit_time
        }
      end
    end

    if adjustment_rows.any?
      CohortLearningDateAdjustment.upsert_all(
        adjustment_rows,
        unique_by: :idx_cohort_learning_date_adjustments_cohort_item,
        on_duplicate: Arel.sql(<<~SQL.squish)
          nominal_value = EXCLUDED.nominal_value,
          effective_value = EXCLUDED.effective_value,
          causes = EXCLUDED.causes,
          frozen_at = EXCLUDED.frozen_at,
          updated_at = CASE
            WHEN cohort_learning_date_adjustments.nominal_value IS NOT DISTINCT FROM EXCLUDED.nominal_value
              AND cohort_learning_date_adjustments.effective_value IS NOT DISTINCT FROM EXCLUDED.effective_value
              AND cohort_learning_date_adjustments.causes IS NOT DISTINCT FROM EXCLUDED.causes
              AND cohort_learning_date_adjustments.frozen_at IS NOT DISTINCT FROM EXCLUDED.frozen_at
            THEN cohort_learning_date_adjustments.updated_at
            WHEN cohort_learning_date_adjustments.effective_value IS DISTINCT FROM EXCLUDED.effective_value
            THEN GREATEST(cohort_learning_date_adjustments.updated_at + interval '1 second', EXCLUDED.updated_at)
            ELSE GREATEST(cohort_learning_date_adjustments.updated_at, EXCLUDED.updated_at)
          END
        SQL
      )
    end

    notify_cohort_email_effective_dates!(
      locked_cohorts: locked_cohorts,
      raw_projections: raw_projections,
      setting: setting,
      now: commit_time,
      locked_signer_review_recipients: locked_signer_review_recipients
    )

    persisted_skip_dates = load_school_skip_dates
    visible_skip_dates = if locked_scope_cohort
      persisted_skip_dates.select { |row| row.cohort_id.nil? || row.cohort_id == locked_scope_cohort.id }
    else
      persisted_skip_dates
    end

    {
      applied_at: commit_time.iso8601,
      applied_adjustments_count: adjustment_rows.size,
      feature_enabled: true,
      school_time_zone: @school_time_zone,
      today: @today.iso8601,
      skip_dates: visible_skip_dates.map { |row| serialize_skip_date(row) },
      cohorts: fresh_preview[:cohorts],
      summary: fresh_preview[:summary],
      conflicts: fresh_preview[:conflicts],
      shortening_warnings: fresh_preview[:shortening_warnings]
    }
  end

  def learning_skip_dates_enabled?
    FeatureSwitches.enabled?(:learning_skip_dates, school: FeatureSwitches.for_setting(SchoolSetting.for_context(@context), school_id: @school.id, school_slug: @school.slug))
  end

  def notify_cohort_email_effective_dates!(locked_cohorts:, raw_projections:, setting:, now:, locked_signer_review_recipients: {})
    projections_by_cohort_id = raw_projections.index_by { |proj| proj[:cohort_id] }

    locked_cohorts.each do |cohort|
      proj = projections_by_cohort_id[cohort.id]
      next unless proj && proj[:eligible]

      changed_boundaries = changed_module_boundaries_for(proj)
      next if changed_boundaries.empty?

      CohortEmails::EffectiveDateObserver.call(
        cohort: cohort,
        changed_module_boundaries: changed_boundaries,
        school: @school,
        setting: setting,
        context: @context,
        now: now,
        **locked_signer_review_recipients
      )
    end
  end

  def changed_module_boundaries_for(proj)
    boundaries = []
    proj[:modules].each do |mod|
      slots = mod[:slots]
      next if slots.blank?

      previous_dates = slots.map { |slot| Date.iso8601(slot[:previous_effective_date]) }
      current_dates = slots.map { |slot| Date.iso8601(slot[:effective_date]) }
      boundaries << [ mod[:module_id], "module_start" ] if previous_dates.min != current_dates.min
      boundaries << [ mod[:module_id], "module_end" ] if previous_dates.max != current_dates.max
    end
    boundaries
  end

  def feature_transition_id
    # Use the school switch writer's existing audit record as the review version.
    # Ignore settings saves that leave the switch in the same state.
    FeatureSwitchChange.where(school_id: @school.id, cohort_id: nil)
      .where(<<~SQL.squish)
        ("before" #>> '{features,learning_skip_dates}')
          IS DISTINCT FROM ("after" #>> '{features,learning_skip_dates}')
      SQL
      .maximum(:id)
  end

  def resolve_optional_cohort!(cohort_id)
    return if cohort_id.nil?

    @context.cohorts.find(normalize_cohort_id!(cohort_id))
  end

  def normalize_cohort_id!(raw_id)
    id = Integer(raw_id.to_s, 10, exception: false) if (raw_id.is_a?(Integer) || raw_id.is_a?(String)) && /\A[0-9]+\z/.match?(raw_id.to_s)
    raise ValidationError, "cohort_id must be a positive integer ID" unless id&.between?(1, 2**63 - 1)

    id
  end

  def reject_old_cutoff!(cutoff_date, today)
    return if cutoff_date.blank? || cutoff_date.to_s == today.iso8601

    raise StalePreviewError.new(message: "The school day changed. Run a new preview before applying.")
  end

  def reject_newly_closed_windows!(projections, at:)
    closed_during_apply = projections.any? do |projection|
      projection[:modules].any? do |mod|
        mod[:submission_windows].any? do |window|
          window[:changed] && Time.iso8601(window[:previous_effective_close_at]) <= at
        end
      end
    end
    if closed_during_apply
      raise StalePreviewError.new(message: "A weekly deadline passed. Run a new preview before applying.")
    end
  end

  def load_school_skip_dates
    LearningSkipDate.for_school(@school.id).ordered.to_a
  end

  def build_preview(cohort_id:, add:, remove_ids:, evaluated_at:)
    preview_payload, _raw = build_preview_with_raw(
      cohort_id: cohort_id,
      add: add,
      remove_ids: remove_ids,
      evaluated_at: evaluated_at
    )
    preview_payload
  end

  def build_preview_with_raw(cohort_id:, add:, remove_ids:, evaluated_at:, locked_cohorts: nil, locked_scope_cohort: nil, locked_curriculum_ids: nil)
    # The publisher holds the settings lock. For an unlocked preview, read the
    # version before checking the switch so a concurrent re-enable cannot give
    # a pre-transition review the new version.
    transition_id = feature_transition_id
    raise FeatureDisabledError unless locked_cohorts || learning_skip_dates_enabled?

    today = LearningCalendar.today(at: evaluated_at, school_id: @school.id)
    scope_cohort = locked_cohorts ? locked_scope_cohort : resolve_optional_cohort!(cohort_id)
    normalized_add = normalize_adds(add, scope_cohort: scope_cohort, today: today)
    normalized_remove_ids = normalize_remove_ids(remove_ids)

    existing_skip_dates = load_school_skip_dates
    removed_rows = resolve_removals!(existing_skip_dates, normalized_remove_ids, scope_cohort: scope_cohort)

    validate_no_duplicate_adds!(existing_skip_dates, normalized_add, normalized_remove_ids)

    affected_cohort_ids = affected_cohort_ids_for(scope_cohort: scope_cohort, adds: normalized_add, removed_rows: removed_rows)
    cohorts = if locked_cohorts
      locked_set = locked_curriculum_ids.to_set
      unless locked_cohorts.all? { |cohort| cohort.curriculum_id.nil? || locked_set.include?(cohort.curriculum_id) }
        raise LockRetryNeeded
      end
      locked_cohorts
    else
      load_target_cohorts(scope_cohort: scope_cohort, affected_cohort_ids: affected_cohort_ids)
    end
    dataset = load_cohort_dataset(cohorts)

    validate_no_past_affected_removals!(
      removed_rows,
      evaluated_at: evaluated_at
    )

    resulting_skip_rows = build_resulting_skip_rows(existing_skip_dates, normalized_add, normalized_remove_ids)
    projections = project_cohorts(
      cohorts: cohorts,
      dataset: dataset,
      skip_dates_rows: resulting_skip_rows,
      evaluated_at: evaluated_at
    )

    all_conflicts = projections.flat_map { |proj| proj[:conflicts] }
    all_shortening = projections.flat_map { |proj| proj[:shortening_warnings] }
    blocking_count = all_conflicts.count { |c| c[:severity] == "blocking" }
    warning_conflicts_count = all_conflicts.count { |c| c[:severity] != "blocking" }

    fingerprint = compute_fingerprint(
      transition_id: transition_id,
      today: today,
      existing_skip_dates: existing_skip_dates,
      resulting_skip_rows: resulting_skip_rows,
      cohorts: cohorts,
      dataset: dataset,
      projections: projections
    )

    visible_resulting = if scope_cohort
      resulting_skip_rows.select { |row| row[:cohort_id].nil? || row[:cohort_id] == scope_cohort.id }
    else
      resulting_skip_rows
    end

    summary = {
      affected_cohorts_count: projections.count { |p| p[:eligible] && p[:changed_items_count].positive? },
      evaluated_cohorts_count: projections.size,
      changed_slots_count: projections.sum { |p| p[:modules].sum { |m| m[:slots].count { |s| s[:changed] } } },
      changed_lessons_count: projections.sum { |p| p[:modules].sum { |m| m[:lessons].count { |l| l[:changed] } } },
      changed_windows_count: projections.sum { |p| p[:modules].sum { |m| m[:submission_windows].count { |w| w[:changed] } } },
      frozen_items_count: projections.sum { |p| p[:frozen_items_count] },
      conflicts_count: all_conflicts.size,
      blocking_conflicts_count: blocking_count,
      shortening_warnings_count: all_shortening.size
    }

    payload = {
      feature_enabled: true,
      school_time_zone: @school_time_zone,
      evaluated_at: evaluated_at.iso8601,
      cutoff_date: today.iso8601,
      fingerprint: fingerprint,
      can_apply: blocking_count.zero?,
      requires_conflict_confirmation: blocking_count.zero? && warning_conflicts_count.positive?,
      requires_shortening_confirmation: all_shortening.any?,
      requested_changes: {
        add: normalized_add.map { |item| { skip_on: item[:skip_on].iso8601, label: item[:label], cohort_id: item[:cohort_id], scope: item[:cohort_id].nil? ? "school" : "cohort" } },
        remove: removed_rows.map { |row| serialize_skip_date(row) }
      },
      resulting_skip_dates: visible_resulting.map do |row|
        {
          id: row[:id],
          school_id: @school.id,
          cohort_id: row[:cohort_id],
          scope: row[:cohort_id].nil? ? "school" : "cohort",
          skip_on: row[:skip_on].iso8601,
          label: row[:label]
        }
      end,
      summary: summary,
      cohorts: projections.map { |proj| serialize_cohort_projection(proj) },
      conflicts: all_conflicts,
      shortening_warnings: all_shortening
    }

    [ payload, projections, normalized_add, normalized_remove_ids, removed_rows, dataset[:adjustments_by_cohort] ]
  end

  def normalize_adds(raw_adds, scope_cohort:, today: @today)
    return [] if raw_adds.nil?
    raise ValidationError, "add must be an array" unless raw_adds.is_a?(Array)

    seen_in_request = Set.new
    raw_adds.map do |raw|
      item = raw.is_a?(ActionController::Parameters) ? raw.to_unsafe_h : raw
      raise ValidationError, "add must contain objects" unless item.is_a?(Hash)

      item = item.stringify_keys
      raw_date = item["skip_on"].to_s.strip
      raise ValidationError, "skip_on is required for every added skip date" if raw_date.blank?

      parsed_date = begin
        Date.iso8601(raw_date)
      rescue ArgumentError
        raise ValidationError, "skip_on '#{raw_date}' must be a valid YYYY-MM-DD date"
      end

      if parsed_date < today
        raise ValidationError, "Cannot add a past skip date (#{parsed_date.iso8601}); dates must be on or after #{today.iso8601}."
      end

      item_cohort_id = item["cohort_id"].nil? ? nil : normalize_cohort_id!(item["cohort_id"])
      if scope_cohort
        if item_cohort_id.present? && item_cohort_id != scope_cohort.id
          raise ValidationError, "Added skip dates in a cohort request must target cohort #{scope_cohort.id}."
        end
        item_cohort_id = scope_cohort.id
      elsif item_cohort_id.present?
        @context.cohorts.find(item_cohort_id)
      end

      label = item["label"].to_s.strip.presence
      if label && label.length > 120
        raise ValidationError, "Skip date label must be 120 characters or fewer"
      end

      dedupe_key = [ item_cohort_id, parsed_date ]
      unless seen_in_request.add?(dedupe_key)
        raise ValidationError, "Duplicate skip date #{parsed_date.iso8601} in the same scope"
      end

      { cohort_id: item_cohort_id, skip_on: parsed_date, label: label }
    end
  end

  def normalize_remove_ids(raw_ids)
    return [] if raw_ids.nil?
    raise ValidationError, "remove_ids must be an array" unless raw_ids.is_a?(Array)

    raw_ids.map do |id|
      parsed = Integer(id.to_s, 10, exception: false)
      raise ValidationError, "remove_ids must contain integer IDs" unless parsed&.positive?

      parsed
    end.uniq
  end

  def resolve_removals!(existing_skip_dates, remove_ids, scope_cohort:)
    return [] if remove_ids.empty?

    by_id = existing_skip_dates.index_by(&:id)
    remove_ids.map do |id|
      row = by_id[id]
      raise ActiveRecord::RecordNotFound, "Skip date #{id} was not found" unless row
      if scope_cohort && row.cohort_id != scope_cohort.id
        raise ValidationError, "Cohort-scoped removal cannot remove school-wide or other-cohort skip date #{id}."
      end

      row
    end
  end

  def validate_no_duplicate_adds!(existing_skip_dates, adds, remove_ids)
    remove_set = remove_ids.to_set
    remaining_keys = existing_skip_dates
      .reject { |row| remove_set.include?(row.id) }
      .map { |row| [ row.cohort_id, row.skip_on ] }
      .to_set

    adds.each do |item|
      if remaining_keys.include?([ item[:cohort_id], item[:skip_on] ])
        scope_label = item[:cohort_id].nil? ? "school" : "cohort"
        raise ValidationError, "#{item[:skip_on].iso8601} is already scheduled as a #{scope_label} skip date"
      end
    end
  end

  def validate_no_past_affected_removals!(removed_rows, evaluated_at:)
    return if removed_rows.empty?

    removed_ids = removed_rows.map(&:id)
    base = CohortLearningDateAdjustment.where(school_id: @school.id)
    candidates = removed_ids
      .map { |id| base.where("cohort_learning_date_adjustments.causes @> ?::jsonb", [ { skip_date_id: id } ].to_json) }
      .reduce(:or)
      .pluck(:causes)
    return if candidates.empty?

    removed_id_set = removed_ids.to_set
    locked_ids = Set.new
    candidates.each do |causes|
      Array(causes).each do |entry|
        skip_date_id = entry["skip_date_id"]
        next unless removed_id_set.include?(skip_date_id)
        next unless CohortLearningDateAdjustment.cause_in_effect?(entry, at: evaluated_at)

        locked_ids.add(skip_date_id)
      end
    end

    removed_rows.each do |row|
      if locked_ids.include?(row.id)
        raise PastDateLockedError, "Past skip date #{row.skip_on.iso8601} affected an existing cohort and cannot be removed."
      end
    end
  end

  def validate_no_past_affected_clears!(raw_projections:, existing_adjustments_by_cohort:, evaluated_at:)
    raw_projections.each do |proj|
      next unless proj[:eligible]

      existing_by_key = existing_adjustments_by_cohort.fetch(proj[:cohort_id], {})
      next if existing_by_key.empty?

      proj[:adjustments].each do |adj|
        existing_fact = existing_by_key[adj[:schedule_item_key]]
        next unless existing_fact

        next_causes_by_id = {}
        Array(adj[:causes]).each do |entry|
          id = entry["skip_date_id"]
          next unless id

          effect_at = Time.iso8601(entry.fetch("effect_at").to_s).utc.change(usec: 0)
          prev = next_causes_by_id[id]
          next_causes_by_id[id] = effect_at if prev.nil? || effect_at < prev
        end

        existing_fact.causes.each do |stored|
          next unless CohortLearningDateAdjustment.cause_in_effect?(stored, at: evaluated_at)

          stored_id = stored["skip_date_id"]
          stored_effect_at = Time.iso8601(stored.fetch("effect_at").to_s).utc.change(usec: 0)
          preserved_effect_at = next_causes_by_id[stored_id]
          next if preserved_effect_at && preserved_effect_at <= stored_effect_at

          raise PastDateLockedError, "Past skip date #{stored['date']} affected an existing cohort and cannot be removed."
        end
      end
    end
  end

  def resolve_persisted_causes(raw_causes, cohort_id:, inserted_ids_by_scope_date:)
    resolved = []
    Array(raw_causes).each do |entry|
      date_str = entry.fetch("date")
      effect_at = entry.fetch("effect_at")
      if entry["skip_date_id"].present?
        resolved << {
          "skip_date_id" => entry["skip_date_id"].to_i,
          "date" => date_str,
          "effect_at" => effect_at
        }
      else
        matching_ids = inserted_ids_by_scope_date[[ nil, date_str ]] +
          inserted_ids_by_scope_date[[ cohort_id, date_str ]]
        if matching_ids.empty?
          raise Error.new(
            "Could not resolve skip_date_id for cause on #{date_str}.",
            code: "invalid_skip_date",
            status: :internal_server_error
          )
        end

        matching_ids.each do |inserted_id|
          resolved << {
            "skip_date_id" => inserted_id,
            "date" => date_str,
            "effect_at" => effect_at
          }
        end
      end
    end

    CohortLearningDateAdjustment.canonicalize_causes(resolved)
  end

  def partition_skip_dates(skip_dates_rows)
    school_inputs = []
    cohort_inputs_map = Hash.new { |h, k| h[k] = [] }
    skip_dates_rows.each do |row|
      id = row.is_a?(LearningSkipDate) ? row.id : row[:id]
      cid = row.is_a?(LearningSkipDate) ? row.cohort_id : row[:cohort_id]
      skip_on = row.is_a?(LearningSkipDate) ? row.skip_on : row[:skip_on]
      input = LearningDateProjector::SkipDateInput.new(id: id, cohort_id: cid, skip_on: skip_on)
      if cid.nil?
        school_inputs << input
      else
        cohort_inputs_map[cid] << input
      end
    end
    [ school_inputs, cohort_inputs_map ]
  end

  def affected_cohort_ids_for(scope_cohort:, adds:, removed_rows:)
    return [ scope_cohort.id ] if scope_cohort

    school_wide_change = adds.any? { |a| a[:cohort_id].nil? } || removed_rows.any? { |r| r.cohort_id.nil? }
    return nil if school_wide_change || (adds.empty? && removed_rows.empty?)

    (adds.filter_map { |a| a[:cohort_id] } + removed_rows.filter_map(&:cohort_id)).uniq.sort
  end

  def load_target_cohorts(scope_cohort:, affected_cohort_ids:)
    if scope_cohort
      [ scope_cohort ]
    elsif affected_cohort_ids
      @context.cohorts.where(id: affected_cohort_ids).order(:id).to_a
    else
      @context.cohorts.where.not(status: Cohort.statuses.fetch("archived")).order(:id).to_a
    end
  end

  # Acquire transaction-scoped row locks in canonical ascending order matching
  # CurriculumCopyForCohort, ModulesController, and LessonsController so a
  # concurrent schedule/lesson insert or edit cannot slip between fingerprint
  # verification and publication. Always locks curricula (L3) and the actor's
  # users row (L4) before cohorts (L6), and restarts the transaction from
  # scratch if any locked cohort moved onto an unlocked curriculum. Row locks
  # only (transaction-mode PgBouncer safe).
  def lock_batch_resources!(scope_cohort_id:, affected_cohort_ids:, actor:, extra_recipient_ids: [])
    cohort_scope = if scope_cohort_id
      @context.cohorts.where(id: scope_cohort_id)
    elsif affected_cohort_ids
      @context.cohorts.where(id: affected_cohort_ids)
    else
      @context.cohorts.where.not(status: Cohort.statuses.fetch("archived"))
    end

    initial_curriculum_ids = cohort_scope.distinct.pluck(:curriculum_id).compact.uniq.sort
    locked_curriculum_ids = if initial_curriculum_ids.any?
      Curriculum.where(id: initial_curriculum_ids, school_id: @school.id).order(:id).lock("FOR SHARE").pluck(:id)
    else
      []
    end

    # L4/L5 before L6 (cohorts): account deletion completion locks the requester's
    # users row FOR NO KEY UPDATE first, then scrubs learning_skip_dates.created_by_id,
    # and signer-review lifecycle checks require L4/L5 recipient fences before L6.
    candidate_cohort_ids = cohort_scope.pluck(:id)
    signer_recipient_ids = CohortEmails::CohortLifecycleHandler.signer_review_recipient_ids(
      school_id: @school.id,
      cohort_ids: candidate_cohort_ids
    )
    target_recipient_ids = (signer_recipient_ids + Array(extra_recipient_ids)).compact.map(&:to_i).uniq
    locked_actor, locked_signer_review_recipients = lock_actor_and_recipients!(actor, target_recipient_ids)

    locked_cohorts = cohort_scope.order(:id).lock("FOR NO KEY UPDATE").to_a
    if scope_cohort_id && locked_cohorts.empty?
      raise ActiveRecord::RecordNotFound, "Couldn't find Cohort with 'id'=#{scope_cohort_id}"
    end

    # Never request a curriculum lock while holding cohort locks: abort and
    # restart lock acquisition from scratch if any cohort moved curricula.
    actual_curriculum_ids = locked_cohorts.map(&:curriculum_id).compact.uniq.sort
    unless (actual_curriculum_ids - locked_curriculum_ids).empty?
      raise LockRetryNeeded
    end

    locked_cohort_ids = locked_cohorts.map(&:id)
    # Learner submissions take this lock before rechecking availability and
    # writing evidence. Hold it before reading evidence through publication.
    Enrollment.where(cohort_id: locked_cohort_ids, school_id: @school.id).order(:id).lock("FOR NO KEY UPDATE").pluck(:id)

    module_ids = if actual_curriculum_ids.any?
      CurriculumModule.where(curriculum_id: actual_curriculum_ids, school_id: @school.id).order(:id).lock("FOR SHARE").pluck(:id)
    else
      []
    end

    if module_ids.any?
      Lesson.where(module_id: module_ids, school_id: @school.id).order(:id).lock("FOR SHARE").load
    end

    if locked_cohort_ids.any?
      CohortModuleSchedule.where(cohort_id: locked_cohort_ids, school_id: @school.id).order(:id).lock("FOR SHARE").load
      CohortModuleSubmissionWindow.where(cohort_id: locked_cohort_ids, school_id: @school.id).order(:id).lock("FOR SHARE").load
    end

    [ locked_cohorts, actual_curriculum_ids, locked_actor, locked_signer_review_recipients ]
  end

  def lock_actor_and_recipients!(actor, target_recipient_ids)
    raise SchoolContext::Denied unless actor&.id

    users = User.lock("FOR SHARE") # L4
    locked_users = if target_recipient_ids.empty?
      [ users.find_by(id: actor.id) ].compact.index_by(&:id)
    else
      users.where(id: [ actor.id, *target_recipient_ids ]).order(:id).index_by(&:id)
    end
    locked_actor = locked_users[actor.id]
    if locked_actor.nil? || locked_actor.archived? || DataDeletionRequest.status_completed.exists?(user_id: locked_actor.id)
      raise SchoolContext::Denied
    end

    locked_memberships = if target_recipient_ids.any?
      SchoolMembership.where(school_id: @school.id, user_id: target_recipient_ids).order(:id).lock("FOR SHARE").index_by(&:user_id) # L5
    else
      {}
    end
    [
      locked_actor,
      {
        locked_users: locked_users.slice(*target_recipient_ids),
        locked_memberships:,
        locked_user_ids: target_recipient_ids.to_set
      }
    ]
  end

  def load_cohort_dataset(cohorts)
    cohort_ids = cohorts.map(&:id)
    curriculum_ids = cohorts.map(&:curriculum_id).uniq
    return empty_dataset if cohort_ids.empty?

    modules = CurriculumModule.where(curriculum_id: curriculum_ids)
      .where(school_id: @school.id)
      .order(:position, :id)
      .to_a
    modules_by_curriculum = modules.group_by(&:curriculum_id)
    module_ids = modules.map(&:id)

    lessons = if module_ids.any?
      Lesson.where(module_id: module_ids, school_id: @school.id, archived_at: nil, published: true)
        .order(:release_day, :position, :id)
        .to_a
    else
      []
    end
    lessons_by_module = lessons.group_by(&:module_id)

    schedules = CohortModuleSchedule.where(cohort_id: cohort_ids, school_id: @school.id).to_a
    schedules_by_cohort_module = schedules.index_by { |s| [ s.cohort_id, s.module_id ] }

    windows = CohortModuleSubmissionWindow.where(cohort_id: cohort_ids, school_id: @school.id)
      .order(:week_number, :id)
      .to_a
    windows_by_cohort_module = windows.group_by { |w| [ w.cohort_id, w.module_id ] }

    adjustments_by_cohort = CohortLearningDateLookup.for_cohorts(cohort_ids, school_id: @school.id)

    enrollments_by_cohort = Enrollment.where(cohort_id: cohort_ids, school_id: @school.id)
      .where(status: %i[active paused])
      .pluck(:cohort_id, :id)
      .group_by(&:first)
      .transform_values { |pairs| pairs.map(&:last) }

    module_overrides_by_cohort = Hash.new { |h, k| h[k] = [] }
    ModuleAssignment.joins(:enrollment)
      .where(enrollments: { cohort_id: cohort_ids, school_id: @school.id })
      .where("module_assignments.unlock_date_override IS NOT NULL OR module_assignments.unlocked = TRUE")
      .pluck("enrollments.cohort_id", :id, :enrollment_id, :module_id, :unlocked, :unlock_date_override)
      .each do |cid, id, enrollment_id, module_id, unlocked, unlock_date_override|
        module_overrides_by_cohort[cid] << LearningDateProjector::OverrideInput.new(
          kind: :module,
          enrollment_id: enrollment_id,
          target_id: id,
          module_id: module_id,
          lesson_id: nil,
          unlocked: unlocked,
          unlock_date_override: unlock_date_override
        )
      end

    lesson_overrides_by_cohort = Hash.new { |h, k| h[k] = [] }
    LessonAssignment.joins(:enrollment, :lesson)
      .where(enrollments: { cohort_id: cohort_ids, school_id: @school.id })
      .where("lesson_assignments.unlock_date_override IS NOT NULL OR lesson_assignments.unlocked = TRUE")
      .pluck("enrollments.cohort_id", :id, :enrollment_id, "lessons.module_id", :lesson_id, :unlocked, :unlock_date_override)
      .each do |cid, id, enrollment_id, module_id, lesson_id, unlocked, unlock_date_override|
        lesson_overrides_by_cohort[cid] << LearningDateProjector::OverrideInput.new(
          kind: :lesson,
          enrollment_id: enrollment_id,
          target_id: id,
          module_id: module_id,
          lesson_id: lesson_id,
          unlocked: unlocked,
          unlock_date_override: unlock_date_override
        )
      end

    submitted_lessons_by_cohort = Hash.new { |h, k| h[k] = Set.new }
    Submission.joins(:enrollment, :content_block)
      .where(enrollments: { cohort_id: cohort_ids, school_id: @school.id })
      .distinct
      .pluck("enrollments.cohort_id", "content_blocks.lesson_id")
      .each { |cid, lid| submitted_lessons_by_cohort[cid].add(lid) }

    extensions_by_cohort = Hash.new { |h, k| h[k] = [] }
    LearnerExtension.joins(:enrollment)
      .where(enrollments: { cohort_id: cohort_ids, school_id: @school.id }, removed_at: nil)
      .pluck("enrollments.cohort_id", :enrollment_id, :scope, :module_id, :lesson_id, :week_number, :submissions_close_at)
      .each do |cid, enrollment_id, scope, module_id, lesson_id, week_number, submissions_close_at|
        extensions_by_cohort[cid] << LearningDateProjector::ExtensionInput.new(
          enrollment_id: enrollment_id,
          scope: scope,
          module_id: module_id,
          lesson_id: lesson_id,
          week_number: week_number,
          submissions_close_at: submissions_close_at.utc
        )
      end

    {
      modules_by_curriculum: modules_by_curriculum,
      lessons_by_module: lessons_by_module,
      schedules_by_cohort_module: schedules_by_cohort_module,
      windows_by_cohort_module: windows_by_cohort_module,
      adjustments_by_cohort: adjustments_by_cohort,
      enrollments_by_cohort: enrollments_by_cohort,
      module_overrides_by_cohort: module_overrides_by_cohort,
      lesson_overrides_by_cohort: lesson_overrides_by_cohort,
      submitted_lessons_by_cohort: submitted_lessons_by_cohort,
      extensions_by_cohort: extensions_by_cohort
    }
  end

  def empty_dataset
    {
      modules_by_curriculum: {},
      lessons_by_module: {},
      schedules_by_cohort_module: {},
      windows_by_cohort_module: {},
      adjustments_by_cohort: {},
      enrollments_by_cohort: {},
      module_overrides_by_cohort: {},
      lesson_overrides_by_cohort: {},
      submitted_lessons_by_cohort: {},
      extensions_by_cohort: {}
    }
  end

  def build_resulting_skip_rows(existing_skip_dates, adds, remove_ids)
    remove_set = remove_ids.to_set
    kept = existing_skip_dates.reject { |row| remove_set.include?(row.id) }.map do |row|
      { id: row.id, cohort_id: row.cohort_id, skip_on: row.skip_on, label: row.label }
    end
    added = adds.map do |item|
      { id: nil, cohort_id: item[:cohort_id], skip_on: item[:skip_on], label: item[:label] }
    end
    (kept + added).sort_by { |r| [ r[:skip_on], r[:cohort_id] || -1, r[:id] || Float::INFINITY ] }
  end

  def project_cohorts(cohorts:, dataset:, skip_dates_rows:, evaluated_at: @now)
    school_inputs, cohort_inputs_map = partition_skip_dates(skip_dates_rows)

    cohorts.map do |cohort|
      cohort_skip_inputs = school_inputs + cohort_inputs_map.fetch(cohort.id, [])
      module_inputs = build_module_inputs_for_cohort(cohort, dataset)

      overrides = dataset[:module_overrides_by_cohort].fetch(cohort.id, []) +
        dataset[:lesson_overrides_by_cohort].fetch(cohort.id, [])

      LearningDateProjector.new(
        cohort: cohort,
        modules: module_inputs,
        skip_dates: cohort_skip_inputs,
        existing_adjustments: dataset[:adjustments_by_cohort].fetch(cohort.id, {}),
        school_time_zone: @school_time_zone,
        evaluated_at: evaluated_at,
        fixed_overrides: overrides,
        submitted_lesson_ids: dataset[:submitted_lessons_by_cohort].fetch(cohort.id, Set.new),
        learner_extensions: dataset[:extensions_by_cohort].fetch(cohort.id, []),
        active_enrollment_ids: dataset[:enrollments_by_cohort].fetch(cohort.id, [])
      ).call
    end
  end

  def build_module_inputs_for_cohort(cohort, dataset)
    assigned_modules_for_cohort(cohort, dataset).map do |mod|
      schedule = dataset[:schedules_by_cohort_module][[ cohort.id, mod.id ]]
      nominal_start = schedule&.start_date || mod.legacy_start_date_for(cohort)
      mod_lessons = dataset[:lessons_by_module].fetch(mod.id, []).map do |lesson|
        LearningDateProjector::LessonInput.new(
          id: lesson.id,
          module_id: mod.id,
          title: lesson.title,
          release_day: lesson.release_day,
          position: lesson.position
        )
      end
      mod_windows = dataset[:windows_by_cohort_module].fetch([ cohort.id, mod.id ], []).map do |w|
        LearningDateProjector::WindowInput.new(
          id: w.id,
          module_id: mod.id,
          week_number: w.week_number,
          submissions_close_at: w.submissions_close_at
        )
      end
      LearningDateProjector::ModuleInput.new(
        id: mod.id,
        name: mod.name,
        position: mod.position,
        schedule_days: mod.schedule_days,
        day_offset: mod.day_offset,
        nominal_start_date: nominal_start,
        lessons: mod_lessons,
        submission_windows: mod_windows
      )
    end
  end

  def assigned_modules_for_cohort(cohort, dataset)
    all_modules = dataset[:modules_by_curriculum].fetch(cohort.curriculum_id, [])
    return all_modules if cohort.content_defaults.nil?

    assigned_ids = cohort.content_defaults.each_with_object(Set.new) do |(mod_id, cfg), set|
      set.add(mod_id.to_i) if cfg.is_a?(Hash) && cfg["assigned"]
    end
    all_modules.select { |mod| assigned_ids.include?(mod.id) }
  end

  def compute_fingerprint(transition_id:, today:, existing_skip_dates:, resulting_skip_rows:, cohorts:, dataset:, projections:)
    canonical = {
      school_id: @school.id,
      transition_id: transition_id,
      school_time_zone: @school_time_zone,
      cutoff_date: today.iso8601,
      existing_skip_dates: existing_skip_dates.map { |r| [ r.id, r.cohort_id, r.skip_on.iso8601, r.label ] },
      resulting_skip_dates: resulting_skip_rows.map { |r| [ r[:cohort_id], r[:skip_on].iso8601, r[:label] ] },
      cohorts: cohorts.map do |cohort|
        mods = assigned_modules_for_cohort(cohort, dataset)
        {
          id: cohort.id,
          curriculum_id: cohort.curriculum_id,
          start_date: cohort.start_date&.iso8601,
          end_date: cohort.end_date&.iso8601,
          course_delivery: cohort.course_delivery,
          learner_pace_weeks: cohort.learner_pace_weeks,
          status: cohort.status,
          modules: mods.map do |m|
            sched = dataset[:schedules_by_cohort_module][[ cohort.id, m.id ]]
            [
              m.id, m.schedule_days, m.day_offset,
              (sched&.start_date || m.legacy_start_date_for(cohort)).iso8601,
              dataset[:lessons_by_module].fetch(m.id, []).map { |l| [ l.id, l.release_day ] },
              dataset[:windows_by_cohort_module].fetch([ cohort.id, m.id ], []).map { |w| [ w.id, w.week_number, w.submissions_close_at&.utc&.iso8601 ] }
            ]
          end,
          existing_adjustments: dataset[:adjustments_by_cohort].fetch(cohort.id, {}).sort.map do |k, f|
            [ k, f.nominal_value, f.effective_value, f.frozen_at&.utc&.iso8601, canonical_causes_for_fingerprint(f.causes) ]
          end,
          fixed_overrides: (
            dataset[:module_overrides_by_cohort].fetch(cohort.id, []) +
            dataset[:lesson_overrides_by_cohort].fetch(cohort.id, [])
          ).map { |o| [ o.kind.to_s, o.target_id, o.module_id, o.lesson_id, o.unlocked, o.unlock_date_override&.iso8601 ] }
            .sort_by { |tuple| total_sort_key(tuple) },
          submitted_lesson_ids: dataset[:submitted_lessons_by_cohort].fetch(cohort.id, Set.new).to_a.sort,
          learner_extensions: dataset[:extensions_by_cohort].fetch(cohort.id, [])
            .map { |e| [ e.enrollment_id, e.scope, e.module_id, e.lesson_id, e.week_number, e.submissions_close_at.utc.iso8601 ] }
            .sort_by { |tuple| total_sort_key(tuple) }
        }
      end,
      projected: projections.map do |proj|
        {
          cohort_id: proj[:cohort_id],
          eligible: proj[:eligible],
          adjustments: proj[:adjustments]
            .map { |a| [ a[:schedule_item_key], a[:nominal_value], a[:effective_value], a[:frozen_at]&.utc&.iso8601, canonical_causes_for_fingerprint(a[:causes]) ] }
            .sort_by { |tuple| total_sort_key(tuple) },
          conflicts: proj[:conflicts]
            .map { |c| [ c[:code], c[:severity], c[:module_id], c[:lesson_id], c[:schedule_item_key], c[:date], c[:conflicting_date] ] }
            .sort_by { |tuple| total_sort_key(tuple) },
          shortening_warnings: proj[:shortening_warnings]
            .map { |w| [ w[:schedule_item_key], w[:previous_close_at], w[:proposed_close_at], w[:affected_learners_count] ] }
            .sort_by { |tuple| total_sort_key(tuple) }
        }
      end
    }
    Digest::SHA256.hexdigest(JSON.generate(canonical))
  end

  def canonical_causes_for_fingerprint(causes)
    Array(causes)
      .map { |c| [ c["skip_date_id"], c["date"].to_s, c["effect_at"].to_s ] }
      .sort_by { |tuple| total_sort_key(tuple) }
  end

  def total_sort_key(tuple)
    tuple.map do |value|
      case value
      when nil then [ 0, "" ]
      when false then [ 1, 0 ]
      when true then [ 1, 1 ]
      when Numeric then [ 2, value ]
      when Array then [ 4, total_sort_key(value) ]
      else [ 3, value.to_s ]
      end
    end
  end

  def secure_fingerprint_match?(expected, provided)
    return false unless expected.bytesize == provided.bytesize

    ActiveSupport::SecurityUtils.secure_compare(expected, provided)
  end

  def serialize_skip_date(row)
    {
      id: row.id,
      school_id: row.school_id,
      cohort_id: row.cohort_id,
      scope: row.scope_kind,
      skip_on: row.skip_on.iso8601,
      label: row.label,
      created_by_id: row.created_by_id,
      created_at: row.created_at&.iso8601
    }
  end

  def serialize_cohort_projection(proj)
    proj.except(:adjustments)
  end

  def build_published_projections(cohorts:, dataset:)
    cohorts.map do |cohort|
      ineligible = if cohort.self_paced?
        "self_paced"
      elsif cohort.personal_release?
        "personal_release"
      elsif cohort.alumni?
        "alumni"
      end

      if ineligible
        next {
          cohort_id: cohort.id,
          cohort_name: cohort.name,
          course_delivery: cohort.course_delivery,
          cohort_start_date: cohort.start_date&.iso8601,
          cohort_end_date: cohort.end_date&.iso8601,
          eligible: false,
          ineligible_reason: ineligible,
          modules: [],
          conflicts: [],
          shortening_warnings: [],
          changed_items_count: 0,
          frozen_items_count: 0
        }
      end

      existing = dataset[:adjustments_by_cohort].fetch(cohort.id, {})
      cohort_modules = assigned_modules_for_cohort(cohort, dataset)
      projected_modules = cohort_modules.map do |mod|
        schedule = dataset[:schedules_by_cohort_module][[ cohort.id, mod.id ]]
        nominal_start = schedule&.start_date || mod.legacy_start_date_for(cohort)
        pattern = CurriculumModule::SCHEDULE_PATTERNS[mod.schedule_days] || CurriculumModule::SCHEDULE_PATTERNS["weekdays"]
        first_day_index = pattern.min || 0
        lessons_by_day = dataset[:lessons_by_module].fetch(mod.id, []).group_by(&:release_day)
        release_days = lessons_by_day.keys.sort

        slots = release_days.map do |release_day|
          nominal_date = nominal_start + (release_day - first_day_index)
          key = CohortLearningDateAdjustment.module_slot_key(mod.id, release_day)
          fact = existing[key]
          effective_date = fact ? fact.effective_date : nominal_date
          {
            schedule_item_key: key,
            release_day: release_day,
            nominal_date: nominal_date.iso8601,
            previous_effective_date: effective_date.iso8601,
            effective_date: effective_date.iso8601,
            changed: effective_date != nominal_date,
            frozen: fact&.frozen? || effective_date <= @today,
            frozen_at: fact&.frozen_at&.utc&.iso8601
          }
        end

        lessons = release_days.flat_map do |release_day|
          nominal_date = nominal_start + (release_day - first_day_index)
          slot_fact = existing[CohortLearningDateAdjustment.module_slot_key(mod.id, release_day)]
          lessons_by_day.fetch(release_day).map do |lesson|
            key = CohortLearningDateAdjustment.lesson_key(lesson.id)
            fact = existing[key]
            effective_date = fact ? fact.effective_date : (slot_fact ? slot_fact.effective_date : nominal_date)
            {
              schedule_item_key: key,
              lesson_id: lesson.id,
              title: lesson.title,
              release_day: release_day,
              nominal_date: nominal_date.iso8601,
              previous_effective_date: effective_date.iso8601,
              effective_date: effective_date.iso8601,
              changed: effective_date != nominal_date,
              frozen: fact&.frozen? || effective_date <= @today,
              frozen_at: fact&.frozen_at&.utc&.iso8601
            }
          end
        end

        windows = dataset[:windows_by_cohort_module].fetch([ cohort.id, mod.id ], []).filter_map do |window|
          next if window.submissions_close_at.blank?

          key = CohortLearningDateAdjustment.week_close_key(mod.id, window.week_number)
          fact = existing[key]
          nominal_close = window.submissions_close_at.utc.change(usec: 0)
          effective_close = fact ? fact.effective_time.change(usec: 0) : nominal_close
          {
            schedule_item_key: key,
            week_number: window.week_number,
            nominal_close_at: nominal_close.iso8601,
            previous_effective_close_at: effective_close.iso8601,
            effective_close_at: effective_close.iso8601,
            changed: effective_close != nominal_close,
            frozen: fact&.frozen? || effective_close <= @now,
            frozen_at: fact&.frozen_at&.utc&.iso8601,
            shortened: false
          }
        end

        slot_dates = slots.map { |s| Date.iso8601(s[:effective_date]) }
        {
          module_id: mod.id,
          module_name: mod.name,
          schedule_days: mod.schedule_days,
          nominal_start_date: nominal_start.iso8601,
          effective_first_slot_date: slot_dates.min&.iso8601,
          effective_last_slot_date: slot_dates.max&.iso8601,
          slots: slots,
          lessons: lessons,
          submission_windows: windows
        }
      end

      frozen_count = projected_modules.sum do |m|
        m[:slots].count { |s| s[:frozen] } + m[:lessons].count { |l| l[:frozen] } + m[:submission_windows].count { |w| w[:frozen] }
      end
      changed_count = projected_modules.sum do |m|
        m[:slots].count { |s| s[:changed] } + m[:lessons].count { |l| l[:changed] } + m[:submission_windows].count { |w| w[:changed] }
      end

      {
        cohort_id: cohort.id,
        cohort_name: cohort.name,
        course_delivery: cohort.course_delivery,
        cohort_start_date: cohort.start_date&.iso8601,
        cohort_end_date: cohort.end_date&.iso8601,
        eligible: true,
        ineligible_reason: nil,
        modules: projected_modules,
        conflicts: [],
        shortening_warnings: [],
        changed_items_count: changed_count,
        frozen_items_count: frozen_count
      }
    end
  end
end
