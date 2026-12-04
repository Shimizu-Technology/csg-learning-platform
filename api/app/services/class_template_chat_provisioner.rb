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

  Result = Data.define(:workspace, :channels, :created_channels, :existing_channels, :issues) do
    def needs_review?
      issues.any?
    end
  end

  def self.definitions_from_cohort(source_cohort)
    return [] unless source_cohort

    snapshot_chat = source_cohort.class_setup_snapshot&.dig("applied_defaults", "chat")
    return snapshot_chat if snapshot_chat.is_a?(Array) && snapshot_chat.any?

    workspace = source_cohort.workspace
    return [] unless workspace

    workspace.channels.active.ordered.each_with_index.map do |channel, index|
      {
        "key" => channel.name.to_s.parameterize.presence || "channel-#{index + 1}",
        "label" => channel.name,
        "visibility" => channel.staff_only? ? "staff" : "cohort",
        "description" => channel.description
      }.compact
    end
  end

  def initialize(cohort:, definitions: :from_snapshot, context: SchoolContext.current)
    @cohort = cohort
    @context = context
    @raw_definitions = definitions == :from_snapshot ? cohort.class_setup_snapshot&.dig("applied_defaults", "chat") : definitions
  end

  def call
    verify_access!
    return empty_result if AppReviewIsolation.cohort?(@cohort)

    ApplicationRecord.transaction do
      workspace = Workspace.find_or_create_for_cohort!(@cohort, context: @context, default_channels: false)
      workspace.lock!("FOR NO KEY UPDATE")

      issues = []
      entries = parse_definitions(issues)
      return Result.new(workspace: workspace, channels: [], created_channels: [], existing_channels: [], issues: issues) if entries.empty?

      channels = []
      created_channels = []
      existing_channels = []
      existing_channels_list = workspace.channels.to_a
      existing_by_name = existing_channels_list.index_by(&:name)
      existing_by_lower = existing_channels_list.index_by { |channel| channel.name.downcase }
      next_position = (existing_channels_list.map(&:position).max || -1) + 1

      entries.each do |entry|
        existing = existing_by_name[entry[:name]] || existing_by_lower[entry[:normalized_name]]
        if existing
          reconcile_existing(existing, entry, channels:, existing_channels:, issues:)
          next
        end

        channel, conflict_existing = create_channel(workspace, entry, next_position)
        if channel
          next_position += 1
          existing_by_name[channel.name] = channel
          existing_by_lower[channel.name.downcase] = channel
          created_channels << channel
          channels << channel
        elsif conflict_existing
          existing_by_name[conflict_existing.name] = conflict_existing
          existing_by_lower[conflict_existing.name.downcase] = conflict_existing
          reconcile_existing(conflict_existing, entry, channels:, existing_channels:, issues:)
        end
      end

      Result.new(
        workspace: workspace,
        channels: channels,
        created_channels: created_channels,
        existing_channels: existing_channels,
        issues: issues
      )
    end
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
      issues << build_issue(
        code: "missing_defaults",
        key: "chat:missing",
        label: "Class chat conversations",
        reason: "No Class chat conversations are configured on this template."
      )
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
    [ channel, nil ]
  rescue ActiveRecord::RecordNotUnique
    existing = workspace.channels.find_by(name: entry[:name])
    raise unless existing

    [ nil, existing ]
  rescue ActiveRecord::RecordInvalid => error
    raise unless error.record.errors.of_kind?(:name, :taken)

    existing = workspace.channels.find_by(name: entry[:name])
    raise unless existing

    [ nil, existing ]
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

  def build_issue(code:, key:, label:, reason:)
    { "code" => code, "key" => key, "label" => label, "reason" => reason }
  end
end
