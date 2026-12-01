# Writes the school audit ledger (W5-AUDIT). Model callbacks call it from the
# save that makes the change, so each row joins that change's transaction: a
# failed audit write raises and rolls the change back.
#
# Writes never read. A row is built from the changed record, the request's
# actor and request id, and inserted with one INSERT (no validations, no
# lookups of the school or actor). Inside SchoolAuditLedger.batch, rows are
# buffered and flushed with one multi-row INSERT before the block's
# transaction commits, so bulk membership changes cost one ledger statement.
#
# Changesets hold changed fields only, as { field => [before, after] }.
# Values of REDACTED_FIELDS are never stored; the ledger records only that
# they changed. Membership rows name the person by user ID, never by email.
module SchoolAuditLedger
  REDACTED = "[redacted]".freeze
  REDACTED_FIELDS = %w[support_email].freeze
  BRAND_FIELDS = (School::BRAND_ATTRIBUTES.map(&:to_s) + %w[site_url]).freeze
  POLICY_FIELDS = %w[version privacy_url terms_url deletion_url].freeze
  SETTING_FIELDS = %w[public_catalog_mode review_response_time].freeze

  class Current < ActiveSupport::CurrentAttributes
    # actor: the signed-in User, or nil for system work. actor_label names
    # system work (a rake task or job). buffer collects rows inside batch.
    attribute :actor, :actor_label, :request_id, :buffer
  end

  module_function

  def record!(school_id:, action:, subject_type:, subject_id: nil, changeset: {}, details: {})
    return if school_id.nil? || !ledger_available?
    raise ArgumentError, "Unknown school audit action: #{action}" unless SchoolAuditEvent::ACTIONS.include?(action)

    row = build_row(school_id, action, subject_type, subject_id, changeset, details)
    if (buffer = Current.buffer)
      buffer << row
    else
      SchoolAuditEvent.insert_all!([ row ])
    end
    row
  end

  # Buffers every row recorded in the block and writes them with one INSERT
  # inside the same transaction. A failed flush rolls the whole block back.
  def batch
    return yield if Current.buffer

    ApplicationRecord.transaction do
      rows = Current.set(buffer: []) do
        result = yield
        [ Current.buffer, result ]
      end
      SchoolAuditEvent.insert_all!(rows.first) if rows.first.any?
      rows.last
    end
  end

  # Attributes system work (rake tasks, jobs, provisioning) to a named source.
  def as_system(label)
    Current.set(actor: nil, actor_label: label) { yield }
  end

  def membership_created(membership)
    record!(school_id: membership.school_id, action: "membership.added", subject_type: "SchoolMembership",
      subject_id: membership.id, changeset: { "role" => [ nil, membership.role ], "state" => [ nil, membership.state ] },
      details: { "user_id" => membership.user_id })
  end

  def membership_updated(membership)
    details = { "user_id" => membership.user_id }
    rows = []
    if membership.saved_change_to_state?
      from, to = membership.saved_change_to_state
      rows << [ membership_state_action(from, to), { "state" => [ from, to ] } ]
    end
    if membership.saved_change_to_role?
      rows << [ "membership.role_changed", { "role" => membership.saved_change_to_role } ]
    end
    return if rows.empty?

    batch do
      rows.each do |action, changeset|
        record!(school_id: membership.school_id, action: action, subject_type: "SchoolMembership",
          subject_id: membership.id, changeset: changeset, details: details)
      end
    end
  end

  def membership_destroyed(membership)
    action = membership.pending? ? "invite.revoked" : "membership.removed"
    record!(school_id: membership.school_id, action: action, subject_type: "SchoolMembership",
      subject_id: membership.id, changeset: { "state" => [ membership.state, nil ] },
      details: { "user_id" => membership.user_id, "deleted" => true })
  end

  def membership_state_action(from, to)
    if from == "pending" && to == "active"
      "invite.redeemed"
    elsif from == "pending" && %w[revoked paused].include?(to)
      "invite.revoked"
    elsif %w[revoked paused].include?(to)
      "membership.removed"
    elsif %w[revoked paused].include?(from)
      "membership.restored"
    else
      "membership.state_changed"
    end
  end

  # Invitation delivery. The legacy CSG path calls this from
  # UserInvitationDispatchService. School-bound delivery (W2-INV) should call
  # it from its own dispatcher with the pending membership's school.
  def invite_dispatched(school_id:, user_id:, resend:, membership_id: nil)
    record!(school_id: school_id, action: resend ? "invite.resent" : "invite.sent",
      subject_type: membership_id ? "SchoolMembership" : "User", subject_id: membership_id || user_id,
      details: { "user_id" => user_id })
  end

  def school_saved(school)
    if school.saved_change_to_id?
      return record!(school_id: school.id, action: "school.created", subject_type: "School", subject_id: school.id,
        changeset: changed_fields(school, %w[slug name time_zone]))
    end

    changeset = changed_fields(school, BRAND_FIELDS)
    return if changeset.empty?

    record!(school_id: school.id, action: "school.brand_updated", subject_type: "School", subject_id: school.id,
      changeset: changeset)
  end

  def policy_saved(policy)
    changeset = changed_fields(policy, POLICY_FIELDS)
    return if changeset.empty?

    record!(school_id: policy.school_id, action: "school.policy_updated", subject_type: "SchoolCommunityPolicy",
      subject_id: policy.id, changeset: changeset)
  end

  # Lazy default creation (SchoolSetting.current) is not an admin change, and
  # an unowned legacy row has no school to file it under until the stamp
  # migration runs, so only updates of owned rows are recorded.
  def setting_updated(setting)
    school_id = setting.school_id
    return unless school_id

    batch do
      features = feature_changes(setting.saved_change_to_features)
      if features.any?
        record!(school_id: school_id, action: "feature_switches.updated", subject_type: "SchoolSetting",
          subject_id: setting.id, changeset: features)
      end
      changeset = changed_fields(setting, SETTING_FIELDS)
      if changeset.any?
        record!(school_id: school_id, action: "school.settings_updated", subject_type: "SchoolSetting",
          subject_id: setting.id, changeset: changeset)
      end
    end
  end

  def cohort_updated(cohort)
    return unless cohort.school_id && cohort.saved_change_to_settings?

    before, after = cohort.saved_change_to_settings
    changeset = feature_changes([ (before || {})["features"], (after || {})["features"] ])
    return if changeset.empty?

    record!(school_id: cohort.school_id, action: "feature_switches.cohort_updated", subject_type: "Cohort",
      subject_id: cohort.id, changeset: changeset)
  end

  def changed_fields(record, fields)
    fields.each_with_object({}) do |field, changes|
      next unless record.saved_change_to_attribute?(field)

      before, after = record.saved_change_to_attribute(field)
      changes[field] = REDACTED_FIELDS.include?(field) ? [ before && REDACTED, after && REDACTED ] : [ before, after ]
    end
  end

  # Feature switch maps are diffed by key, as "features.<key>".
  def feature_changes(change)
    before, after = change || []
    before = before.is_a?(Hash) ? before : {}
    after = after.is_a?(Hash) ? after : {}
    (before.keys | after.keys).sort.each_with_object({}) do |key, changes|
      next if before[key] == after[key]

      changes["features.#{key}"] = [ before[key], after[key] ]
    end
  end

  # Head code tolerates the pre-migration schema (deploy and newest-first
  # rollback windows). Once the table exists, every write failure raises.
  def ledger_available?
    SchoolAuditEvent.table_exists?
  end

  def build_row(school_id, action, subject_type, subject_id, changeset, details)
    actor = Current.actor
    {
      school_id: school_id,
      actor_id: actor&.id,
      actor_kind: actor_kind(actor),
      actor_label: Current.actor_label,
      action: action,
      subject_type: subject_type,
      subject_id: subject_id,
      changeset: changeset,
      details: details,
      request_id: Current.request_id,
      created_at: Time.current
    }
  end

  def actor_kind(actor)
    return "system" unless actor&.id
    return "platform_owner" if PlatformOwner.granted_to?(actor)

    "user"
  end
end
