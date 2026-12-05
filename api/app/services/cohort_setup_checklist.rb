# A read-time view of the current draft and the setup requirements pinned at creation.
class CohortSetupChecklist
  def self.available?(cohort, context:, school_features:)
    context&.owns?(cohort) && school_features["class_templates"] && cohort.class_setup_snapshot.present?
  end

  def initialize(cohort, context:, school_features:, school_setting:)
    @cohort = cohort
    @context = context
    @school_features = school_features
    @school_setting = school_setting
    @snapshot = cohort.class_setup_snapshot
    @needed = Array(@snapshot["setup_needed"])
  end

  def call
    {
      dates: dates,
      curriculum: curriculum,
      staff_confirmed: staff_confirmed?,
      chat_issues: chat_issues,
      sessions: sessions,
      meetings: meetings,
      invitations: invitations
    }.tap do |checklist|
      if @school_features[CohortEmails::Gate::SWITCH]
        checklist[:email] = CohortEmails::SetupChecklist.new(@cohort, context: @context, setting: @school_setting).call
      end
    end
  end

  # The standard cohort dates remain editable in cohort settings. These are
  # the additional template/phase dates that have no cohort column.
  def update_dates!(changes)
    editable = dates.select { |row| row[:editable] }.index_by { |row| row[:key] }
    unless changes.is_a?(Hash) && changes.present? && (changes.keys - editable.keys).empty?
      raise AuthoringCloneService::Invalid, "Choose dates from this cohort's setup"
    end

    snapshot = @snapshot.deep_dup
    changes.each do |key, value|
      date = ClassTemplateCohortSetup.parse_date(value, editable.fetch(key).fetch(:label))
      if key.start_with?("date:")
        snapshot.fetch("dates")[key] = date
      else
        _, phase, edge = key.split(":")
        snapshot.dig("applied_defaults", "phases").find { |row| row["key"] == phase }["#{edge}_date"] = date
      end
    end
    Array(snapshot.dig("applied_defaults", "phases")).each do |phase|
      start_date, end_date = phase.values_at("start_date", "end_date")
      if start_date && end_date && start_date.to_s > end_date.to_s
        raise AuthoringCloneService::Invalid, "#{phase.fetch('label')} must end on or after it starts"
      end
    end
    @cohort.update!(class_setup_snapshot: snapshot)
  end

  private

  def dates
    phases = Array(@snapshot.dig("applied_defaults", "phases")).index_by { |row| row["key"] }
    @needed.filter_map do |entry|
      key, label = entry.values_at("key", "label")
      date = case key
      when "end_date" then @cohort.end_date
      when /\Adate:/ then @snapshot.dig("dates", key)
      when /\Aphase:([^:]+):(start|end)\z/ then phases.dig(Regexp.last_match(1), "#{Regexp.last_match(2)}_date")
      else next
      end
      { key:, label:, date:, editable: key != "end_date" }
    end
  end

  def curriculum
    modules = @cohort.teaching_modules(context: @context).pluck(:id, :name).to_h
    assigned = @cohort.content_defaults.to_h.filter_map { |id, defaults| id if defaults["assigned"] }.to_set
    scheduled = @context.scope(@cohort.cohort_module_schedules).pluck(:module_id).map(&:to_s).to_set unless @cohort.self_paced?
    missing = @needed.filter_map do |entry|
      key = entry.fetch("key")
      next unless key.start_with?("module:")

      id = key.delete_prefix("module:")
      name = modules[id.to_i]
      next if assigned.include?(id) && (@cohort.self_paced? || scheduled.include?(id))

      { id: id.to_i, name: } if name
    end
    { ready: @cohort.curriculum.active? && @cohort.published_selected_content?(context: @context) && missing.empty?,
      missing: }
  end

  def staff_confirmed?
    eligible = ClassTemplateCohortSetup.eligible_staff(@context)
    assigned = @cohort.current_instructor_assignments(context: @context).select(:user_id)
    # Instructors must still be assigned. Admins confirmed at creation can
    # teach without an assignment. Newly assigned staff can fill open spots.
    confirmed = @snapshot.fetch("confirmed_staff", {})
    current = eligible.where(user_id: assigned).or(eligible.admin.where(id: confirmed.values)).ids.to_set
    return false if current.empty?

    required = Array(@snapshot.dig("applied_defaults", "roles")).select { |role| role["required"] }
    unfilled = required.count { |role| !current.include?(confirmed[role["key"]]) }
    (current - confirmed.values).size >= unfilled
  end

  def chat_issues
    workspace = @context.scope(Workspace).find_by(cohort_id: @cohort.id)
    channels = workspace ? @context.scope(workspace.channels).ordered.to_a : []
    issues = ClassTemplateChatProvisioner.review_issues(cohort: @cohort, workspace: workspace, channels: channels)
    # Copies of ordinary cohorts use their live channels, and a cohort with
    # no pinned defaults can be set up by creating those channels directly.
    return issues unless channels.any?(&:active?)

    issues.reject { |issue| issue["code"] == "missing_defaults" }
  end

  def sessions
    return {} if @cohort.self_paced? || !enabled?(:office_hours)

    @context.scope(@cohort.cohort_setup_session_drafts).group(:event_kind)
      .pluck(:event_kind, Arel.sql("COUNT(*) FILTER (WHERE activated_event_id IS NULL)")).to_h
  end

  def meetings
    return if @cohort.self_paced? || !enabled?(:private_meetings) || @snapshot["meetings"].blank?
    return unless PrivateMeetingScheduler.cohort_open_for_scheduling?(@cohort)

    @context.scope(PrivateMeetingConfig).exists?(cohort_id: @cohort.id) ? "ready" : "needed"
  end

  def invitations
    learners = @cohort.roster(context: @context).where.not(status: :dropped).reorder(nil).select(:user_id)
    counts = { invited: 0, accepted: 0, pending: 0, expired: 0, not_invited: 0, total: 0 }
    now = Time.current
    @context.memberships.student.where(user_id: learners).pluck(:state, :invitation_sent_at, :updated_at)
      .each do |state, sent_at, updated_at|
        counts[:total] += 1
        if state == "active"
          if sent_at
            counts[:invited] += 1
            counts[:accepted] += 1
          end
        elsif sent_at.nil? || sent_at < updated_at
          counts[:not_invited] += 1
        else
          counts[:invited] += 1
          counts[sent_at + User::INVITE_LINK_LIFETIME <= now ? :expired : :pending] += 1
        end
      end
    counts
  end

  def enabled?(key)
    FeatureSwitches.enabled?(key, cohort: @cohort, school: @school_features)
  end
end
