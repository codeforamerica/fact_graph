require "dry/schema"

class FactGraph::Fact
  attr_accessor :name, :module_name, :resolver, :dependencies, :input_definitions, :graph, :per_entity, :allow_unmet_dependencies

  def initialize(name:, module_name:, graph:, def_proc:, per_entity: nil, allow_unmet_dependencies: false)
    @name = name
    @module_name = module_name
    @dependencies = {}
    @input_definitions = {}
    @graph = graph
    @per_entity = per_entity
    @allow_unmet_dependencies = allow_unmet_dependencies

    @resolver = instance_eval(&def_proc)

    # In the common case of an "input fact" - with only a single input definition and no dependencies or proc/value -
    #   create a proc that passes through the single input.
    if @resolver.nil? && @input_definitions.size == 1 && @dependencies.empty?
      keypath = @input_definitions.values.first[:keypath]
      @resolver = proc { data.dig(:input, *keypath) }
    elsif (@input_definitions.any? || @dependencies.any?) && !@resolver.respond_to?(:call)
      raise "Fact :#{@module_name}/:#{@name} has inputs or dependencies but no callable resolver. " \
            "Add a `proc do ... end` body, or use single-input pass-through " \
            "(exactly one `input`, no `dependency`, no `proc`)."
    end
  end

  # Dependencies are grouped by module ({module_name => [fact_name, ...]}), so facts with the same name in
  #   different modules don't collide.
  def dependency(fact, from: nil)
    facts_in_module = (dependencies[from || module_name] ||= [])
    facts_in_module << fact unless facts_in_module.include?(fact)
    nil
  end

  def dependency_facts
    dependencies.to_h do |dependency_module_name, dependency_fact_names|
      dependency_module = graph[dependency_module_name]
      facts = dependency_fact_names.to_h do |dependency_fact_name|
        raise "#{name}: while trying to evaluate dependency #{dependency_fact_name}, could not find module #{dependency_module_name}" if dependency_module.nil?
        dependency_fact = dependency_module[dependency_fact_name]
        raise "#{name}: could not find dependency #{dependency_fact_name} in module #{dependency_module_name}" if dependency_fact.nil?

        [dependency_fact_name, dependency_fact]
      end
      [dependency_module_name, facts]
    end
  end

  # A per-entity dependency resolves to {entity_id => value}. A per-entity fact takes its own entity's value;
  #   any other fact takes the whole hash, minus entities whose value is an error.
  def dependency_value(dependency_fact, input, results, entity_id)
    value = dependency_fact.call(input, results)
    return value unless dependency_fact.per_entity

    if per_entity
      value[entity_id]
    else
      value.reject { |_entity_id, result| result.is_a? FactGraph::Error }
    end
  end

  FRAMEWORK_INPUT_KWARGS = [:per_entity].freeze

  def input(name_or_keypath, **kwargs, &validation_block)
    name = case name_or_keypath
    in String | Symbol
      name_or_keypath
    in Array
      # if there are multiple inputs taken from the same top-level key, they must be required in the same .hash schema
      name_or_keypath.first
    else
      raise ArgumentError.new("input must be called with a name (String/Symbol) or key path (Array)")
    end

    framework_kwargs = kwargs.slice(*FRAMEWORK_INPUT_KWARGS)
    schema = if validation_block
      Dry::Schema.Params(&validation_block)
    else
      # `value:` takes a single predicate or an array of predicates, splatted into Dry::Schema's `.value(...)`
      # as positional args alongside any predicate kwargs (e.g. gteq?: 0, format?: /.../).
      value_predicates = Array(kwargs[:value])
      predicate_kwargs = kwargs.except(*FRAMEWORK_INPUT_KWARGS, :value)
      Dry::Schema.Params(&self.class.nested_value_schema(Array(name_or_keypath), value_predicates, predicate_kwargs))
    end

    input_definitions[name] = framework_kwargs.merge({
      validator: schema,
      keypath: Array(name_or_keypath)
    })
    nil
  end

  # Builds a proc that, when used as a Dry::Schema.Params block, declares
  # `required(k1).hash { required(k2).hash { ... required(kN).value(*predicates, **predicate_kwargs) } }`.
  def self.nested_value_schema(keypath, value_predicates, predicate_kwargs)
    key = keypath.first
    if keypath.size == 1
      if value_predicates.empty? && predicate_kwargs.empty?
        proc { required(key) }
      else
        proc { required(key).value(*value_predicates, **predicate_kwargs) }
      end
    else
      inner = nested_value_schema(keypath.drop(1), value_predicates, predicate_kwargs)
      proc { required(key).hash(&inner) }
    end
  end

  def filter_input(input, entity_id)
    # Filter out unused inputs
    required_inputs = input.select { |input_name, _| input_definitions.key? input_name }

    # Pull inputs expected from individual entities
    if per_entity
      inputs_from_entities = input_definitions.select do |_input_name, input_definition|
        input_definition[:per_entity] == true
      end
      inputs_from_entities.each do |input_name, input_definition|
        required_inputs[input_name] = input[per_entity][entity_id][input_name]
      end
    end

    # Filter structured input down to only include keys that we expect using KeyMap#write
    required_inputs.to_h do |input_name, _|
      validator = input_definitions[input_name][:validator]
      # We expect to have at most one schema for any key in the input hash, so we don't try to merge filtered values
      [input_name, validator.key_map.write(required_inputs)[input_name]]
    end
  end

  def validate_input(input, errors)
    input_definitions.each do |input_name, input_definition|
      input_validator = input_definition[:validator]
      result = input_validator.call("#{input_name}": input[input_name])
      if result.failure?
        result.errors.each do |error|
          errors.fact_bad_inputs[error.path] ||= Set.new
          errors.fact_bad_inputs[error.path].add(error.text)
        end
      end
    end
  end

  # A per-entity fact resolves to {entity_id => value}, one entry per entity in the input.
  def call(input, results)
    # Check for a stored result rather than a truthy one, so facts that resolve to false are memoized too
    return results[module_name][name] if results[module_name]&.key?(name)

    results[module_name] ||= {}

    if per_entity
      entity_ids = FactGraph::Graph.entity_ids(input, per_entity)
      # With no entities there's nothing to store, so the fact is left out of the results
      return {} if entity_ids.empty?

      results[module_name][name] = entity_ids.to_h { |entity_id| [entity_id, resolve(input, results, entity_id)] }
    else
      results[module_name][name] = resolve(input, results, nil)
    end
  end

  private

  def resolve(input, results, entity_id)
    if !resolver.respond_to?(:call)
      forbid_nil!(resolver, entity_id)
      return resolver
    end

    dependency_values = dependency_facts.transform_values do |facts|
      facts.transform_values { |dependency_fact| dependency_value(dependency_fact, input, results, entity_id) }
    end
    filtered_input = filter_input(input, entity_id)

    data_errors = collect_errors(filtered_input, dependency_values)
    return data_errors if data_errors && !allow_unmet_dependencies

    data = FactGraph::DataContainer.new({dependencies: dependency_values, input: filtered_input}, data_errors:)
    value = data.instance_exec(&resolver)
    forbid_nil!(value, entity_id)
    value
  end

  # A FactGraph::Error, or nil when there are none
  def collect_errors(filtered_input, dependency_values)
    errors = FactGraph::Error.empty
    validate_input(filtered_input, errors)

    dependency_values.each do |dependency_module_name, dependencies_in_module|
      dependencies_in_module.each do |dependency_fact_name, dependency|
        (errors.fact_dependency_unmet[dependency_module_name] ||= []) << dependency_fact_name if dependency.is_a? FactGraph::Error
      end
    end

    errors if errors.any?
  end

  def forbid_nil!(value, entity_id)
    return unless value.nil?

    fact_ref = per_entity ? ":#{module_name}/:#{name} (entity #{entity_id})" : ":#{module_name}/:#{name}"
    raise FactGraph::NullFactError,
      "Fact #{fact_ref} resolved to nil. A fact must return a value or signal an " \
      "unmet dependency (return the error hash / data_errors), never nil."
  end
end
