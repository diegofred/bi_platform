module DataModeling
  # S-03 — validates and resolves the dataset relationship graph (plan
  # §7.3): cycles and ambiguous active paths are rejected at modeling time,
  # and the resolver answers the join questions the Query Engine (Q-02)
  # will enforce. Execution stays in the engine; this class is pure graph
  # logic over the relationships it is given (callers pass the active
  # relationships of an organization or dataset scope).
  #
  # Recorded fan-out rule (S-03 AC 4): a join fans out the base dataset's
  # rows when the traversed relationship is one_to_many from the base side
  # (outgoing) or the reverse traversal of a many_to_one (incoming). Such
  # relationships are accepted but flagged (#fans_out?), and #join_plan_for
  # refuses them: the MVP has no aggregation-aware join rewriting, so a
  # fan-out join would silently inflate SUM/COUNT aggregates. one_to_one
  # never fans out under the declared key uniqueness.
  class RelationshipResolver
    class UnrelatableError < StandardError; end
    class AmbiguousPathError < StandardError; end
    class FanOutError < StandardError; end

    FAN_OUT_RULE =
      "refused: the join would fan out the base dataset's rows, and the MVP " \
      "has no aggregation-aware join rewriting, so it would silently inflate " \
      "SUM/COUNT aggregates"

    # Equality joins are only type-safe within the same column-type family
    # (plan §18.4: incompatible types are rejected). The families are the
    # ones SchemaValidator already classifies.
    TYPE_FAMILIES = {
      numeric: SchemaValidator::NUMERIC_TYPES,
      string: SchemaValidator::STRING_TYPES,
      temporal: SchemaValidator::TEMPORAL_TYPES,
      boolean: SchemaValidator::BOOLEAN_TYPES
    }.freeze

    class << self
      def keys_type_compatible?(source_type, target_type)
        source_family = type_family(source_type)
        source_family.present? && source_family == type_family(target_type)
      end

      def type_family(type)
        TYPE_FAMILIES.each { |family, pattern| return family if type.to_s.match?(pattern) }
        nil
      end

      # Whether joining `relationship` from `base_dataset_id` fans out the
      # base dataset's rows (see the recorded rule above).
      def fans_out?(relationship, base_dataset_id)
        case relationship.cardinality
        when "one_to_one" then false
        when "one_to_many" then relationship.dataset_id == base_dataset_id
        when "many_to_one" then relationship.related_dataset_id == base_dataset_id
        else false
        end
      end
    end

    def initialize(relationships)
      @relationships = relationships.to_a
    end

    # Modeling-time graph rules (plan §7.3: no ambiguous joins, no row
    # explosion, no self-referential invalid graphs): the active graph must
    # be acyclic and hold at most one active relationship per ordered
    # dataset pair.
    def graph_errors
      [ *cycle_errors, *ambiguous_pair_errors ]
    end

    # The single-hop join plan between two datasets (the documented MVP
    # join pattern: base → related along one validated relationship, in
    # either direction). Raises UnrelatableError, AmbiguousPathError or
    # FanOutError per the recorded rule.
    def join_plan_for(base_dataset_id, target_dataset_id)
      candidates = @relationships.select do |relationship|
        (relationship.dataset_id == base_dataset_id &&
         relationship.related_dataset_id == target_dataset_id) ||
          (relationship.dataset_id == target_dataset_id &&
           relationship.related_dataset_id == base_dataset_id)
      end
      raise UnrelatableError, unrelatable_message(base_dataset_id, target_dataset_id) if candidates.empty?
      raise AmbiguousPathError, ambiguous_message(base_dataset_id, target_dataset_id) if candidates.size > 1

      relationship = candidates.first
      direction = relationship.dataset_id == base_dataset_id ? :outgoing : :incoming
      raise FanOutError, FAN_OUT_RULE if self.class.fans_out?(relationship, base_dataset_id)

      { relationship: relationship, direction: direction, fans_out: false }
    end

    private

      def cycle_errors
        adjacency = @relationships.each_with_object({}) do |relationship, graph|
          (graph[relationship.dataset_id] ||= []) << relationship.related_dataset_id
        end

        @relationships.map(&:dataset_id).uniq.each do |start|
          cycle = cycle_from(adjacency, start, {}, [])
          return [ "would create a cycle in the relationship graph " \
                   "(#{cycle.join(' -> ')})" ] if cycle
        end
        []
      end

      # Depth-first walk with an in-path marker; returns the cycle's node
      # path when the walk re-enters a node of the current path.
      def cycle_from(adjacency, node, state, path)
        case state[node]
        when :in_path then return path[path.index(node)..]
        when :done then return nil
        end

        state[node] = :in_path
        path << node
        adjacency[node].to_a.each do |next_node|
          cycle = cycle_from(adjacency, next_node, state, path)
          return cycle if cycle
        end
        path.pop
        state[node] = :done
        nil
      end

      def ambiguous_pair_errors
        @relationships.group_by { |relationship| [ relationship.dataset_id, relationship.related_dataset_id ] }
                      .filter_map do |(source_id, target_id), group|
          next if group.size < 2

          "more than one active relationship between dataset #{source_id} " \
            "and dataset #{target_id} (ambiguous join path)"
        end
      end

      def unrelatable_message(base_id, target_id)
        "datasets #{base_id} and #{target_id} have no active relationship " \
          "to join along"
      end

      def ambiguous_message(base_id, target_id)
        "the join between datasets #{base_id} and #{target_id} is ambiguous " \
          "(more than one active relationship connects them)"
      end
  end
end
