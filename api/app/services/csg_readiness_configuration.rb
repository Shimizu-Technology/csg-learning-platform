# Configures Code School of Guam's (school 1, slug `csg`) database brand
# columns and `school_community_policies` row so `schools:readiness[csg]`
# passes `brand_fields` and `policy_version_and_urls` using values identical to
# CSG's runtime deployment fallbacks.
#
# Dry run by default (under `while_preventing_writes`). Apply runs inside one
# transaction with `SET LOCAL` timeouts (safe for PgBouncer transaction pooling)
# and attributes audit ledger writes via `SchoolAuditLedger.as_system`.
# Conflicting non-NULL values are refused unless `OVERWRITE=1`. Rollback
# restores only fields this task set from NULL and deletes the policy row only
# if this task created it and nothing outside the task modified it.
class CsgReadinessConfiguration
  class Refused < StandardError
    attr_reader :reason, :conflicts

    def initialize(reason, message, conflicts: nil)
      @reason = reason
      @conflicts = conflicts
      super(message)
    end
  end

  APPLY_CONFIRMATION = "csg-readiness-write".freeze
  ROLLBACK_CONFIRMATION = "csg-readiness-rollback".freeze
  APPLY_AUDIT_LABEL = "task:schools:configure_csg_readiness".freeze
  ROLLBACK_AUDIT_LABEL = "task:schools:configure_csg_readiness:rollback".freeze
  LOCK_KEY = "hafa_class_csg_readiness_configuration".freeze
  LOCK_TIMEOUT = "5s".freeze
  STATEMENT_TIMEOUT = "30s".freeze
  CSG_ACCENT_COLOR = "#9c292b".freeze
  SCHOOL_FIELDS = %w[short_name accent_color support_email site_url logo_url].freeze
  POLICY_FIELDS = %w[version privacy_url terms_url deletion_url].freeze
  FLAGS = %w[APPLY DRY_RUN OVERWRITE ROLLBACK].freeze

  def initialize(env = ENV)
    @env = env
    flags = FLAGS.index_with { |name| parse_flag(name) }
    @apply_flag = flags.fetch("APPLY")
    @dry_run_raw = env["DRY_RUN"].to_s
    @dry_run = flags.fetch("DRY_RUN")
    @overwrite = flags.fetch("OVERWRITE")
    @rollback = flags.fetch("ROLLBACK")
    @apply = @apply_flag && @dry_run_raw == "0"
    @confirm = env["CONFIRM"].to_s
  end

  def run
    guard!
    check_schema!

    if @rollback
      if @dry_run
        ApplicationRecord.while_preventing_writes { perform_rollback(write: false) }
      else
        SchoolAuditLedger.as_system(ROLLBACK_AUDIT_LABEL) { with_write_transaction { perform_rollback(write: true) } }
      end
    elsif @apply
      SchoolAuditLedger.as_system(APPLY_AUDIT_LABEL) { with_write_transaction { perform_configure(write: true) } }
    else
      ApplicationRecord.while_preventing_writes { perform_configure(write: false) }
    end
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled => error
    raise Refused.new("timeout", "CSG readiness transaction timed out (#{error.class}). Nothing was committed; rerun to retry.")
  end

  private

  def parse_flag(name)
    value = @env[name].to_s
    unless [ "", "0", "1" ].include?(value)
      raise Refused.new("invalid_flag", "#{name} must be empty, 0 or 1")
    end

    value == "1"
  end

  def guard!
    raise Refused.new("conflicting_flags", "Cannot combine APPLY=1 and ROLLBACK=1") if @rollback && @apply_flag
    raise Refused.new("conflicting_flags", "Cannot combine OVERWRITE=1 and ROLLBACK=1") if @rollback && @overwrite

    if @rollback && !@dry_run && @confirm != ROLLBACK_CONFIRMATION
      raise Refused.new("confirmation_missing", "Rollback requires CONFIRM=#{ROLLBACK_CONFIRMATION}")
    end

    return unless !@rollback && @apply && @confirm != APPLY_CONFIRMATION

    raise Refused.new("confirmation_missing", "Applying requires APPLY=1 DRY_RUN=0 CONFIRM=#{APPLY_CONFIRMATION}")
  end

  def check_schema!
    missing = %w[schools school_community_policies school_audit_events].reject do |table|
      School.connection.table_exists?(table)
    end
    return if missing.empty?

    raise Refused.new("schema_not_ready", "Missing required tables: #{missing.join(', ')}")
  end

  def with_write_transaction
    School.transaction(requires_new: true) do
      connection = School.connection
      connection.execute("SET LOCAL lock_timeout = #{connection.quote(LOCK_TIMEOUT)}")
      connection.execute("SET LOCAL statement_timeout = #{connection.quote(STATEMENT_TIMEOUT)}")
      connection.execute("SELECT pg_advisory_xact_lock(hashtextextended(#{connection.quote(LOCK_KEY)}, 0))")
      yield
    end
  end

  def load_csg_school!(lock:)
    scope = lock ? School.lock : School
    school = scope.find_by(id: School::CSG_ID)
    unless school
      raise Refused.new("csg_missing", "School #{School::CSG_ID} (#{School::CSG_SLUG}) does not exist; run schools:bootstrap_csg first")
    end
    unless school.csg? && school.slug == School::CSG_SLUG
      raise Refused.new("unexpected_school", "School #{School::CSG_ID} has slug #{school.slug.inspect}, expected #{School::CSG_SLUG.inspect}")
    end

    school
  end

  def managed_school_fields
    site_url_supported? ? SCHOOL_FIELDS : SCHOOL_FIELDS.excluding("site_url")
  end

  def site_url_supported?
    School.column_names.include?("site_url")
  end

  def target_school_attributes
    brand = SchoolBrand.current
    attrs = {
      "short_name" => brand.short_name&.strip.presence,
      "accent_color" => CSG_ACCENT_COLOR,
      "support_email" => brand.support_email&.strip.presence,
      "logo_url" => nil
    }
    attrs["site_url"] = brand.site_url&.strip.presence if site_url_supported?
    attrs
  end

  def target_policy_attributes
    {
      "version" => CommunityPolicy::VERSION,
      "privacy_url" => CommunityPolicy::PRIVACY_URL,
      "terms_url" => CommunityPolicy::TERMS_URL,
      "deletion_url" => CommunityPolicy::DELETION_URL
    }
  end

  def perform_configure(write:)
    school = load_csg_school!(lock: write)
    policy_scope = write ? SchoolCommunityPolicy.lock : SchoolCommunityPolicy
    policy = policy_scope.find_by(school_id: school.id)

    target_school = target_school_attributes
    target_policy = target_policy_attributes
    check_policy_version_conflict!(policy, target_policy)
    check_conflicts!(school, policy, target_school, target_policy) unless @overwrite

    before_school = school_snapshot(school)
    before_policy = policy ? policy_snapshot(policy) : nil
    policy_existed = policy.present?
    policy ||= SchoolCommunityPolicy.new(school_id: school.id)

    school.assign_attributes(target_school)
    policy.assign_attributes(target_policy)
    school.validate!
    policy.validate!

    school_changes = diff_fields(before_school, school_snapshot(school), target_school.keys)
    policy_changes = if policy_existed
      diff_fields(before_policy, policy_snapshot(policy), POLICY_FIELDS)
    else
      POLICY_FIELDS.index_with { |field| { before: nil, after: policy.read_attribute(field) } }
    end
    policy_action = if !policy_existed
      "create"
    elsif policy_changes.any?
      "update"
    else
      "none"
    end
    already_configured = school_changes.empty? && policy_action == "none"

    if write && !already_configured
      school.save! if school.changed?
      policy.save! if policy.new_record? || policy.changed?
    end

    readiness = readiness_for(school, policy)
    if write && !readiness_passed?(readiness)
      raise Refused.new(
        "readiness_failed",
        "Readiness checks did not pass after write: #{readiness.slice(:brand_fields, :policy_version_and_urls).inspect}"
      )
    end

    status = if already_configured
      "already_configured"
    elsif write
      "applied"
    else
      "would_apply"
    end

    message = if already_configured
      "already configured"
    elsif write
      "CSG readiness settings applied"
    else
      "dry run: planned CSG readiness settings (nothing written)"
    end

    {
      mode: write ? "apply" : "dry_run",
      status: status,
      message: message,
      school_id: school.id,
      slug: school.slug,
      before: { school: before_school, policy: before_policy },
      after: { school: school_snapshot(school), policy: policy_snapshot(policy) },
      changes: {
        school: school_changes,
        policy: { action: policy_action, fields: policy_changes }
      },
      readiness: readiness
    }
  end

  def perform_rollback(write:)
    school = load_csg_school!(lock: write)
    policy_scope = write ? SchoolCommunityPolicy.lock : SchoolCommunityPolicy
    policy = policy_scope.find_by(school_id: school.id)

    target_school = target_school_attributes
    target_policy = target_policy_attributes
    before_school = school_snapshot(school)
    before_policy = policy ? policy_snapshot(policy) : nil

    reset_attrs, untouched_school = rollback_school_plan(school, target_school)
    delete_policy, untouched_policy = rollback_policy_plan(school, policy, target_policy)

    school_changes = reset_attrs.keys.index_with { |field| { before: before_school.fetch(field), after: nil } }
    policy_change = delete_policy ? { action: "delete", id: policy.id } : { action: "none" }
    nothing_to_rollback = school_changes.empty? && !delete_policy

    school.assign_attributes(reset_attrs) if reset_attrs.any?
    if write && !nothing_to_rollback
      school.save! if school.changed?
      destroy_policy_with_audit!(school, policy) if delete_policy
    end

    status = if nothing_to_rollback
      "already_rolled_back"
    elsif write
      "rolled_back"
    else
      "would_rollback"
    end

    message = if nothing_to_rollback
      "nothing to roll back"
    elsif write
      "CSG readiness settings rolled back"
    else
      "dry run: planned CSG readiness rollback (nothing written)"
    end

    untouched = {}
    untouched[:school] = untouched_school if untouched_school.any?
    untouched[:policy] = untouched_policy if untouched_policy

    {
      mode: write ? "rollback" : "rollback_dry_run",
      status: status,
      message: message,
      school_id: school.id,
      slug: school.slug,
      before: { school: before_school, policy: before_policy },
      after: { school: school_snapshot(school), policy: delete_policy ? nil : before_policy },
      changes: { school: school_changes, policy: policy_change },
      untouched: untouched
    }
  end

  def check_policy_version_conflict!(policy, target_policy)
    return unless policy
    return if policy.version == target_policy.fetch("version")

    raise Refused.new(
      "policy_version_conflict",
      "school_community_policies.version is already #{policy.version.inspect} " \
      "(expected #{target_policy.fetch('version').inspect}); refusing to replace an existing policy version " \
      "even with OVERWRITE=1 because it would re-gate learners"
    )
  end

  def check_conflicts!(school, policy, target_school, target_policy)
    conflicts = []
    target_school.each do |field, target|
      current = school.read_attribute(field)
      next if current.nil? || current == target

      conflicts << "schools.#{field} already holds #{current.inspect} (expected nil or #{target.inspect}); pass OVERWRITE=1 to replace"
    end

    if policy
      target_policy.each do |field, target|
        current = policy.read_attribute(field)
        next if current.nil? || current == target

        conflicts << "school_community_policies.#{field} already holds #{current.inspect} (expected nil or #{target.inspect}); pass OVERWRITE=1 to replace"
      end
    end

    return if conflicts.empty?

    raise Refused.new("conflict", "Conflicting non-NULL values found; pass OVERWRITE=1 to replace", conflicts: conflicts)
  end

  def rollback_school_plan(school, target_school)
    events = SchoolAuditEvent.where(
      school_id: school.id,
      subject_type: "School",
      subject_id: school.id,
      action: "school.brand_updated"
    ).order(:id).to_a

    reset_attrs = {}
    untouched = {}

    target_school.each do |field, target|
      current = school.read_attribute(field)
      field_events = events.select { |event| event.changeset.key?(field) }

      if current.nil?
        untouched[field] = "not_restorable" if task_cleared_non_null_field?(field_events, field)
        next
      end

      origin = field_origin(field_events, field)
      if origin == :set_from_null_by_task && current == target
        reset_attrs[field] = nil
      elsif origin == :set_from_null_by_task
        untouched[field] = "modified_outside_task"
      else
        untouched[field] = origin.to_s
      end
    end

    [ reset_attrs, untouched ]
  end

  def task_apply_event?(event)
    event.present? && event.actor_kind == "system" && event.actor_label == APPLY_AUDIT_LABEL
  end

  def field_origin(field_events, field)
    return :not_set_by_task if field_events.empty?
    return :modified_outside_task unless task_apply_event?(field_events.last)

    field_events.reverse_each do |event|
      return :preexisting_value unless task_apply_event?(event)

      change = event.changeset[field]
      return :modified_outside_task unless change.is_a?(Array) && change.size == 2
      return :set_from_null_by_task if change.first.nil?
    end

    :preexisting_value
  end

  def task_cleared_non_null_field?(field_events, field)
    last_event = field_events.last
    return false unless task_apply_event?(last_event)

    change = last_event.changeset[field]
    change.is_a?(Array) && change.size == 2 && !change.first.nil? && change.last.nil?
  end

  def rollback_policy_plan(school, policy, target_policy)
    return [ false, nil ] unless policy

    events = SchoolAuditEvent.where(
      school_id: school.id,
      subject_type: "SchoolCommunityPolicy",
      subject_id: policy.id,
      action: "school.policy_updated"
    ).order(:id).to_a

    first_event = events.first
    created_by_task = first_event.present? &&
      first_event.actor_kind == "system" &&
      first_event.actor_label == APPLY_AUDIT_LABEL &&
      first_event.changeset["version"].is_a?(Array) &&
      first_event.changeset["version"].first.nil?

    return [ false, "created_outside_task" ] unless created_by_task

    only_task_events = events.all? { |event| event.actor_kind == "system" && event.actor_label == APPLY_AUDIT_LABEL }
    matches_target = POLICY_FIELDS.all? { |field| policy.read_attribute(field) == target_policy[field] }
    return [ true, nil ] if only_task_events && matches_target

    [ false, "modified_outside_task" ]
  end

  def destroy_policy_with_audit!(school, policy)
    deleted_id = policy.id
    changeset = POLICY_FIELDS.each_with_object({}) do |field, map|
      before = policy.read_attribute(field)
      next if before.nil?

      map[field] = SchoolAuditLedger::REDACTED_FIELDS.include?(field) ? [ SchoolAuditLedger::REDACTED, nil ] : [ before, nil ]
    end
    policy.destroy!
    SchoolAuditLedger.record!(
      school_id: school.id,
      action: "school.policy_updated",
      subject_type: "SchoolCommunityPolicy",
      subject_id: deleted_id,
      changeset: changeset,
      details: { "deleted" => true }
    )
  end

  def school_snapshot(school)
    school.attributes.slice(*managed_school_fields)
  end

  def policy_snapshot(policy)
    policy.attributes.slice(*POLICY_FIELDS)
  end

  def diff_fields(before_hash, after_hash, fields)
    fields.each_with_object({}) do |field, changes|
      before = before_hash[field]
      after = after_hash[field]
      next if before == after

      changes[field] = { before: before, after: after }
    end
  end

  def readiness_for(school, policy)
    SchoolReadiness.call(
      school: school,
      policy: policy,
      memberships: school.school_memberships.includes(:user),
      setting: SchoolReadiness.settings_supported? ? SchoolSetting.find_by(school_id: school.id) : nil
    )
  end

  def readiness_passed?(readiness)
    readiness.dig(:brand_fields, :status) == "PASS" &&
      readiness.dig(:policy_version_and_urls, :status) == "PASS"
  end
end
