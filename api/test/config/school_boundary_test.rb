require "test_helper"
require "prism"
require "set"
require "yaml"

class SchoolBoundaryTest < ActiveSupport::TestCase
  SCOPES = %w[school_scoped cohort_gated platform_global public webhook legacy_unscoped].freeze
  SCHOOL_PATHS = %w[membership cohort enrollment curriculum workspace user].freeze
  MANIFEST_PATH = Rails.root.join("config/school_boundary_manifest.yml")
  BASELINE_LEGACY_ACTIONS = YAML.safe_load_file(
    Rails.root.join("config/school_boundary_legacy_baseline.yml"), freeze: true
  ).to_set.freeze
  CALLBACK_METHODS = %i[before_action prepend_before_action append_before_action around_action].freeze
  PARAMETER_NODES = [
    Prism::RequiredParameterNode, Prism::OptionalParameterNode, Prism::RestParameterNode,
    Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode,
    Prism::KeywordRestParameterNode, Prism::BlockParameterNode
  ].freeze
  LOCAL_WRITE_NODES = [
    Prism::LocalVariableWriteNode, Prism::LocalVariableOrWriteNode,
    Prism::LocalVariableAndWriteNode, Prism::LocalVariableOperatorWriteNode, Prism::MultiWriteNode
  ].freeze
  RACK_KEYS = {
    "/cable" => "action_cable/connection#connect",
    "/api/v1/webhooks/github" => "github_webhook_endpoint#call",
    "/api/v1/webhooks/resend" => "resend_mail_webhook_endpoint#call"
  }.freeze

  require_relative "../integration/school_observer_test"

  test "observer reads have request coverage and only use GET" do
    reads = manifest.select { |_action, entry| entry["observer"] == "read" }
    assert_inventory_matches "observer request coverage", SchoolObserverTest::READ_ACTIONS, reads.keys
    reads.each do |action, entry|
      assert entry.fetch("routes").all? { |route| route.start_with?("GET ") }, "#{action} exposes a non-GET observer route"
    end
  end

  test "only acknowledgement routes bypass the observer acknowledgement gate" do
    exemptions = manifest.select { |_action, entry| entry["observer"] == "acknowledgement" }
    assert_equal({
      "api/v1/observer_acknowledgements#accept" => [ "POST /api/v1/observer_acknowledgement/accept(.:format)" ],
      "api/v1/observer_acknowledgements#show" => [ "GET /api/v1/observer_acknowledgement(.:format)" ]
    }, exemptions.transform_values { |entry| entry.fetch("routes") })
  end

  test "every routed endpoint has a valid boundary entry" do
    parsed = YAML.parse_file(MANIFEST_PATH)
    assert_kind_of Psych::Nodes::Mapping, parsed.root
    keys = parsed.root.children.each_slice(2).map { |key, _| key.value }
    duplicates = keys.tally.select { |_, count| count > 1 }.keys
    assert_empty duplicates, "Duplicate school boundary entries: #{duplicates.sort.join(', ')}"

    assert_inventory_matches "school boundary entries", route_signatures.keys, manifest.keys
    manifest.each do |key, entry|
      assert_kind_of Hash, entry, "Invalid school boundary entry for #{key}"
      assert_includes %w[read deny own_account acknowledgement], entry["observer"], "Missing observer policy for #{key}"
      assert_includes SCOPES, entry["scope"], "Unknown scope for #{key}"
      assert_includes SCHOOL_PATHS, entry["school_path"], "Unknown school path for #{key}"
      assert_present_string entry["policy"], "Missing policy for #{key}"
      assert_kind_of Array, entry["routes"], "Missing routes for #{key}"
      assert_inventory_matches "routes for #{key}", route_signatures.fetch(key), entry["routes"]
      assert_kind_of Array, entry["reviewed_lookups"], "Missing reviewed lookups for #{key}"
      if entry["scope"] == "school_scoped" || entry["activation_denied"]
        tests = entry.fetch("tests", [])
        assert_kind_of Array, tests, "Invalid school boundary coverage for #{key}"
        assert tests.any?, "Missing school boundary coverage for #{key}"
        tests.each { |test| assert Rails.root.join(test).file?, "Missing school boundary test #{test} for #{key}" }
      end
      if entry["scope"] == "legacy_unscoped" && !BASELINE_LEGACY_ACTIONS.include?(key)
        assert_present_string entry["reason"], "Missing legacy reason for #{key}"
      end
    end
  end

  test "request-derived model lookups match the reviewed inventory" do
    lookups = controller_lookups
    manifest.each do |key, entry|
      reviewed = entry.fetch("reviewed_lookups").flat_map do |lookup|
        assert_kind_of Hash, lookup, "Invalid reviewed lookup for #{key}"
        assert_present_string lookup["guard"], "Missing guard note for #{key}: #{lookup['lookup']}"
        occurrences = lookup.fetch("occurrences", 1)
        assert occurrences.is_a?(Integer) && occurrences.positive?, "Invalid lookup count for #{key}: #{lookup['lookup']}"
        [ lookup.fetch("lookup") ] * occurrences
      end
      assert_inventory_matches "reviewed lookups for #{key}",
        lookups.fetch(key, []), reviewed
    end
  end

  test "routed controller access declarations agree with the manifest" do
    controller_routes.each do |path, pairs|
      controller = "#{path}_controller".camelize.constantize
      next unless controller < ApplicationController

      access = controller.school_access
      assert_includes %i[unmigrated account required optional], access, "#{path}: unknown school_access value #{access.inspect}"

      pairs.each do |_, action|
        key = "#{path}##{action}"
        entry = manifest.fetch(key)
        instance = controller.new
        instance.instance_variable_set(:@_action_name, action)
        account_only = instance.send(:account_only_action?)
        assert_includes [ true, false ], account_only, "#{key}: account_only_action? must return a boolean for the routed action"

        if entry["activation_denied"]
          assert_equal :required, access, "#{key}: activation_denied is for actions that require a school context and still refuse activated requests"
          refute account_only, "#{key}: remove activation_denied from account-only actions"
          assert_equal "legacy_unscoped", entry["scope"], "#{key}: classify activation-denied compatibility paths as legacy_unscoped"
          assert_present_string entry["reason"], "#{key}: explain why activated requests are denied"
        elsif account_only || access == :account
          assert_equal "platform_global", entry["scope"], "#{key}: classify account-only actions as platform_global or require a school context"
        elsif %i[required optional].include?(access)
          assert_equal "school_scoped", entry["scope"], "#{key}: classify required or optional school access as school_scoped, or document an activation_denied compatibility path"
        else
          refute_equal "school_scoped", entry["scope"], "#{key}: declare required or optional school_access before classifying this action as school_scoped"
        end
      end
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
    @manifest ||= YAML.safe_load_file(MANIFEST_PATH, aliases: true, freeze: true)
  end

  def routes
    @routes ||= Rails.application.routes.routes.reject(&:internal)
  end

  def route_signatures
    @route_signatures ||= routes.group_by do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      next "#{controller}##{action}" if controller && action

      path = route.path.spec.to_s
      RACK_KEYS.fetch(path.delete_suffix("(.:format)")) { "rack:#{route.verb} #{path}" }
    end.transform_values do |entries|
      entries.map { |route| "#{route.verb.presence || 'ANY'} #{route.path.spec}" }.sort
    end
  end

  def controller_routes
    @controller_routes ||= routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      [ controller, action ] if controller && action
    end.uniq.group_by(&:first)
  end

  def controller_lookups
    controller_routes.each_with_object({}) do |(controller, pairs), inventory|
      path = Rails.root.join("app/controllers/#{controller}_controller.rb")
      next unless path.file?

      statements = scan_statements(path)
      calls = statements.grep(Prism::CallNode)
      definitions = statements.flat_map do |statement|
        next [ statement ] if statement.is_a?(Prism::DefNode)
        next [] unless statement.is_a?(Prism::CallNode) && %i[private protected public].include?(statement.name)

        arguments(statement).grep(Prism::DefNode)
      end
      methods = definitions.reject(&:receiver).index_by(&:name)
      callbacks = calls.select { |call| CALLBACK_METHODS.include?(call.name) }

      pairs.each do |_, action|
        roots = [ methods[action.to_sym], *callback_roots(callbacks, methods, action) ].compact
        inventory["#{controller}##{action}"] = reachable_nodes(methods, roots).flat_map do |node|
          locals = request_locals(node)
          context_locals = propagate_locals(node, Set.new) { |value, names| context_relation?(value, names) }
          call_nodes(node).filter_map do |call|
            "#{node.name}: #{call.slice}" if request_model_lookup?(call, locals, context_locals)
          end
        end.sort
      end
    end
  end

  def scan_statements(path, kind = Prism::ClassNode)
    @scan_statements ||= {}
    @scan_statements[path] ||= begin
      syntax = Prism.parse_file(path.to_s)
      assert syntax.success?, "Could not parse #{path.relative_path_from(Rails.root)}"
      container = syntax.value.breadth_first_search { |node| node.is_a?(kind) }
      statements = container.body&.body || []
      calls = statements.grep(Prism::CallNode)
      inherited = if container.is_a?(Prism::ClassNode) && container.superclass&.slice == "ApplicationController"
        scan_statements(Rails.root.join("app/controllers/application_controller.rb"))
      else
        []
      end
      concerns = calls.select { |call| local_call?(call) && call.name == :include }.flat_map do |call|
        arguments(call).filter_map do |argument|
          next unless constant?(argument)

          concern = Rails.root.join("app/controllers/concerns/#{argument.slice.underscore}.rb")
          scan_statements(concern, Prism::ModuleNode) if concern.file?
        end.flatten
      end
      included = calls.select { |call| call.name == :included && call.block.is_a?(Prism::BlockNode) }
        .flat_map { |call| call.block.body&.body || [] }
      inherited + concerns + statements + included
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

      conditions = options.flat_map do |option|
        next [] unless option.is_a?(Prism::AssocNode) && option.key.is_a?(Prism::SymbolNode)
        next [] unless %w[if unless].include?(option.key.unescaped)

        symbol_nodes(option.value)
      end
      names = (args.grep(Prism::SymbolNode) + conditions).map { |symbol| symbol.unescaped.to_sym }
      methods.values_at(*names).compact + [ callback ]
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

  def descendants(node)
    nodes = node.compact_child_nodes
    result = []
    until nodes.empty?
      child = nodes.pop
      result << child
      nodes.concat(child.compact_child_nodes)
    end
    result
  end

  def call_nodes(node)
    descendants(node).grep(Prism::CallNode)
  end

  def symbol_nodes(node)
    elements = node.is_a?(Prism::ArrayNode) ? node.elements : [ node ]
    elements.grep(Prism::SymbolNode)
  end

  def arguments(call)
    call.arguments&.arguments || []
  end

  def local_call?(call)
    call.receiver.nil? || call.receiver.is_a?(Prism::SelfNode)
  end

  def request_model_lookup?(call, locals, context_locals)
    values = case call.name
    when :find, :find_by, :find_by!
      arguments(call)
    when :where
      arguments(call).select { |arg| arg.is_a?(Prism::KeywordHashNode) || arg.is_a?(Prism::HashNode) }.flat_map(&:elements).filter_map do |element|
        next unless element.is_a?(Prism::AssocNode)
        next unless element.key.is_a?(Prism::SymbolNode) || element.key.is_a?(Prism::StringNode)

        element.value if element.key.unescaped.match?(/\A(?:id|.+_id)\z/)
      end
    else
      return false
    end

    receiver = call.receiver
    receiver = receiver.receiver while receiver.is_a?(Prism::CallNode)
    (constant?(receiver) || context_relation?(call.receiver, context_locals)) &&
      values.any? { |value| request_derived?(value, locals) }
  end

  def context_relation?(node, locals)
    while node.is_a?(Prism::CallNode)
      return true if %i[current_school_context memberships school_memberships].include?(node.name)
      return true if node.name == :current && node.receiver&.slice == "SchoolContext"

      node = node.receiver
    end
    node.is_a?(Prism::LocalVariableReadNode) && locals.include?(node.name)
  end

  def constant?(node)
    node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)
  end

  def request_locals(node)
    locals = Set.new
    if node.is_a?(Prism::DefNode) && node.parameters
      descendants(node.parameters).each do |parameter|
        next unless PARAMETER_NODES.include?(parameter.class)

        locals.add(parameter.name)
      end
    end

    propagate_locals(node, locals) { |value, names| request_derived?(value, names) }
  end

  def propagate_locals(node, locals)
    writes = descendants(node).select { |child| LOCAL_WRITE_NODES.include?(child.class) }
    loop do
      size = locals.size
      writes.each do |write|
        next unless yield(write.value, locals)

        if write.is_a?(Prism::MultiWriteNode)
          targets = write.compact_child_nodes.reject { |child| child.equal?(write.value) }
          locals.merge(targets.flat_map { |target| [ target, *descendants(target) ] }.grep(Prism::LocalVariableTargetNode).map(&:name))
        else
          locals.add(write.name)
        end
      end
      return locals if locals.size == size
    end
  end

  def request_derived?(value, locals)
    ([ value ] + descendants(value)).any? do |node|
      case node
      when Prism::CallNode
        local_call?(node) && (node.name == :params || node.name.to_s.end_with?("_params"))
      when Prism::LocalVariableReadNode
        locals.include?(node.name)
      end
    end
  end
end
