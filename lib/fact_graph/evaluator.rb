require "active_support/core_ext/string"

class FactGraph::Evaluator
  class << self
    def call_fact(fact, input, results)
      # Convert Fact instances to their resolved values
      if fact.is_a? FactGraph::Fact
        fact.call(input, results)
      elsif fact.is_a? Hash
        fact.each do |_entity_id, per_entity_fact|
          per_entity_fact.call(input, results)
        end
      end
    end

    def evaluate(input, graph_class:, module_filter: nil)
      graph = graph_class.prepare_fact_objects(input, module_filter)
      results = graph.transform_values { |_| {} }
      graph.each do |module_name, module_hash|
        module_hash.values.each do |fact|
          call_fact(fact, input, results)
        end
      end
      deep_freeze(results)
    end

    def key_matches_key_path?(key, key_path)
      return false unless key_path.is_a?(Array) && key_path.count.positive?

      case key
      when Dry::Schema::KeyMap
        key.keys.any? do |key|
          key_matches_key_path?(key, key_path)
        end
      when Dry::Schema::Key::Array
        match = key.name == key_path[0].to_s
        match &&= key_path[1].is_a?(Integer) if key_path.count > 1
        match &&= key_matches_key_path?(key.member, key_path.drop(2)) if key_path.count > 2
        match
      when Dry::Schema::Key::Hash
        match = key.name == key_path[0].to_s
        match &&= key_matches_key_path?(key.members, key_path.drop(1)) if key_path.count > 1
        match
      when Dry::Schema::Key
        key.name == key_path[0].to_s && key_path.count == 1
      else
        false
      end
    end

    def facts_using_input(query_input, graph_class:, module_filter: nil)
      graph_class.fact_objects(module_filter).select do |fact|
        fact.input_definitions.any? do |_, input_definition|
          validator = input_definition[:validator]
          key_matches_key_path?(validator.key_map, query_input)
        end
      end
    end

    def facts_with_dependency(query_module_name, query_fact_name, graph_class:, module_filter: nil)
      graph_class.fact_objects(module_filter).select do |fact|
        fact.dependencies[query_module_name]&.include?(query_fact_name)
      end
    end

    # consider marking facts used for output explicitly, rather than assuming (incorrectly) that leaf nodes = output
    def leaf_facts_depending_on_input(query_input, graph_class:)
      candidate_facts = facts_using_input(query_input, graph_class:)
      leaf_facts = Set.new
      visited = Set.new
      while candidate_facts.count.positive?
        candidate_fact = candidate_facts.shift
        next unless visited.add?([candidate_fact.module_name, candidate_fact.name])

        facts_depending_on_candidate = facts_with_dependency(candidate_fact.module_name, candidate_fact.name, graph_class:)
        if facts_depending_on_candidate.count.zero?
          leaf_facts << candidate_fact
        else
          candidate_facts.concat(facts_depending_on_candidate)
        end
      end
      leaf_facts.to_a
    end

    def input_errors(results)
      errors = {}
      results.each_value do |facts|
        facts.each_value do |result|
          # Per-entity facts resolve to {entity_id => result}
          entity_results = result.is_a?(Hash) ? result.values : [result]
          entity_results.grep(FactGraph::Error).each do |error|
            # Results are frozen, so combine messages into a new Set rather than merging in place.
            errors.merge!(error.fact_bad_inputs) do |_bad_input_key_path, old_error_messages, new_error_messages|
              old_error_messages | new_error_messages
            end
          end
        end
      end
      errors
    end

    private

    def deep_freeze(obj)
      case obj
      when Hash then obj.each { |k, v|
        deep_freeze(k)
        deep_freeze(v)
      }
      when Array, Set then obj.each { |v| deep_freeze(v) }
      when Data then obj.deconstruct_keys(nil).each_value { |v| deep_freeze(v) }
      end
      obj.freeze
    end
  end
end
