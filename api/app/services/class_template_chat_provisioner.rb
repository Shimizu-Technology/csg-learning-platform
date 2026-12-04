require "digest"

# Provisions configured Class chat conversations idempotently for a cohort
# created from a class template or copied with class templates enabled.
# Uses transaction-scoped row locks and the (workspace_id, name) unique index
# so retries, replays and concurrent calls remain pooler-safe without duplicates.
class ClassTemplateChatProvisioner
  VISIBILITIES = {
    "cohort" => "cohort",
    "staff" => "staff_only",
    "staff_only" => "staff_only"
  }.freeze

  VISIBILITY_LABELS = {
    "cohort" => "learners and staff",
    "staff_only" => "staff only"
  }.freeze

  Extraction = Data.define(:definitions, :issues) do
    def needs_review?
      issues.any?
    end
  end

  Result = Data.define(:workspace, :channels, :created_channels, :existing_channels, :issues) do
    def needs_review?
      issues.any?
    end
  end

  def self.definitions_from_cohort(source_cohort)
    return Extraction.new(definitions: [], issues: []) unless source_cohort

    snapshot_chat = source_cohort.class_setup_snapshot&.dig("applied_defaults", "chat")
    has_snapshot_chat = snapshot_chat.is_a?(Array)
    workspace = Workspace.find_by(cohort_id: source_cohort.id, school_id: source_cohort.school_id)

    unless workspace
      definitions = has_snapshot_chat ? snapshot_chat.map.with_index { |row, index| snapshot_definition(row, index) } : []
      return Extraction.new(definitions: definitions, issues: [])
    end

    all_channels = workspace.channels.where(school_id: source_cohort.school_id).ordered.to_a
    channels_by_lower = all_channels.group_by { |channel| channel.name.downcase }
    definitions = []
    issues = []

    unless has_snapshot_chat
      extract_from_workspace_only(channels_by_lower, definitions:, issues:)
      return Extraction.new(definitions: definitions, issues: issues)
    end

    extract_reconciling_snapshot(channels_by_lower, snapshot_chat, definitions:, issues:)
    Extraction.new(definitions: definitions, issues: issues)
  end

  def self.review_issues(cohort:, workspace: :lookup, definitions: :from_snapshot, channels: :lookup)
    return [] unless cohort
    return [] if AppReviewIsolation.cohort?(cohort)

    resolved_workspace = workspace == :lookup ? Workspace.find_by(school_id: cohort.school_id, cohort_id: cohort.id) : workspace
    new(cohort: cohort, definitions: definitions, context: nil).review_issues(workspace: resolved_workspace, channels: channels)
  end

  def self.extract_from_workspace_only(channels_by_lower, definitions:, issues:)
    channels_by_lower.each do |lower, group|
      active_group = group.select(&:active?)
      next if active_group.empty?

      if active_group.size > 1
        issues << build_issue(
          code: "source_name_conflict",
          key: "chat:source_conflict:#{name_key(lower)}",
          label: active_group.first.name,
          reason: "Source cohort has multiple active conversations matching \"#{active_group.first.name}\" ignoring capitalization; review before copying."
        )
        next
      end

      channel = active_group.first
      definitions << reusable_definition(key: name_key(lower), label: channel.name,
        visibility: channel.visibility, description: channel.description)
    end
  end
  private_class_method :extract_from_workspace_only

  def self.extract_reconciling_snapshot(channels_by_lower, snapshot_rows, definitions:, issues:)
    snapshot_groups = []
    snapshot_by_lower = {}
    snapshot_rows.each_with_index do |raw_row, index|
      row = raw_row.is_a?(Hash) ? raw_row.stringify_keys : {}
      name = (row["label"] || row["name"]).to_s.strip
      if name.blank?
        key = snapshot_key(name, index)
        issues << build_issue(
          code: "missing_name",
          key: "chat:missing:#{key}",
          label: "Conversation #{index + 1}",
          reason: "Conversation name is missing in setup defaults."
        )
        next
      end

      lower = name.downcase
      unless snapshot_by_lower.key?(lower)
        snapshot_by_lower[lower] = []
        snapshot_groups << lower
      end
      snapshot_by_lower[lower] << [ row, index ]
    end

    snapshot_groups.each do |lower|
      rows = snapshot_by_lower.fetch(lower)
      first_row, first_index = rows.first
      snap_label = (first_row["label"] || first_row["name"]).to_s.strip
      key = snapshot_key(snap_label, first_index)
      raw_visibilities = rows.map { |row, _| VISIBILITIES[row["visibility"].to_s.strip] }

      if raw_visibilities.any?(&:nil?) || raw_visibilities.uniq.size != 1
        issues << build_issue(
          code: "source_visibility_conflict",
          key: "chat:source_conflict:#{name_key(lower)}",
          label: snap_label,
          reason: "Source conversation \"#{snap_label}\" has ambiguous visibility in setup defaults; review before copying."
        )
        next
      end

      snap_visibility = raw_visibilities.first
      live_group = channels_by_lower[lower]
      effective_visibility = narrower_visibility(snap_visibility, live_group)

      record_snapshot_drift_issues(
        live_group: live_group,
        snap_label: snap_label,
        snap_visibility: snap_visibility,
        key: key,
        conflict_key: name_key(lower),
        issues: issues
      )

      rows.each do |row, row_index|
        definitions << snapshot_definition(row, row_index, visibility: effective_visibility)
      end
    end

    record_live_only_channel_issues(channels_by_lower, snapshot_by_lower, issues: issues)
  end
  private_class_method :extract_reconciling_snapshot

  def self.record_snapshot_drift_issues(live_group:, snap_label:, snap_visibility:, key:, conflict_key:, issues:)
    if live_group.nil?
      issues << build_issue(
        code: "source_channel_missing",
        key: "chat:source_missing:#{key}",
        label: snap_label,
        reason: "Source conversation \"#{snap_label}\" from setup defaults no longer exists under that name; copied from template defaults for review."
      )
      return
    end

    if live_group.size > 1
      issues << build_issue(
        code: "source_name_conflict",
        key: "chat:source_conflict:#{conflict_key}",
        label: snap_label,
        reason: "Source cohort has multiple conversations matching \"#{snap_label}\" ignoring capitalization; review before copying."
      )
      return
    end

    channel = live_group.first
    if channel.archived?
      issues << build_issue(
        code: "source_channel_archived",
        key: "chat:source_archived:#{key}",
        label: snap_label,
        reason: "Source conversation \"#{snap_label}\" was archived after setup; review whether the copied cohort should keep it."
      )
    end

    if channel.visibility != snap_visibility
      issues << build_issue(
        code: "source_visibility_conflict",
        key: "chat:source_conflict:#{conflict_key}",
        label: snap_label,
        reason: "Source conversation \"#{snap_label}\" is currently #{VISIBILITY_LABELS.fetch(channel.visibility)} but setup defaults had #{VISIBILITY_LABELS.fetch(snap_visibility)}; review before copying."
      )
    end

    if channel.name != snap_label
      issues << build_issue(
        code: "source_name_changed",
        key: "chat:source_name:#{key}",
        label: snap_label,
        reason: "Source conversation \"#{snap_label}\" was renamed to \"#{channel.name}\" after setup; copied with the template name for review."
      )
    end
  end
  private_class_method :record_snapshot_drift_issues

  def self.record_live_only_channel_issues(channels_by_lower, snapshot_by_lower, issues:)
    channels_by_lower.each do |lower, live_group|
      next if snapshot_by_lower.key?(lower)

      channel = live_group.first
      group_key = name_key(lower)
      if live_group.size > 1
        issues << build_issue(
          code: "source_name_conflict",
          key: "chat:source_conflict:#{group_key}",
          label: channel.name,
          reason: "Source cohort has multiple live-only conversations matching \"#{channel.name}\" ignoring capitalization; none were copied."
        )
      else
        issues << build_issue(
          code: "source_channel_added",
          key: "chat:source_added:#{group_key}",
          label: channel.name,
          reason: "Source conversation \"#{channel.name}\" is not in setup defaults and was not copied."
        )
      end
    end
  end
  private_class_method :record_live_only_channel_issues

  def self.narrower_visibility(snap_visibility, live_group)
    return "staff_only" if snap_visibility == "staff_only"
    return "staff_only" if live_group&.any?(&:staff_only?)

    "cohort"
  end
  private_class_method :narrower_visibility

  def self.snapshot_key(label, index)
    "#{name_key(label.downcase)}-#{index + 1}"
  end
  private_class_method :snapshot_key

  def self.snapshot_definition(raw_row, index, visibility: nil)
    row = raw_row.is_a?(Hash) ? raw_row.stringify_keys : {}
    label = (row["label"] || row["name"]).to_s.strip
    description = row["description"] if row["description"].is_a?(String)
    reusable_definition(key: snapshot_key(label, index), label: label,
      visibility: visibility || VISIBILITIES[row["visibility"].to_s.strip], description: description)
  end
  private_class_method :snapshot_definition

  def self.reusable_definition(key:, label:, visibility:, description:)
    {
      "key" => key,
      "label" => ClassTemplateDefaults.strip_links(label),
      "visibility" => visibility == "staff_only" ? "staff" : visibility,
      "description" => ClassTemplateDefaults.strip_links(description)
    }.compact
  end
  private_class_method :reusable_definition

  def self.name_key(normalized_name)
    slug = ClassTemplateDefaults.strip_links(normalized_name)&.parameterize&.first(24).presence || "channel"
    digest = Digest::SHA256.hexdigest(normalized_name).first(12)
    "#{slug}-#{digest}"
  end
  private_class_method :name_key

  def self.build_issue(code:, key:, label:, reason:)
    {
      "code" => code, "key" => key,
      "label" => ClassTemplateDefaults.strip_links(label) || "Class chat",
      "reason" => ClassTemplateDefaults.strip_links(reason)
    }
  end

  def initialize(cohort:, definitions: :from_snapshot, context: SchoolContext.current)
    @cohort = cohort
    @context = context
    if definitions.is_a?(Extraction)
      @raw_definitions = definitions.definitions
      @preflight_issues = definitions.issues.dup
    else
      @raw_definitions = definitions == :from_snapshot ? cohort.class_setup_snapshot&.dig("applied_defaults", "chat") : definitions
      @preflight_issues = []
    end
  end

  def call
    verify_access!
    return empty_result if AppReviewIsolation.cohort?(@cohort)

    ApplicationRecord.transaction do
      workspace = Workspace.find_or_create_for_cohort!(@cohort, context: @context, default_channels: false)
      workspace.lock!("FOR NO KEY UPDATE")
      provision_workspace!(workspace)
    end
  end

  def review_issues(workspace:, channels: :lookup)
    issues = @preflight_issues.dup
    entries = parse_definitions(issues)
    loaded_channels = if workspace.nil?
      nil
    elsif channels == :lookup
      workspace.channels.where(school_id: @cohort.school_id).ordered.to_a
    else
      Array(channels)
    end

    if entries.any?
      if workspace.nil? || loaded_channels.empty?
        issues << build_issue(
          code: "not_provisioned",
          key: "chat:not_provisioned",
          label: "Class chat conversations",
          reason: "Class chat conversations have not been provisioned for this draft yet."
        )
      else
        existing_by_lower = loaded_channels.group_by { |channel| channel.name.downcase }
        entries.each do |entry|
          matches = existing_by_lower[entry[:normalized_name]] || []
          if matches.empty?
            issues << build_issue(
              code: "missing_channel",
              key: "chat:missing:#{entry[:key]}",
              label: entry[:name],
              reason: "Configured conversation \"#{entry[:name]}\" has not been created in Class chat yet."
            )
          else
            reconcile_group(matches, entry, channels: [], existing_channels: [], issues: issues)
          end
        end
      end
    end

    append_self_paced_peer_space_issue(issues, workspace: workspace, entries: entries, channels: loaded_channels)
    issues
  end

  private

  def provision_workspace!(workspace)
    issues = @preflight_issues.dup
    entries = parse_definitions(issues)
    if entries.empty?
      append_self_paced_peer_space_issue(
        issues,
        workspace: workspace,
        entries: entries,
        channels: :lookup
      )
      return Result.new(workspace: workspace, channels: [], created_channels: [], existing_channels: [], issues: issues)
    end

    channels = []
    created_channels = []
    existing_channels = []
    existing_channels_list = workspace.channels.ordered.to_a
    existing_by_lower = existing_channels_list.group_by { |channel| channel.name.downcase }
    next_position = (existing_channels_list.map(&:position).max || -1) + 1

    entries.each do |entry|
      matches = existing_by_lower[entry[:normalized_name]] || []
      if matches.any?
        reconcile_group(matches, entry, channels:, existing_channels:, issues:)
        next
      end

      channel, conflict_matches = create_channel(workspace, entry, next_position)
      if channel
        next_position += 1
        (existing_by_lower[channel.name.downcase] ||= []) << channel
        created_channels << channel
        channels << channel
      elsif conflict_matches.any?
        max_conflict_position = conflict_matches.map(&:position).max
        next_position = [ next_position, max_conflict_position + 1 ].max if max_conflict_position
        existing_by_lower[entry[:normalized_name]] = conflict_matches
        reconcile_group(conflict_matches, entry, channels:, existing_channels:, issues:)
      end
    end

    append_self_paced_peer_space_issue(
      issues,
      workspace: workspace,
      entries: entries,
      channels: existing_by_lower.values.flatten
    )

    Result.new(
      workspace: workspace,
      channels: channels,
      created_channels: created_channels,
      existing_channels: existing_channels,
      issues: issues
    )
  end

  def verify_access!
    unless @cohort&.school_id.present?
      raise SchoolContext::Denied.new("Class templates are unavailable for the selected school", code: "class_templates_unavailable")
    end

    if @context && (@context.school_id != @cohort.school_id || !@context.admin?)
      raise SchoolContext::Denied
    end

    unless FeatureSwitches.for_school_id(@cohort.school_id)["class_templates"]
      raise SchoolContext::Denied.new("Class templates are unavailable for the selected school", code: "class_templates_unavailable")
    end
  end

  def empty_result
    Result.new(workspace: nil, channels: [], created_channels: [], existing_channels: [], issues: [])
  end

  def parse_definitions(issues)
    unless @raw_definitions.is_a?(Array) && @raw_definitions.any?
      if @preflight_issues.empty?
        issues << build_issue(
          code: "missing_defaults",
          key: "chat:missing",
          label: "Class chat conversations",
          reason: "No Class chat conversations are configured on this template."
        )
      end
      return []
    end

    parsed = []
    @raw_definitions.each_with_index do |raw_row, index|
      row = raw_row.is_a?(Hash) ? raw_row.stringify_keys : {}
      key = row["key"].to_s.strip.presence || "chat-#{index + 1}"
      name = (row["label"] || row["name"]).to_s.strip
      visibility = VISIBILITIES[row["visibility"].to_s.strip]
      description = row["description"].is_a?(String) ? row["description"].strip.presence : nil

      if name.blank?
        issues << build_issue(
          code: "missing_name",
          key: "chat:missing:#{key}",
          label: "Conversation #{index + 1}",
          reason: "Conversation name is missing in template defaults."
        )
        next
      end

      if visibility.nil?
        issues << build_issue(
          code: "invalid_visibility",
          key: "chat:invalid:#{key}",
          label: name,
          reason: "Conversation \"#{name}\" has an unsupported visibility setting."
        )
        next
      end

      parsed << {
        key: key,
        name: name,
        normalized_name: name.downcase,
        visibility: visibility,
        description: description
      }
    end

    resolve_duplicate_names(parsed, issues)
  end

  def resolve_duplicate_names(parsed, issues)
    groups = parsed.group_by { |entry| entry[:normalized_name] }
    kept = []
    seen = {}

    parsed.each do |entry|
      normalized = entry[:normalized_name]
      group = groups.fetch(normalized)

      if group.size > 1 && group.map { |item| item[:visibility] }.uniq.size > 1
        next if seen[normalized]

        seen[normalized] = true
        issues << build_issue(
          code: "duplicate_name_visibility_conflict",
          key: "chat:conflict:#{entry[:key]}",
          label: entry[:name],
          reason: "Multiple conversations are configured as \"#{entry[:name]}\" with conflicting visibility settings."
        )
        next
      end

      if seen[normalized]
        issues << build_issue(
          code: "duplicate_name",
          key: "chat:duplicate:#{entry[:key]}",
          label: entry[:name],
          reason: "Duplicate conversation name \"#{entry[:name]}\" in template defaults; review and remove the extra entry."
        )
        next
      end

      seen[normalized] = true
      kept << entry
    end

    kept
  end

  def create_channel(workspace, entry, position)
    channel = Channel.transaction(requires_new: true) do
      workspace.channels.create!(
        school_id: workspace.school_id,
        cohort_id: @cohort.id,
        name: entry[:name],
        description: entry[:description],
        visibility: entry[:visibility],
        status: :active,
        position: position
      )
    end
    [ channel, [] ]
  rescue ActiveRecord::RecordNotUnique
    existing = workspace.channels.where("LOWER(name) = ?", entry[:normalized_name]).ordered.to_a
    raise if existing.empty?

    [ nil, existing ]
  rescue ActiveRecord::RecordInvalid => error
    raise unless error.record.errors.of_kind?(:name, :taken)

    existing = workspace.channels.where("LOWER(name) = ?", entry[:normalized_name]).ordered.to_a
    raise if existing.empty?

    [ nil, existing ]
  end

  def reconcile_group(matches, entry, channels:, existing_channels:, issues:)
    if matches.size > 1
      has_visibility_mismatch = matches.any? { |channel| channel.visibility != entry[:visibility] }
      code = has_visibility_mismatch ? "visibility_conflict" : "name_case_conflict"
      details = matches.map do |channel|
        state = channel.archived? ? "archived" : VISIBILITY_LABELS.fetch(channel.visibility)
        "\"#{channel.name}\" (#{state})"
      end.join(", ")
      issues << build_issue(
        code: code,
        key: "chat:conflict:#{entry[:key]}",
        label: entry[:name],
        reason: "Multiple conversations match \"#{entry[:name]}\" ignoring capitalization (#{details}); review and resolve the conflict."
      )
      return
    end

    reconcile_existing(matches.first, entry, channels:, existing_channels:, issues:)
  end

  def reconcile_existing(existing, entry, channels:, existing_channels:, issues:)
    if existing.archived?
      issues << build_issue(
        code: "archived_conflict",
        key: "chat:conflict:#{entry[:key]}",
        label: entry[:name],
        reason: "A conversation named \"#{existing.name}\" already exists and is archived."
      )
    elsif existing.visibility != entry[:visibility]
      issues << build_issue(
        code: "visibility_conflict",
        key: "chat:conflict:#{entry[:key]}",
        label: entry[:name],
        reason: "A conversation named \"#{existing.name}\" already exists as #{VISIBILITY_LABELS.fetch(existing.visibility)} instead of #{VISIBILITY_LABELS.fetch(entry[:visibility])}."
      )
    elsif existing.name != entry[:name]
      issues << build_issue(
        code: "name_case_conflict",
        key: "chat:conflict:#{entry[:key]}",
        label: entry[:name],
        reason: "A conversation named \"#{existing.name}\" already exists with different capitalization."
      )
    else
      existing_channels << existing
      channels << existing
    end
  end

  def append_self_paced_peer_space_issue(issues, workspace:, entries:, channels: :lookup)
    return unless @cohort&.self_paced?

    has_learner_channel = if channels != :lookup
      Array(channels).any? { |channel| channel.active? && channel.cohort? }
    elsif workspace
      workspace.channels.where(school_id: @cohort.school_id).active.cohort.exists?
    else
      false
    end
    has_learner_default = entries.any? { |entry| entry[:visibility] == "cohort" }
    return unless has_learner_channel || has_learner_default

    school_features = FeatureSwitches.for_school_id(@cohort.school_id)
    features = FeatureSwitches.for(cohort: @cohort, school: school_features)
    return unless features["class_channels"] == true
    return if Channel.self_paced_peer_space_enabled?(@cohort, school: school_features)

    issues << build_issue(
      code: "self_paced_peer_space_disabled",
      key: "chat:self_paced_peer_space",
      label: "Course community (self-paced)",
      reason: "Learners can't see Class chat until peer space is turned on for this self-paced cohort."
    )
  end

  def build_issue(code:, key:, label:, reason:)
    self.class.build_issue(code:, key:, label:, reason:)
  end
end
