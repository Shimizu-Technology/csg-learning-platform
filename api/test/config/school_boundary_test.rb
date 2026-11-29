require "test_helper"
require "prism"
require "set"
require "yaml"

class SchoolBoundaryTest < ActiveSupport::TestCase
  SCOPES = %w[cohort_gated platform_global public webhook legacy_unscoped].freeze
  SCHOOL_PATHS = %w[cohort enrollment curriculum workspace user].freeze
  MANIFEST_PATH = Rails.root.join("config/school_boundary_manifest.yml")
  RELATION_METHODS = %i[all includes preload eager_load joins left_joins left_outer_joins lock where not order reorder select distinct].freeze
  CALLBACK_METHODS = %i[before_action prepend_before_action].freeze
  RACK_KEYS = {
    "/cable" => "action_cable/connection#connect",
    "/api/v1/webhooks/github" => "github_webhook_endpoint#call"
  }.freeze


  # Legacy actions from Wave 0-A before the fix pass. A new legacy
  # classification must document what makes school ownership ambiguous.
  BASELINE_LEGACY_ACTIONS = %w[
    activity_events#index
    announcements#create
    announcements#destroy
    announcements#index
    announcements#show
    announcements#update
    authoring_clones#create
    channels#index
    cohort_instructor_assignments#create
    cohort_instructor_assignments#destroy
    cohort_instructor_assignments#index
    cohort_instructor_assignments#lesson_editing
    cohort_module_submission_windows#update
    cohorts#accessible
    cohorts#announcements
    cohorts#class_resources
    cohorts#create
    cohorts#destroy
    cohorts#index
    cohorts#module_access
    cohorts#setup_readiness
    cohorts#update
    cohorts#verify_offering_price
    community_policies#accept
    community_policies#show
    content_blocks#generic_video_presign
    content_blocks#index
    content_blocks#show
    content_blocks#video_stream
    content_reports#create
    content_reports#index
    content_reports#show
    content_reports#update
    course_packages#create
    course_packages#preview
    curricula#create
    curricula#destroy
    curricula#index
    curricula#show
    curricula#update
    curriculum_files#complete
    curriculum_files#create
    curriculum_files#create_doc
    curriculum_files#create_link
    curriculum_files#destroy
    curriculum_files#update
    curriculum_resources#complete
    curriculum_resources#create
    curriculum_resources#destroy
    dashboard#show
    data_deletion_requests#index
    data_deletion_requests#show
    data_deletion_requests#update
    enrollment_restarts#create
    enrollments#bulk
    enrollments#create
    enrollments#destroy
    enrollments#index
    enrollments#show
    enrollments#update
    exercise_check_policies#show
    feature_settings#changes
    feature_settings#show
    feature_settings#update
    feedback_snippets#create
    feedback_snippets#destroy
    feedback_snippets#index
    feedback_snippets#update
    feedback_snippets#use
    github_app_installations#callback
    github_app_installations#create
    github_app_installations#index
    github_app_installations#prepare
    grading_queue#index
    home_base/digests#show
    learning_objectives#destroy
    learning_objectives#index
    learning_objectives#update
    lesson_block_editors#show
    lessons#archive
    lessons#create
    lessons#create_exercise
    lessons#destroy
    lessons#duplicate
    lessons#index
    lessons#move
    lessons#restore
    lessons#show
    lessons#update
    modules#create
    modules#destroy
    modules#index
    modules#reorder
    modules#show
    modules#update
    record_summaries#detail
    record_summaries#related
    record_summaries#show
    record_summaries#usage
    resources#index
    rubrics#destroy
    rubrics#index
    rubrics#update
    safety_user_blocks#index
    school_identities#show
    search#index
    sessions#create
    staff_private_meeting_configs#create
    staff_private_meetings#index
    staff_private_meetings#update
    student_recordings#index
    submission_audits#index
    submission_audits#update
    submission_batches#create
    submission_batches#show
    submissions#index
    support_queue#show
    team_members#show
    uploads#abandon
    uploads#multipart_abort
    uploads#multipart_complete
    uploads#multipart_initiate
    uploads#multipart_part_url
    user_blocks#create
    users#create
    users#destroy
    users#index
    users#resend_invite
    users#show
    users#unarchive
    users#update
    workspace_memberships#create
    workspace_memberships#destroy
    workspaces#create
    workspaces#index
    workspaces#update
  ].map { |key| "api/v1/#{key}" }.to_set.freeze

  test "every routed endpoint has a valid boundary entry" do
    parsed = YAML.parse_file(MANIFEST_PATH)
    assert_kind_of Psych::Nodes::Mapping, parsed.root
    keys = parsed.root.children.each_slice(2).map { |key, _| key.value }
    duplicates = keys.tally.select { |_, count| count > 1 }.keys
    assert_empty duplicates, "Duplicate school boundary entries: #{duplicates.sort.join(', ')}"

    assert_inventory_matches "school boundary entries", route_signatures.keys, manifest.keys
    manifest.each do |key, entry|
      assert_kind_of Hash, entry, "Invalid school boundary entry for #{key}"
      assert_includes SCOPES, entry["scope"], "Unknown scope for #{key}"
      assert_includes SCHOOL_PATHS, entry["school_path"], "Unknown school path for #{key}"
      assert_present_string entry["policy"], "Missing policy for #{key}"
      assert_kind_of Array, entry["routes"], "Missing routes for #{key}"
      assert_inventory_matches "routes for #{key}", route_signatures.fetch(key), entry["routes"]
      assert_kind_of Array, entry["reviewed_lookups"], "Missing reviewed lookups for #{key}"
      if entry["scope"] == "legacy_unscoped" && !BASELINE_LEGACY_ACTIONS.include?(key)
        assert_present_string entry["reason"], "Missing legacy reason for #{key}"
      end
    end
  end

  test "request-derived model lookups match the reviewed inventory" do
    lookups = controller_lookups
    manifest.each do |key, entry|
      assert_inventory_matches "reviewed lookups for #{key}",
        lookups.fetch(key, []), entry.fetch("reviewed_lookups")
    end
  end

  private

  def assert_present_string(value, message)
    assert value.is_a?(String) && value.strip.present?, message
  end

  def assert_inventory_matches(label, actual, recorded)
    actual_counts = actual.tally
    recorded_counts = recorded.tally
    missing = actual_counts.filter_map { |item, count| item if count > recorded_counts.fetch(item, 0) }
    stale = recorded_counts.filter_map { |item, count| item if count > actual_counts.fetch(item, 0) }
    assert missing.empty? && stale.empty?, [
      ("Missing #{label}: #{missing.join(', ')}" unless missing.empty?),
      ("Stale #{label}: #{stale.join(', ')}" unless stale.empty?)
    ].compact.join("\n")
  end

  def manifest
    @manifest ||= YAML.safe_load_file(MANIFEST_PATH)
  end

  def routes
    @routes ||= Rails.application.routes.routes.reject(&:internal)
  end

  def route_signatures
    routes.group_by do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      next "#{controller}##{action}" if controller && action

      path = route.path.spec.to_s
      RACK_KEYS.fetch(path.delete_suffix("(.:format)")) { "rack:#{route.verb} #{path}" }
    end.transform_values do |entries|
      entries.map { |route| "#{route.verb.presence || 'ANY'} #{route.path.spec}" }.sort
    end
  end

  def controller_lookups
    controller_routes = routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      [ controller, action ] if controller && action
    end.uniq.group_by(&:first)

    controller_routes.each_with_object({}) do |(controller, pairs), inventory|
      path = Rails.root.join("app/controllers/#{controller}_controller.rb")
      next unless path.file?

      syntax = Prism.parse_file(path.to_s)
      assert syntax.success?, "Could not parse #{path.relative_path_from(Rails.root)}"
      klass = syntax.value.breadth_first_search { |node| node.is_a?(Prism::ClassNode) }
      statements = klass.body&.body || []
      definitions = statements.grep(Prism::DefNode)
      calls = statements.grep(Prism::CallNode)
      calls.select { |call| %i[private protected public].include?(call.name) }.each do |call|
        definitions.concat(arguments(call).grep(Prism::DefNode))
      end
      methods = definitions.reject(&:receiver).index_by(&:name)
      callbacks = calls.select { |call| CALLBACK_METHODS.include?(call.name) }

      pairs.each do |_, action|
        roots = [ methods[action.to_sym], *callback_roots(callbacks, methods, action) ].compact
        inventory["#{controller}##{action}"] = reachable_nodes(methods, roots).flat_map do |node|
          call_nodes(node).select { |call| request_model_lookup?(call) }.map do |call|
            "#{node.name}: #{call.slice}"
          end
        end.sort
      end
    end
  end

  def callback_roots(callbacks, methods, action)
    callbacks.flat_map do |callback|
      args = arguments(callback)
      options = args.grep(Prism::KeywordHashNode).flat_map(&:elements)
      filters = options.filter_map do |option|
        next unless option.is_a?(Prism::AssocNode) && option.key.is_a?(Prism::SymbolNode)
        next unless %w[only except].include?(option.key.unescaped)

        value = option.value
        names = value.is_a?(Prism::ArrayNode) ? value.elements : [ value ]
        next unless names.all? { |name| name.is_a?(Prism::SymbolNode) || name.is_a?(Prism::StringNode) }

        [ option.key.unescaped, names.map(&:unescaped) ]
      end.to_h
      next [] if filters.key?("only") && !filters["only"].include?(action)
      next [] if filters.fetch("except", []).include?(action)

      methods.values_at(*args.grep(Prism::SymbolNode).map { |symbol| symbol.unescaped.to_sym }).compact +
        [ callback ]
    end
  end

  def reachable_nodes(methods, roots)
    visited = Set.new
    pending = roots.dup
    until pending.empty?
      node = pending.pop
      next unless visited.add?(node)

      call_nodes(node).each do |call|
        next unless local_call?(call)

        helper = methods[call.name]
        pending << helper if helper
      end
    end
    visited
  end

  def call_nodes(node)
    nodes = node.compact_child_nodes
    calls = []
    until nodes.empty?
      child = nodes.pop
      calls << child if child.is_a?(Prism::CallNode)
      nodes.concat(child.compact_child_nodes)
    end
    calls
  end

  def arguments(call)
    call.arguments&.arguments || []
  end

  def local_call?(call)
    call.receiver.nil? || call.receiver.is_a?(Prism::SelfNode)
  end

  def request_model_lookup?(call)
    values = case call.name
    when :find, :find_by, :find_by!
      arguments(call)
    when :where
      arguments(call).select { |arg| arg.is_a?(Prism::KeywordHashNode) || arg.is_a?(Prism::HashNode) }.flat_map(&:elements).filter_map do |element|
        next unless element.is_a?(Prism::AssocNode)
        next unless element.key.is_a?(Prism::SymbolNode) || element.key.is_a?(Prism::StringNode)

        element.value if element.key.unescaped == "id"
      end
    else
      return false
    end

    receiver = call.receiver
    while receiver.is_a?(Prism::CallNode) && RELATION_METHODS.include?(receiver.name)
      receiver = receiver.receiver
    end
    return false unless receiver.is_a?(Prism::ConstantReadNode) || receiver.is_a?(Prism::ConstantPathNode)

    values.any? { |value| request_derived?(value) }
  end

  def request_derived?(value)
    ([ value ] + call_nodes(value)).grep(Prism::CallNode).any? do |call|
      source = call.receiver
      next false unless source.is_a?(Prism::CallNode) && local_call?(source)

      if source.name == :params
        %i[[] require dig fetch].include?(call.name)
      else
        call.name == :[] && source.name.to_s.end_with?("_params")
      end
    end
  end
end
