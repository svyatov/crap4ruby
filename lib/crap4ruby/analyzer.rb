# frozen_string_literal: true

require "prism"

module Crap4Ruby
  # Finds explicit methods and literal define_method blocks without executing code.
  class Analyzer
    # Leaf Prism node types that carry no children and cannot affect complexity or discovery.
    LEAF_TYPES = %i[
      back_reference_read_node class_variable_read_node constant_read_node
      false_node float_node forwarding_arguments_node global_variable_read_node
      imaginary_node implicit_node instance_variable_read_node integer_node
      it_local_variable_read_node local_variable_read_node nil_node
      numbered_reference_read_node rational_node redo_node regular_expression_node
      retry_node self_node source_encoding_node source_file_node source_line_node
      string_node symbol_node true_node
    ].to_h { |type| [type, true] }.freeze

    # RuboCop 1.92.1 Metrics::Utils::IteratingBlock's method-name policy.
    ITERATING_METHODS = %i[
      all? any? chain chunk chunk_while collect collect_concat count cycle
      detect drop drop_while each each_cons each_entry each_slice
      each_with_index each_with_object entries filter filter_map find
      find_all find_index flat_map grep grep_v group_by inject lazy map
      max max_by min min_by minmax minmax_by none? one? partition reduce
      reject reverse_each select slice_after slice_before slice_when sort
      sort_by sum take take_while tally to_h uniq zip with_index with_object
      bsearch bsearch_index collect! combination d_permutation delete_if
      each_index keep_if map! permutation product reject! repeat
      repeated_combination select! sort! each_key each_pair each_value
      fetch fetch_values has_key? merge merge! transform_keys transform_keys!
      transform_values transform_values!
    ].to_h { |name| [name, true] }.freeze

    # Configures whether analysis collects body lines for coverage scoring.
    #
    # @param coverage [Boolean] collect body lines; false leaves MethodInfo#lines nil
    def initialize(coverage: true)
      @coverage = coverage
    end

    # Analyzes method bodies with Prism and the RuboCop 1.92.1 counting rules.
    #
    # @param source [String] Ruby source text
    # @param path [String] source label used in results and parse errors
    # @return [Array<MethodInfo>] methods in traversal order, including nested definitions
    # @raise [Error] if source cannot be parsed
    # @example Analyze a method without loading it
    #   Analyzer.new.call("def eligible?(age) = age >= 18", path: "person.rb")
    def call(source, path:)
      result = Prism.parse(source, version: "latest")
      unless result.success?
        error = result.errors.first
        raise Error, "#{path}:#{error.location.start_line}: #{error.message}"
      end
      discover(result.value, [], false, path)
    end

    private

    # Tracks lexical owners; skips owners that cannot be resolved statically.
    #
    # @param node [Prism::Node, nil] subtree to visit
    # @param scope [Array<String>] lexical namespace components
    # @param singleton [Boolean] whether definitions belong to a singleton class
    # @param path [String] source label
    # @param methods [Array<MethodInfo>] ordered output shared by the traversal
    # @return [Array<MethodInfo>] discovered method definitions
    def discover(node, scope, singleton, path, methods = [])
      return methods if !node || LEAF_TYPES.key?(node.type)

      case node
      when Prism::ClassNode, Prism::ModuleNode
        discover_class(node, scope, singleton, path, methods)
      when Prism::SingletonClassNode
        discover_singleton(node, scope, path, methods)
      when Prism::DefNode
        discover_method(node, scope, singleton, path, methods)
      when Prism::CallNode
        discover_call(node, scope, singleton, path, methods)
      else
        discover_children(node, scope, singleton, path, methods)
      end
      methods
    end

    def discover_singleton(node, scope, path, methods)
      owner = node.expression.is_a?(Prism::SelfNode) ? scope : qualify(node.expression, scope)
      discover(node.body, owner, true, path, methods) if owner
    end

    def discover_children(node, scope, singleton, path, methods)
      if node.is_a?(Prism::StatementsNode)
        node.body.each { |child| discover(child, scope, singleton, path, methods) }
      elsif node.is_a?(Prism::ProgramNode)
        discover(node.statements, scope, singleton, path, methods)
      else
        node.compact_child_nodes.each { |child| discover(child, scope, singleton, path, methods) }
      end
    end

    def discover_class(node, scope, singleton, path, methods)
      discover(node.superclass, scope, singleton, path, methods) if node.is_a?(Prism::ClassNode)
      owner = qualify(node.constant_path, scope, declaration: true)
      discover(node.body, owner, false, path, methods) if owner
    end

    def discover_call(node, scope, singleton, path, methods)
      name = defined_name(node)
      block = node.block
      if name && block.is_a?(Prism::BlockNode)
        discover_block(block, name, scope, singleton, path, node.location.start_line, methods)
      else
        node.compact_child_nodes.each { |child| discover(child, scope, singleton, path, methods) }
      end
    end

    def discover_block(block, name, scope, singleton, path, line, methods)
      raise EncodingError unless name.valid_encoding?

      name = name.encode(Encoding::UTF_8)
      if @coverage
        parameters = block.parameters
        header = parameters.is_a?(Prism::BlockParametersNode) ? parameters.location : block.opening_loc
        lines, note = body_lines(block.body, after: header.end_line, ending: block.location)
      end
      name = "self.#{name}" if singleton
      methods << MethodInfo.new(name, scope.empty? ? "Object" : scope.join("::"),
        1 + decisions(block.body), lines, path, line, note, singleton)
      discover(block.parameters, scope, singleton, path, methods)
      discover(block.body, scope, singleton, path, methods)
    rescue EncodingError
      raise Error, "#{path}:#{block.location.start_line}: define_method name must be representable in UTF-8"
    end

    def defined_name(node)
      return unless node.is_a?(Prism::CallNode) && node.name == :define_method && node.receiver.nil?
      return unless node.block.is_a?(Prism::BlockNode)

      arguments = node.arguments&.arguments
      return unless arguments && arguments.size == 1

      name = arguments.first
      name.unescaped if name.is_a?(Prism::SymbolNode) || name.is_a?(Prism::StringNode)
    end

    # Builds this method's entry and discovers nested definitions.
    #
    # @param node [Prism::DefNode] method definition
    # @param scope [Array<String>] lexical namespace components
    # @param singleton [Boolean] whether the enclosing scope is a singleton class
    # @param path [String] source label
    # @param methods [Array<MethodInfo>] ordered output shared by the traversal
    # @return [void]
    def discover_method(node, scope, singleton, path, methods)
      owner = method_owner(node, scope)
      return unless owner

      is_singleton = singleton || !node.receiver.nil?
      name = "#{"self." if is_singleton}#{node.name}"
      if @coverage
        header = node.equal_loc || node.rparen_loc || node.parameters&.location || node.name_loc
        lines, note = body_lines(node.body, after: header.end_line, ending: node.location)
      end
      complexity = 1 + decisions(node.body)
      methods << MethodInfo.new(name, owner.empty? ? "Object" : owner.join("::"), complexity, lines, path,
        node.location.start_line, note, is_singleton)
      discover(node.parameters, scope, singleton, path, methods)
      discover(node.body, scope, singleton, path, methods)
    end

    def method_owner(node, scope)
      node.receiver && !node.receiver.is_a?(Prism::SelfNode) ? qualify(node.receiver, scope) : scope
    end

    # Resolves constant syntax without looking up runtime constants.
    # Declarations append names; references can reuse a lexical ancestor.
    #
    # @param node [Prism::Node, nil] namespace expression
    # @param scope [Array<String>] lexical namespace components
    # @param declaration [Boolean] whether the expression declares a namespace
    # @return [Array<String>, nil] qualified components, or nil for dynamic expressions
    def qualify(node, scope, declaration: false)
      case node
      when Prism::ParenthesesNode
        qualify(node.body, scope)
      when Prism::ConstantReadNode
        name = node.name.to_s
        ancestor = scope.rindex(name) unless declaration
        ancestor ? scope.take(ancestor + 1) : scope + [name]
      when Prism::ConstantPathNode
        # @type var parent: Array[String]?
        parent = node.parent ? qualify(node.parent, scope) : []
        parent&.+([node.name.to_s])
      end
    end

    # Counts the entire body, with RuboCop's per-method safe-navigation discount.
    #
    # @param node [Prism::Node, nil] subtree to measure
    # @return [Integer] number of decisions, excluding the method's base complexity
    # @param seen [Hash<Symbol, Boolean>] local receivers since their last assignment
    # @param target [Boolean] whether a target node belongs to an assignment
    def decisions(node, seen = {}, target: false)
      return 0 if !node || LEAF_TYPES.key?(node.type)

      reset_seen(node, seen, target)
      count = decision?(node) ? 1 : 0
      count += 1 if iteration?(node)
      count += 1 if safe_navigation?(node, seen)
      count + child_decisions(node, seen, target)
    end

    def reset_seen(node, seen, target)
      case node
      when Prism::LocalVariableWriteNode, Prism::LocalVariableAndWriteNode,
          Prism::LocalVariableOrWriteNode, Prism::LocalVariableOperatorWriteNode
        seen.delete(node.name)
      when Prism::LocalVariableTargetNode
        seen.delete(node.name) if target
      end
    end

    def child_decisions(node, seen, target)
      return node.body.sum { |child| decisions(child, seen) } if node.is_a?(Prism::StatementsNode)
      return node.arguments.sum { |child| decisions(child, seen) } if node.is_a?(Prism::ArgumentsNode)

      # RuboCop visits unless branches and guarded patterns in this order.
      if node.is_a?(Prism::UnlessNode)
        return decisions(node.predicate, seen) + decisions(node.else_clause, seen) + decisions(node.statements, seen)
      end

      guarded = guarded_pattern(node)
      return decisions(guarded[0], seen) + decisions(guarded[1], seen) + decisions(guarded[2], seen) if guarded

      node.compact_child_nodes.sum { |child| decisions(child, seen, target: assignment_target?(node, child, target)) }
    end

    def guarded_pattern(node)
      return unless node.is_a?(Prism::InNode)

      guard = node.pattern
      return unless guard.is_a?(Prism::IfNode) || guard.is_a?(Prism::UnlessNode)

      [guard.statements, guard.predicate, node.statements]
    end

    def assignment_target?(node, child, target)
      case node
      when Prism::MultiWriteNode then child != node.value
      when Prism::MultiTargetNode, Prism::SplatNode then target
      when Prism::ForNode then child == node.index
      when Prism::RescueNode then child == node.reference
      else false
      end
    end

    def decision?(node)
      return !node.begin_modifier? if node.is_a?(Prism::WhileNode) || node.is_a?(Prism::UntilNode)

      case node.type
      when :if_node, :unless_node, :for_node, :when_node, :in_node,
          :rescue_modifier_node, :and_node, :or_node,
          :call_and_write_node, :call_or_write_node,
          :class_variable_and_write_node, :class_variable_or_write_node,
          :constant_and_write_node, :constant_or_write_node,
          :constant_path_and_write_node, :constant_path_or_write_node,
          :global_variable_and_write_node, :global_variable_or_write_node,
          :index_and_write_node, :index_or_write_node,
          :instance_variable_and_write_node, :instance_variable_or_write_node,
          :local_variable_and_write_node, :local_variable_or_write_node
        true
      else
        node.is_a?(Prism::BeginNode) && !node.rescue_clause.nil?
      end
    end

    def safe_navigation?(node, seen)
      case node
      when Prism::CallNode, Prism::CallAndWriteNode, Prism::CallOrWriteNode,
          Prism::CallOperatorWriteNode, Prism::CallTargetNode, Prism::IndexAndWriteNode,
          Prism::IndexOrWriteNode, Prism::IndexOperatorWriteNode, Prism::IndexTargetNode
        return false unless node.safe_navigation?

        receiver = node.receiver
        return true unless receiver.is_a?(Prism::LocalVariableReadNode)
        return false if seen[receiver.name]

        seen[receiver.name] = true
      else
        false
      end
    end

    def iteration?(node)
      return false unless node.is_a?(Prism::CallNode) && ITERATING_METHODS.key?(node.name)

      block = node.block
      return false unless block
      return true unless block.is_a?(Prism::BlockNode)

      parameters = block.parameters
      !parameters || parameters.is_a?(Prism::BlockParametersNode)
    end

    def boundary?(node)
      case node
      when Prism::DefNode, Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
        true
      else
        !defined_name(node).nil?
      end
    end

    # Selects body lines without nested methods, classes, or modules.
    #
    # @param node [Prism::Node, nil] method body
    # @param after [Integer] last line of the method declaration
    # @param ending [Prism::Location] definition location, including its closing delimiter
    # @return [Array(Array<Integer>, nil), Array(nil, Symbol)] body lines or their ambiguity reason
    def body_lines(node, after:, ending:)
      return [[], nil] unless node

      # @type var start: Prism::Node?
      start = node.is_a?(Prism::BeginNode) && !node.begin_keyword_loc ? node.compact_child_nodes.first : node
      return [[], nil] unless start
      return [nil, :shared_declaration] if start.location.start_line <= after

      excluded = [] #: Array[Integer]
      last_line = body_end_node(node, excluded).location.end_line
      range = (start.location.start_line..last_line).to_a
      lines = excluded.empty? ? range : range - excluded
      return [nil, :shared_trailing_code] if lines.include?(ending.end_line) && trailing_code?(ending)

      [lines, nil]
    end

    def trailing_code?(location)
      tail = location.slice_lines.lines.last.to_s.byteslice(location.end_column..).to_s
      !tail.match?(/\A[;\s]*(?:#|\z)/)
    end

    # Heredoc interpolations can extend beyond their parent node's location.
    # Compare byte offsets to defer line resolution until a range is needed.
    def body_end_node(node, excluded)
      return node if LEAF_TYPES.key?(node.type)

      last = node
      node.compact_child_nodes.each do |child|
        child_end = body_end_node(child, excluded)
        last = child_end if child_end.end_offset > last.end_offset
      end
      excluded.concat((node.location.start_line..last.location.end_line).to_a) if boundary?(node)
      last
    end
  end
end
