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
    snapshot_rows = snapshot_chat.is_a?(Array) && snapshot_chat.any? ? snapshot_chat : nil
    workspace = source_cohort.workspace

    unless workspace
      return Extraction.new(definitions: snapshot_rows ? snapshot_rows.deep_dup : [], issues: [])
    end

    all_channels = workspace.channels.ordered.to_a
    channels_by_lower = all_channels.group_by { |channel| channel.name.downcase }
    definitions = []
    issues = []

    if snapshot_rows.nil?
      extract_from_workspace_only(channels_by_lower, definitions:, issues:)
      return Extraction.new(definitions: definitions, issues: issues)
    end

    extract_reconciling_snapshot(channels_by_lower, snapshot_rows, definitions:, issues:)
    Extraction.new(definitions: definitions, issues: issues)
  end

  def self.review_issues(cohort:, workspace: :lookup, definitions: :from_snapshot)
    return [] unless cohort
    return [] if AppReviewIsolation.cohort?(cohort)

    resolved_workspace = workspace == :lookup ? Workspace.find_by(school_id: cohort.school_id, cohort_id: cohort.id) : workspace
    new(cohort: cohort, definitions: definitions, context: nil).review_issues(workspace: resolved_workspace)
  end

  def self.extract_from_workspace_only(channels_by_lower, definitions:, issues:)
    index = 0
    channels_by_lower.each_value do |group|
      active_group = group.select(&:active?)
      next if active_group.empty?

      if active_group.size > 1
        issues << build_issue(
          code: "source_name_conflict",
          key: "chat:source_conflict:#{channel_key(active_group.first, nil, index)}",
          label: active_group.first.name,
          reason: "Source cohort has multiple active conversations matching \"#{active_group.first.name}\" ignoring capitalization; review before copying."
        )
        next
      end

      index += 1
      definitions << channel_to_definition(active_group.first, key: channel_key(active_group.first, nil, index))
    end
  end
  private_class_method :extract_from_workspace_only

  def self.extract_reconciling_snapshot(channels_by_lower, snapshot_rows, definitions:, issues:)
    snapshot_by_lower = {}
    snapshot_rows.each do |raw_row|
      row = raw_row.is_a?(Hash) ? raw_row.stringify_keys : {}
      name = (row["label"] || row["name"]).to_s.strip
      next if name.blank?

      (snapshot_by_lower[name.downcase] ||= []) << row
    end

    missing_staff_snapshot = snapshot_by_lower.any? do |lower, rows|
      !channels_by_lower.key?(lower) && rows.any? { |row| VISIBILITIES[row["visibility"].to_s.strip] == "staff_only" }
    end

    matched_lowers = Set.new
    index = 0

    channels_by_lower.each do |lower, group|
      snap_group = snapshot_by_lower[lower]
      matched_lowers << lower if snap_group

      if group.size > 1
        issues << build_issue(
          code: "source_name_conflict",
          key: "chat:source_conflict:#{channel_key(group.first, snap_group&.first, index + 1)}",
          label: group.first.name,
          reason: "Source cohort has multiple conversations matching \"#{group.first.name}\" ignoring capitalization; review before copying."
        )
        next
      end

      channel = group.first
      if channel.archived?
        if snap_group
          issues << build_issue(
            code: "source_channel_archived",
            key: "chat:source_archived:#{channel_key(channel, snap_group.first, index + 1)}",
            label: channel.name,
            reason: "Source conversation \"#{channel.name}\" was archived after setup and was not copied."
          )
        end
        next
      end

      index += 1
      key = channel_key(channel, snap_group&.first, index)
      current_vis = channel.staff_only? ? "staff" : "cohort"

      if snap_group.nil?
        issues << build_issue(
          code: "source_channel_added",
          key: "chat:source_added:#{key}",
          label: channel.name,
          reason: "Source conversation \"#{channel.name}\" was added or renamed after setup; review before copying."
        )
        # Never risk copying a renamed staff-only channel as learner-visible.
        definitions << channel_to_definition(channel, key: key) unless channel.cohort? && missing_staff_snapshot
        next
      end

      snap_visibilities = snap_group.map { |row| VISIBILITIES[row["visibility"].to_s.strip] }.compact.uniq
      if snap_visibilities.size != 1
        issues << build_issue(
          code: "source_visibility_conflict",
          key: "chat:source_conflict:#{key}",
          label: channel.name,
          reason: "Source conversation \"#{channel.name}\" has ambiguous visibility in setup defaults; review before copying."
        )
        next
      end

      snap_visibility = snap_visibilities.first
      if snap_visibility != channel.visibility
        issues << build_issue(
          code: "source_visibility_conflict",
          key: "chat:source_conflict:#{key}",
          label: channel.name,
          reason: "Source conversation \"#{channel.name}\" is currently #{VISIBILITY_LABELS.fetch(channel.visibility)} but setup defaults had #{VISIBILITY_LABELS.fetch(snap_visibility)}; review before copying."
        )
        # Never widen visibility: keep a narrowed staff-only channel as staff-only,
        # and omit a widened learner-visible channel until staff reviews.
        definitions << channel_to_definition(channel, key: key) if current_vis == "staff"
        next
      end

      snap_label = (snap_group.first["label"] || snap_group.first["name"]).to_s.strip
      if snap_label != channel.name
        issues << build_issue(
          code: "source_name_changed",
          key: "chat:source_name:#{key}",
          label: channel.name,
          reason: "Source conversation \"#{snap_label}\" was renamed to \"#{channel.name}\" after setup; review the updated name."
        )
      end

      definitions << channel_to_definition(channel, key: key)
    end

    snapshot_by_lower.each do |lower, rows|
      next if matched_lowers.include?(lower)

      row = rows.first
      label = (row["label"] || row["name"]).to_s.strip
      key = row["key"].to_s.strip.presence || label.parameterize.presence || "channel"
      issues << build_issue(
        code: "source_channel_missing",
        key: "chat:source_missing:#{key}",
        label: label,
        reason: "Source conversation \"#{label}\" from setup defaults no longer exists under that name and was not copied."
      )
    end
  end
  private_class_method :extract_reconciling_snapshot

  def self.channel_key(channel, snap_row, fallback_index)
    snap_key = snap_row&.dig("key").to_s.strip.presence
    snap_key || channel.name.to_s.parameterize.presence || "channel-#{fallback_index}"
  end
  private_class_method :channel_key

  def self.channel_to_definition(channel, key:)
    {
      "key" => key,
      "label" => channel.name,
      "visibility" => channel.staff_only? ? "staff" : "cohort",
      "description" => channel.description
    }.compact
  end
  private_class_method :channel_to_definition

  def self.build_issue(code:, key:, label:, reason:)
    { "code" => code, "key" => key, "label" => label, "reason" => reason }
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

      issues = @preflight_issues.dup
      entries = parse_definitions(issues)
      if entries.empty?
        append_self_paced_peer_space_issue(issues, workspace: workspace, entries: entries)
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

      append_self_paced_peer_space_issue(issues, workspace: workspace, entries: entries)

      Result.new(
        workspace: workspace,
        channels: channels,
        created_channels: created_channels,
        existing_channels: existing_channels,
        issues: issues
      )
    end
  end

  def review_issues(workspace:)
    issues = @preflight_issues.dup
    entries = parse_definitions(issues)

    if entries.any?
      if workspace.nil?
        issues << build_issue(
          code: "not_provisioned",
          key: "chat:not_provisioned",
          label: "Class chat conversations",
          reason: "Class chat conversations have not been provisioned for this draft yet."
        )
      else
        existing_by_lower = workspace.channels.where(school_id: @cohort.school_id).ordered.to_a
          .group_by { |channel| channel.name.downcase }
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

    append_self_paced_peer_space_issue(issues, workspace: workspace, entries: entries)
    issues
  end

  private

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

  def append_self_paced_peer_space_issue(issues, workspace:, entries:)
    return unless @cohort&.self_paced?

    has_learner_channel = workspace ? workspace.channels.where(school_id: @cohort.school_id).active.cohort.exists? : false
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
