# Writes the school audit ledger (W5-AUDIT). Model callbacks call it from the
# save that makes the change, so each row joins that change's transaction: a
# failed audit write raises and rolls the change back.
#
# Writes do not read the school or actor. A row is built from the changed
# record, the request's actor and request id, and inserted with one INSERT (no
# validations). Inside SchoolAuditLedger.batch, rows are buffered and flushed
# with one multi-row INSERT before the block's transaction commits, so bulk
# membership changes cost one ledger statement. Only rows recorded at the
# batch's own transaction level are buffered; a row recorded inside a nested
# savepoint is inserted there, so it commits or rolls back with its change.
#
# Changesets hold changed fields only, as { field => [before, after] }.
# Values of REDACTED_FIELDS (contact addresses and URLs, which can carry
# signed query strings) are never stored; the ledger records only that they
# changed. Feature maps keep only known switch keys with boolean or integer
# values. Membership rows name the person by user ID, never by email.
module SchoolAuditLedger
  REDACTED = "[redacted]".freeze
  REDACTED_FIELDS = %w[support_email logo_url site_url privacy_url terms_url deletion_url cohort_email_reply_to].freeze
  BRAND_FIELDS = (School::BRAND_ATTRIBUTES.map(&:to_s) + %w[site_url]).freeze
  POLICY_FIELDS = %w[version privacy_url terms_url deletion_url].freeze
  SETTING_FIELDS = %w[public_catalog_mode review_response_time review_sla_holidays cohort_email_reply_to].freeze
  COHORT_SETTING_FIELDS = %w[review_response_time review_offer].freeze
  FEATURE_KEYS = (FeatureSwitches::KEYS + [ SchoolSetting::LEARNER_WORK_EXPORT_WINDOW_KEY ]).freeze

  class Current < ActiveSupport::CurrentAttributes
    # actor: the signed-in User, or nil for system work. actor_label names
    # system work (a rake task or job). buffer collects rows inside batch,
    # and buffer_transaction is the transaction that will flush them.
    # redeeming is set only around a verified invitation acceptance.
    attribute :actor, :actor_label, :request_id, :buffer, :buffer_transaction, :redeeming
  end

  module_function

  def record!(school_id:, action:, subject_type:, subject_id: nil, changeset: {}, details: {})
    return if school_id.nil? || !ledger_available?
    raise ArgumentError, "Unknown school audit action: #{action}" unless SchoolAuditEvent::ACTIONS.include?(action)

    row = build_row(school_id, action, subject_type, subject_id, changeset, details)
    write([ row ])
    row
  end

  # Buffers rows recorded at this block's transaction level and writes them
  # with one INSERT before that transaction commits. The block always runs in
  # its own transaction (a savepoint when nested), so a swallowed
  # ActiveRecord::Rollback can never commit a change without its rows. A
  # failed flush rolls the whole block back.
  def batch
    return yield if Current.buffer

    ApplicationRecord.transaction(requires_new: true) do
      transaction = SchoolAuditEvent.connection.current_transaction
      rows, result = Current.set(buffer: [], buffer_transaction: transaction) do
        [ Current.buffer, yield ]
      end
      SchoolAuditEvent.insert_all!(rows) if rows.any?
      result
    end
  end

  def write(rows)
    buffer = Current.buffer
    if buffer && SchoolAuditEvent.connection.current_transaction.equal?(Current.buffer_transaction)
      buffer.concat(rows)
    elsif rows.any?
      SchoolAuditEvent.insert_all!(rows)
    end
  end

  # A verified invitation acceptance: the invitee is the actor, and only a
  # pending -> active change inside this block counts as invite.redeemed.
  def redeeming(user)
    Current.set(actor: user, redeeming: true) { yield }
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
    return if rows.empty? || !ledger_available?

    write(rows.map do |action, changeset|
      build_row(membership.school_id, action, "SchoolMembership", membership.id, changeset, details)
    end)
  end

  def membership_destroyed(membership)
    action = membership.pending? ? "invite.revoked" : "membership.removed"
    record!(school_id: membership.school_id, action: action, subject_type: "SchoolMembership",
      subject_id: membership.id, changeset: { "state" => [ membership.state, nil ] },
      details: { "user_id" => membership.user_id, "deleted" => true })
  end

  def membership_state_action(from, to)
    if from == "pending" && to == "active"
      Current.redeeming ? "invite.redeemed" : "membership.state_changed"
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

  # Successful invitation delivery. The legacy CSG path calls this from
  # SendUserInviteEmailJob in the transaction that marks the invite sent.
  # School-bound delivery (W2-INV) should call it from its own delivery step
  # with the pending membership's school, after the provider accepts it.
  def invite_dispatched(school_id:, user_id:, resend:, membership_id: nil)
    record!(school_id: school_id, action: resend ? "invite.resent" : "invite.sent",
      subject_type: membership_id ? "SchoolMembership" : "User", subject_id: membership_id || user_id,
      details: { "user_id" => user_id })
  end

  # A legacy CSG account that predates the membership backfill has no
  # membership row to change, so its verified first sign-in is recorded here,
  # mirroring invite.sent for the same account.
  def legacy_invite_redeemed(user)
    return if SchoolContext.enabled? || !ledger_available?
    return if user.school_memberships.exists?(school_id: School::CSG_ID)

    school_id = existing_csg_id
    return unless school_id

    Current.set(actor: user) do
      record!(school_id: school_id, action: "invite.redeemed", subject_type: "User", subject_id: user.id,
        details: { "user_id" => user.id })
    end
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

  # Lazy default creation (SchoolSetting.current) is not an admin change, so
  # only updates are recorded. The reserved row 1 belongs to CSG even before
  # the stamp sets its school_id; it is filed under CSG once school 1 exists.
  def setting_updated(setting)
    rows = []
    features = feature_changes(setting.saved_change_to_features&.map { |map| map.to_h.except(*AttendanceSettings::SCHOOL_KEYS) })
    if (rollout = features.delete("features.cohort_emails"))
      before, after = rollout.map { |value| value == true }
      if before != after
        rows << [ after ? "cohort_email.enabled" : "cohort_email.disabled", { "features.cohort_emails" => [ before, after ] } ]
      end
    end
    rows << [ "feature_switches.updated", features ] if features.any?
    changeset = changed_fields(setting, SETTING_FIELDS).merge(
      attendance_changes(setting.saved_change_to_features, AttendanceSettings::SCHOOL_KEYS))
    if (reply_to = changeset.delete("cohort_email_reply_to"))
      rows << [ "cohort_email.reply_to_updated", { "cohort_email_reply_to" => reply_to } ]
    end
    rows << [ "school.settings_updated", changeset ] if changeset.any?
    return if rows.empty? || !ledger_available?

    school_id = setting[:school_id] || (existing_csg_id if setting.id == 1)
    return unless school_id

    write(rows.map { |action, changes| build_row(school_id, action, "SchoolSetting", setting.id, changes, {}) })
  end

  # Runs after create and update, so overrides set when a cohort is created
  # are recorded too. A legacy cohort without school_id belongs to CSG while
  # the flag is off.
  def cohort_updated(cohort)
    rows = []
    if cohort.saved_change_to_settings?
      before, after = cohort.saved_change_to_settings
      features = feature_changes([ (before || {})["features"], (after || {})["features"] ])
      rows << [ "feature_switches.cohort_updated", features ] if features.any?
    end
    changeset = changed_fields(cohort, COHORT_SETTING_FIELDS).merge(
      attendance_changes(cohort.saved_change_to_settings, AttendanceSettings::COHORT_KEYS))
    changeset.merge!(CourseSales.changes(cohort))
    rows << [ "cohort.settings_updated", changeset ] if changeset.any?
    return if rows.empty? || !ledger_available?

    school_id = cohort[:school_id] || (existing_csg_id unless SchoolContext.enabled?)
    return unless school_id

    write(rows.map { |action, changes| build_row(school_id, action, "Cohort", cohort.id, changes, {}) })
  end

  def content_block_study_helper_setting_saved(block)
    return unless block.saved_change_to_study_helper_setting?

    before, after = block.saved_change_to_study_helper_setting
    from = normalize_study_helper_setting(before)
    to = normalize_study_helper_setting(after)
    return if from == to || !ledger_available?

    record_content_block!(block, "study_helper.block_setting_changed", { "study_helper_setting" => [ from, to ] })
  end

  def content_block_study_helper_final_project_saved(block)
    return unless block.saved_change_to_study_helper_final_project?

    from, to = block.saved_change_to_study_helper_final_project.map { |value| value == true }
    return if from == to || !ledger_available?

    record_content_block!(block, "study_helper.final_project_marked", { "study_helper_final_project" => [ from, to ] })
  end

  def content_block_course_review_work_saved(block)
    return unless block.saved_change_to_course_review_work?

    from, to = block.saved_change_to_course_review_work.map { |value| value == true }
    return if from == to || !ledger_available?

    record_content_block!(block, "course_review.work_marked", { "course_review_work" => [ from, to ] })
  end

  def record_content_block!(block, action, changeset)
    school_id = block[:school_id] || (block.lesson&.school_id if block.lesson_id) || (existing_csg_id unless SchoolContext.enabled?)
    return unless school_id

    curriculum_id = block[:curriculum_id] || (block.lesson&.curriculum_id if block.lesson_id) || (block.lesson&.curriculum_module&.curriculum_id if block.lesson_id)
    details = { "lesson_id" => block.lesson_id, "curriculum_id" => curriculum_id }.compact
    record!(
      school_id: school_id,
      action: action,
      subject_type: "ContentBlock",
      subject_id: block.id,
      changeset: changeset,
      details: details
    )
  end

  def normalize_study_helper_setting(value)
    return "not_set" if value.nil?
    return ContentBlock.study_helper_settings.key(value) || "not_set" if value.is_a?(Integer)

    value.to_s
  end

  def attendance_changes(change, keys)
    before, after = change || []
    keys.each_with_object({}) do |key, changed|
      previous = before.to_h[key]
      current = after.to_h[key]
      changed[key] = [ previous, current ] unless previous == current
    end
  end

  # CSG's id once school 1 exists (legacy rows that predate their stamp).
  def existing_csg_id
    School::CSG_ID if School.exists?(id: School::CSG_ID)
  end

  def changed_fields(record, fields)
    fields.each_with_object({}) do |field, changes|
      next unless record.saved_change_to_attribute?(field)

      before, after = record.saved_change_to_attribute(field)
      changes[field] = REDACTED_FIELDS.include?(field) ? [ before && REDACTED, after && REDACTED ] : [ before, after ]
    end
  end

  # Feature switch maps are diffed by key, as "features.<key>". Only known
  # switch keys are named, and only boolean or integer values are kept; any
  # other change is recorded as "features.other" without its keys or values.
  def feature_changes(change)
    before, after = change || []
    before = before.is_a?(Hash) ? before : {}
    after = after.is_a?(Hash) ? after : {}
    # eql? keeps 7 and 7.0 distinct; readers accept only integers.
    changed = (before.keys | after.keys).reject { |key| before.key?(key) == after.key?(key) && before[key].eql?(after[key]) }
    changes = (changed & FEATURE_KEYS).sort.to_h do |key|
      [ "features.#{key}", [ feature_value(before, key), feature_value(after, key) ] ]
    end
    changes["features.other"] = [ REDACTED, REDACTED ] if (changed - FEATURE_KEYS).any?
    changes
  end

  def feature_value(map, key)
    return unless map.key?(key)

    value = map[key]
    [ true, false, nil ].include?(value) || value.is_a?(Integer) ? value : REDACTED
  end

  # Head code tolerates the pre-migration schema (deploy and newest-first
  # rollback windows). Once the table exists, every write failure raises.
  def ledger_available?
    return true if SchoolAuditEvent.table_exists?

    # The schema cache keeps a miss; recheck so a process that saw the old
    # schema starts writing as soon as the migration commits.
    SchoolAuditEvent.connection.schema_cache.clear_data_source_cache!(SchoolAuditEvent.table_name)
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
