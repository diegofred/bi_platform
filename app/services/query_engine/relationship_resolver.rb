module QueryEngine
  # Q-02 — plans the query-time joins of a view dataset (plan §11.1
  # Relationship Resolver, §11.4 join limits). A materialized dataset is
  # queried as the single analytics table S-04 published and needs no
  # joins; a view dataset is queried live across the source tables its
  # version snapshot records, joined pairwise in snapshot order along the
  # organization's active dataset relationships — the recorded MVP join
  # pattern (S-04), with no join search: zero or several candidate
  # relationships for a pair are refused.
  #
  # The fan-out rule (S-03 AC 4) applies at query time as well: a traversal
  # that would multiply the left table's rows is refused, because the MVP
  # has no aggregation-aware join rewriting and SUM/COUNT aggregates would
  # be silently inflated.
  class RelationshipResolver
    JoinStep = Struct.new(:left, :right, :left_key, :right_key, :relationship, keyword_init: true)

    # §11.4 — join depth and count limit. The MVP chain is linear (snapshot
    # order), so depth equals count; one limit bounds both.
    MAX_JOINS = 5

    class << self
      def plan(target, organization:, authorizer: FieldAuthorizer::ALLOW_ALL)
        return [] unless target.kind == :view
        return [] if target.tables.size < 2
        if target.tables.size - 1 > MAX_JOINS
          raise ResolutionError.new(:too_many_joins,
                                    "the query would need #{target.tables.size - 1} joins (at most #{MAX_JOINS})")
        end

        relationships = DatasetRelationship.active.where(organization_id: organization.id).to_a
        target.tables.each_cons(2).map { |left, right| step_for(relationships, left, right, authorizer) }
      end

      private

      def step_for(relationships, left, right, authorizer)
        candidates = relationships.filter_map { |relationship| orientation(relationship, left, right) }
        if candidates.empty?
          raise ResolutionError.new(:unrelatable_datasets,
                                    "no validated relationship joins #{left.name} to #{right.name} " \
                                    "(queries join source tables along active dataset relationships only)")
        end
        if candidates.size > 1
          raise ResolutionError.new(:ambiguous_join,
                                    "the join between #{left.name} and #{right.name} is ambiguous " \
                                    "(more than one active relationship connects them)")
        end

        candidate = candidates.first
        authorize_join!(candidate, authorizer)
        JoinStep.new(left: left, right: right, left_key: candidate[:left_key],
                     right_key: candidate[:right_key], relationship: candidate[:relationship])
      end

      # A relationship joins (left, right) when its endpoints' definitions
      # reference the respective tables and its keys resolve on both sides
      # and are type-compatible (the recorded S-04 join pattern; the
      # fan-out check uses the dataset referencing the left table as the
      # base, the recorded S-03 rule).
      def orientation(relationship, left, right)
        if references?(relationship.dataset, left) && references?(relationship.related_dataset, right)
          key_plan(left, relationship.source_key, right, relationship.target_key, relationship,
                   relationship.dataset_id)
        elsif references?(relationship.dataset, right) && references?(relationship.related_dataset, left)
          key_plan(left, relationship.target_key, right, relationship.source_key, relationship,
                   relationship.related_dataset_id)
        end
      end

      def references?(dataset, source_table)
        dataset.is_a?(Dataset) && dataset.definition_source_table_ids.include?(source_table.table.id)
      end

      def key_plan(left, left_key, right, right_key, relationship, base_dataset_id)
        left_key = left_key.to_s
        right_key = right_key.to_s
        left_column = column_of(left, left_key)
        right_column = column_of(right, right_key)
        return nil unless left_column && right_column
        unless DataModeling::RelationshipResolver.keys_type_compatible?(left_column["type"], right_column["type"])
          return nil
        end
        return nil if DataModeling::RelationshipResolver.fans_out?(relationship, base_dataset_id)

        { relationship: relationship, left_key: left_key, right_key: right_key }
      end

      def column_of(source_table, name)
        source_table.columns.find { |column| column["name"] == name }
      end

      # A join is only as authorized as the datasets it connects (Q-02 AC 3:
      # unauthorized joins are rejected before any SQL exists).
      def authorize_join!(candidate, authorizer)
        relationship = candidate[:relationship]
        [ relationship.dataset, relationship.related_dataset ].each do |dataset|
          next if authorizer.dataset_authorized?(dataset)

          raise ResolutionError.new(:dataset_not_authorized,
                                    "the join involves dataset \"#{dataset.name}\", " \
                                    "which is not authorized for this user")
        end
      end
    end
  end
end
