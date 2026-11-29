require "test_helper"
require "prism"
require "set"
require "yaml"

class SchoolBoundaryTest < ActiveSupport::TestCase
  SCOPES = %w[school_scoped platform_global public webhook legacy_unscoped].freeze
  MANIFEST_PATH = Rails.root.join("config/school_boundary_manifest.yml")
  RACK_KEYS = {
    "/cable" => "action_cable/connection#connect",
    "/api/v1/webhooks/github" => "github_webhook_endpoint#call"
  }.freeze

  # These loaders fetch by primary key before applying record-level checks.
  # Keep the exception specific to the loader and its actions. A new action
  # using one of these loaders still needs review.
  CHECKED_LOADERS = {
    "api/v1/direct_conversations" => [ :set_conversation, "DirectConversation", %w[mark_read show] ],
    "api/v1/lesson_assignments" => [ :set_lesson_assignment, "LessonAssignment", %w[destroy show update] ],
    "api/v1/messages" => [ :set_message, "Message", %w[destroy pin react unpin unreact update] ],
    "api/v1/module_assignments" => [ :set_module_assignment, "ModuleAssignment", %w[destroy show update] ]
  }.freeze

  test "every routed endpoint has a valid boundary entry" do
    parsed = YAML.parse_file(MANIFEST_PATH)
    assert_kind_of Psych::Nodes::Mapping, parsed.root
    pairs = parsed.root.children.each_slice(2)
    keys = pairs.map { |key, _| key.value }
    duplicates = keys.tally.select { |_, count| count > 1 }.keys
    assert_empty duplicates, "Duplicate school boundary entries: #{duplicates.sort.join(', ')}"

    missing = route_keys - manifest.keys
    stale = manifest.keys - route_keys
    assert missing.empty? && stale.empty?, [
      ("Missing school boundary entries: #{missing.join(', ')}" unless missing.empty?),
      ("Stale school boundary entries: #{stale.sort.join(', ')}" unless stale.empty?)
    ].compact.join("\n")

    manifest.each do |key, entry|
      assert_kind_of Hash, entry, "Invalid school boundary entry for #{key}"
      assert_includes SCOPES, entry["scope"], "Unknown scope for #{key}"
      assert entry["policy"].is_a?(String) && entry["policy"].strip.present?, "Missing policy for #{key}"
    end
  end

  test "bare request id lookups are recorded as legacy unless reviewed" do
    violations = controller_routes.flat_map do |controller, actions|
      path = Rails.root.join("app/controllers/#{controller}_controller.rb")
      next [] unless path.file?

      syntax = Prism.parse_file(path.to_s)
      assert syntax.success?, "Could not parse #{path.relative_path_from(Rails.root)}"
      klass = syntax.value.breadth_first_search { |node| node.is_a?(Prism::ClassNode) }
      statements = klass.body.body
      methods = statements.grep(Prism::DefNode).index_by(&:name)
      callbacks = statements.grep(Prism::CallNode).select { |node| node.name == :before_action }

      actions.filter_map do |action|
        key = "#{controller}##{action}"
        next if manifest.dig(key, "scope") == "legacy_unscoped"

        roots = [ action.to_sym ] + callback_methods(callbacks, action)
        lookups = reachable_methods(methods, roots).flat_map do |method|
          call_nodes(method).select do |call|
            bare_id_lookup?(call) && !checked_loader?(controller, action, method, call)
          end
        end
        next if lookups.empty?

        lines = lookups.map { |call| "#{path.relative_path_from(Rails.root)}:#{call.location.start_line} (#{call.slice})" }
        "#{key}: #{lines.join(', ')}"
      end
    end

    assert_empty violations, "Unclassified unscoped find(params[:id]) lookups:\n#{violations.join("\n")}"
  end

  private

  def manifest
    @manifest ||= YAML.safe_load_file(MANIFEST_PATH)
  end

  def routes
    @routes ||= Rails.application.routes.routes.reject(&:internal)
  end

  def controller_routes
    routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      [ controller, action ] if controller && action
    end.uniq.group_by(&:first).transform_values { |pairs| pairs.map(&:last).sort }.sort.to_h
  end

  def route_keys
    routes.map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      next "#{controller}##{action}" if controller && action

      path = route.path.spec.to_s.delete_suffix("(.:format)")
      RACK_KEYS.fetch(path) { "rack:#{route.verb} #{path}" }
    end.uniq.sort
  end

  def callback_methods(callbacks, action)
    callbacks.flat_map do |callback|
      args = callback.arguments&.arguments || []
      options = args.grep(Prism::KeywordHashNode).flat_map(&:elements)
      filters = options.filter_map do |option|
        next unless option.is_a?(Prism::AssocNode) && option.key.is_a?(Prism::SymbolNode)

        value = option.value
        symbols = value.is_a?(Prism::ArrayNode) ? value.elements : [ value ]
        [ option.key.unescaped, symbols.grep(Prism::SymbolNode).map(&:unescaped) ]
      end.to_h
      next [] if filters.key?("only") && !filters["only"].include?(action)
      next [] if filters.fetch("except", []).include?(action)

      args.grep(Prism::SymbolNode).map { |symbol| symbol.unescaped.to_sym }
    end
  end

  def reachable_methods(methods, roots)
    visited = Set.new
    pending = roots.dup
    until pending.empty?
      name = pending.pop
      next unless methods.key?(name) && visited.add?(name)

      call_nodes(methods.fetch(name)).each do |call|
        pending << call.name if call.receiver.nil? || call.receiver.is_a?(Prism::SelfNode)
      end
    end
    methods.values_at(*visited)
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

  def bare_id_lookup?(call)
    return false unless call.name == :find && (call.receiver.is_a?(Prism::ConstantReadNode) || call.receiver.is_a?(Prism::ConstantPathNode))

    lookup_key, *rest = call.arguments&.arguments || []
    return false unless rest.empty? && lookup_key.is_a?(Prism::CallNode) && lookup_key.name == :[]
    return false unless lookup_key.receiver.is_a?(Prism::CallNode) && lookup_key.receiver.name == :params && lookup_key.receiver.receiver.nil?

    id, *extra = lookup_key.arguments&.arguments || []
    extra.empty? && id.is_a?(Prism::SymbolNode) && id.unescaped == "id"
  end

  def checked_loader?(controller, action, method, call)
    expected_method, model, actions = CHECKED_LOADERS[controller]
    method.name == expected_method && call.receiver.slice == model && actions.include?(action)
  end
end
