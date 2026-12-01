# Seed the legacy CSG mirror before any ownership backfill references it.
class CsgMembershipBackfill
  class Refused < StandardError; end

  CONFIRMATION = "backfill-csg-memberships"
  AUDIT_LABEL = "task:schools:backfill_csg_memberships".freeze
  BATCH_SIZE = 100
  ADVISORY_LOCK_KEY = 1_983_147_601
  RECIPIENT_RECONCILIATION = "Accept or resolve pending staff invites. Clear stale student-role instructor assignments."

  def initialize(apply: false, confirm: nil, accept_recipient_changes: false, output: $stdout)
    @apply = apply
    @confirm = confirm
    @accept_recipient_changes = accept_recipient_changes
    @output = output
    @counts = Hash.new(0)
  end

  def run
    raise Refused, "APPLY requires CONFIRM=#{CONFIRMATION}" if @apply && @confirm != CONFIRMATION
    raise Refused, "ACTIVE_SCHOOL_SLUGS must be empty" if SchoolContext.enabled?
    raise Refused, "School 1 must have slug csg" unless School.csg&.slug == School::CSG_SLUG

    owner_issues = check_owners
    recipient_risks = preflight_recipients
    if @apply
      emit(event: "override", flag: "ACCEPT_RECIPIENT_CHANGES", recipient_risk_accounts: recipient_risks) if @accept_recipient_changes
      raise Refused, "Owner pre-check failed" if owner_issues
      refuse_recipient_changes! if recipient_risks.positive? && !@accept_recipient_changes
    end

    started_at = @run_marker = database_time
    emit(event: "start", mode: @apply ? "apply" : "dry_run", watermark: started_at.iso8601(6),
      release: ENV["RENDER_GIT_COMMIT"])
    User.uncached do
      User.where(id: ..User.maximum(:id)).in_batches(of: BATCH_SIZE) do |batch|
        results = @apply ? apply_batch(batch) : inspect_batch(batch)
        results.each { |result| report(result) }
      end
    end
    finished_at = database_time
    User.where(created_at: started_at..finished_at).or(User.where(updated_at: started_at..finished_at))
      .in_batches(of: BATCH_SIZE) do |batch|
        emit(event: "reconcile", user_ids: batch.order(:id).ids)
      end
    emit(event: "summary", counts: @counts, owner_precheck_passed: !owner_issues,
      recipient_risk_accounts: recipient_risks, window_end: finished_at.iso8601(6))
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked
    raise Refused, "Batch transaction interrupted. Keep the committed ledger and rerun."
  end

  private

  def check_owners
    emails = PlatformOwner.admin_emails
    owner_id = ENV["PLATFORM_OWNER_USER_ID"].presence
    if emails.empty? && owner_id.nil?
      emit(event: "owner_issue", reason: "configure OWNER_ADMIN_EMAILS or PLATFORM_OWNER_USER_ID")
      return true
    end

    owners = User.where("LOWER(TRIM(email)) IN (?)", emails).to_a
    missing = emails - owners.map { |owner| owner.email.strip.downcase }
    emit(event: "owner_issue", reason: "configured email has no account", count: missing.size) if missing.any?
    id_missing = false
    if owner_id
      owner = User.find_by(id: owner_id) if owner_id.match?(/\A[1-9][0-9]{0,18}\z/)
      if owner&.id.to_s == owner_id
        owners << owner
      else
        emit(event: "owner_issue", reason: "configured platform owner ID has no account")
        id_missing = true
      end
    end

    memberships = SchoolMembership.where(school_id: School::CSG_ID, user_id: owners.map(&:id)).index_by(&:user_id)
    account_issues = owners.uniq.flat_map do |owner|
      owner_issues(owner, memberships[owner.id]).map do |reason|
        emit(event: "owner_issue", user_id: owner.id, reason: reason)
        reason
      end
    end
    missing.any? || id_missing || account_issues.any?
  end

  def owner_issues(owner, membership)
    issues = []
    issues << "stored role must be admin" unless owner[:role] == "admin"
    issues << "owner account is archived" if owner.archived?
    issues << "owner invite is pending" if owner.invite_pending?
    issues << "CSG membership is not active" if membership && !membership.active?
    issues << "CSG membership role is not admin" if membership && !membership.admin?
    issues
  end

  def preflight_recipients
    count = 0
    User.where.not(id: SchoolMembership.select(:user_id)).where(archived_at: nil)
      .find_in_batches(batch_size: BATCH_SIZE) do |users|
        count += report_recipient_risks(users)
      end
    count
  end

  def report_recipient_risks(users)
    assigned_ids = CohortInstructorAssignment.where(user_id: users.map(&:id)).distinct.pluck(:user_id).to_set
    users.count do |user|
      next false if user.archived?

      reasons = []
      reasons << "pending staff invite" if user.invite_pending? && %w[admin instructor].include?(user[:role])
      if assigned_ids.include?(user.id) && (user[:role] == "student" || user.invite_pending?)
        reasons << "instructor assignment for a pending or student-role account"
      end
      emit(event: "recipient-risk", user_id: user.id, reasons: reasons) if reasons.any?
      reasons.any?
    end
  end

  def refuse_recipient_changes!
    raise Refused, "Flag-off recipient risks found. #{RECIPIENT_RECONCILIATION} " \
      "Use ACCEPT_RECIPIENT_CHANGES=1 only after approving the recipient changes."
  end

  def apply_batch(batch)
    User.transaction(requires_new: true) do
      connection = User.connection
      connection.execute("SET LOCAL lock_timeout = '2s'")
      connection.execute("SET LOCAL statement_timeout = '10s'")
      unless connection.select_value("SELECT pg_try_advisory_xact_lock(#{ADVISORY_LOCK_KEY})")
        raise Refused, "Another membership backfill batch is running. Rerun after it finishes."
      end

      # Match the legacy account writers: take user locks before reading or
      # acquiring membership locks and read state from the locked rows. Each
      # batch's ledger rows go out in one INSERT inside this transaction.
      SchoolAuditLedger.as_system(AUDIT_LABEL) do
        SchoolAuditLedger.batch { inspect_batch(batch.lock) }
      end
    end
  end

  def inspect_batch(batch)
    users = batch.reorder(:id).to_a
    memberships = SchoolMembership.where(user_id: users.map(&:id)).group_by(&:user_id)
    if @apply && !@accept_recipient_changes
      candidates = users.reject { |user| memberships.key?(user.id) }
      refuse_recipient_changes! if report_recipient_risks(candidates).positive?
    end
    users.map { |user| inspect_user(user, memberships.fetch(user.id, [])) }
  end

  def inspect_user(user, memberships)
    role = user[:role]
    state = LegacyCsgMembership.account_state(user)
    result = { user_id: user.id, role: role, state: state }
    existing = memberships.find { |membership| membership.school_id == School::CSG_ID }
    return compare(result, existing) if existing
    return result.merge(event: "skipped", reason: "other-school memberships only") if memberships.any?
    unless User.roles.key?(role)
      return result.merge(event: "skipped", reason: "unsupported stored role")
    end
    return result.merge(event: "planned") unless @apply

    inserted = SchoolMembership.insert(
      { school_id: School::CSG_ID, user_id: user.id, role: role, state: state,
        created_at: @run_marker, updated_at: @run_marker },
      unique_by: %i[school_id user_id], returning: %w[id created_at]
    ).first
    if inserted
      SchoolAuditLedger.record!(school_id: School::CSG_ID, action: "membership.added", subject_type: "SchoolMembership",
        subject_id: inserted.fetch("id"), changeset: { "role" => [ nil, role ], "state" => [ nil, state ] },
        details: { "user_id" => user.id })
      result.merge(event: "created", membership_id: inserted.fetch("id"),
        created_at: inserted.fetch("created_at").iso8601(6))
    else
      compare(result, SchoolMembership.find_by!(school_id: School::CSG_ID, user_id: user.id))
    end
  end

  def compare(result, existing)
    if existing.role == result[:role] && existing.state == result[:state]
      result.merge(event: "skipped", reason: "membership already matches")
    else
      result.merge(event: "conflict", existing_role: existing.role, existing_state: existing.state)
    end
  end

  def report(result)
    @counts[result.values_at(:event, :role, :state).join("/")] += 1
    emit(**result)
  end

  def database_time
    User.connection.select_value("SELECT clock_timestamp()").utc
  end

  def emit(**payload)
    @output.puts(JSON.generate(payload))
    @output.flush
  end
end
