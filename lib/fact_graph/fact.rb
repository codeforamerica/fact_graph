require "dry/schema"

class FactGraph::Fact
  attr_accessor :name, :module_name, :resolver, :dependencies, :input_definitions, :graph, :per_entity, :entity_id, :allow_unmet_dependencies

  def initialize(name:, module_name:, graph:, def_proc:, per_entity: nil, entity_id: nil, allow_unmet_dependencies: false)
    @name = name
    @module_name = module_name
    @dependencies = {}
    @input_definitions = {}
    @graph = graph
    @per_entity = per_entity
    @entity_id = entity_id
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

    # A dependency name declared from only one module can be read directly, so it can't share a name with a
    #   module that dependencies are also grouped under.
    unique_fact_names = @dependencies.values.flatten.tally.select { |_fact_name, count| count == 1 }.keys
    clashing_names = unique_fact_names & @dependencies.keys
    if clashing_names.any?
      raise "Fact :#{@module_name}/:#{@name} depends on a fact and a module both named " \
            "#{clashing_names.map { ":#{it}" }.join(", ")}, so the dependency name is ambiguous."
    end
  end

  # Dependencies are grouped by module ({module_name => [fact_name, ...]}), so facts with the same name in
  #   different modules don't collide. See FactGraph::Dependencies for how resolvers read them.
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

        if dependency_fact.is_a?(Hash) && per_entity
          # Take only the fact corresponding to our entity ID as the dependency
          [dependency_fact_name, dependency_fact[entity_id]]
        else
          # A single fact, or the whole hash of {entity IDs => facts}
          [dependency_fact_name, dependency_fact]
        end
      end
      [dependency_module_name, facts]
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

  def filter_input(input)
    # Filter out unused inputs
    required_inputs = input.select { |input_name, _| input_definitions.key? input_name }

    # Pull inputs expected from individual entities
    # TODO: We should enforce at initialization that both per_entity & entity_id are present if there are inputs with the per_entity key
    if per_entity && entity_id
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

  def call(input, results)
    if per_entity
      return results.dig(module_name, name, entity_id) if results.dig(module_name, name, entity_id)
    elsif results.dig(module_name, name)
      return results.dig(module_name, name)
    end

    results[module_name] ||= {}

    if !resolver.respond_to?(:call)
      forbid_nil!(resolver)
      results[module_name][name] = resolver
      return resolver
    end

    evaluated_dependencies = dependency_facts.transform_values do |facts|
      facts.transform_values do |dependency|
        if dependency.is_a? FactGraph::Fact
          dependency.call(input, results)
        elsif dependency.is_a? Hash
          dependency
            .transform_values { |fact| fact.call(input, results) }
            .reject { |_entity_id, result| result.is_a? FactGraph::Error }
        end
      end
    end

    data = FactGraph::DataContainer.new(
      {
        dependencies: FactGraph::Dependencies.new(evaluated_dependencies),
        input: filter_input(input)
      }
    )

    errors = FactGraph::Error.empty

    validate_input(data.data[:input], errors)

    evaluated_dependencies.each do |dependency_module_name, dependencies_in_module|
      dependencies_in_module.each do |dependency_fact_name, dependency|
        errors.fact_dependency_unmet[dependency_module_name] << dependency_fact_name if dependency.is_a? FactGraph::Error
      end
    end

    if errors.any?
      data_errors = errors
    end

    resolved_errors = nil

    if allow_unmet_dependencies
      data.data_errors = data_errors
    else
      resolved_errors = data_errors
    end

    value = resolved_errors || data.instance_exec(&resolver)
    forbid_nil!(value)

    if per_entity
      results[module_name][name] ||= {}
      results[module_name][name][entity_id] = value
    else
      results[module_name][name] = value
    end
  end

  private

  def forbid_nil!(value)
    return unless value.nil?

    fact_ref = per_entity ? ":#{module_name}/:#{name} (entity #{entity_id})" : ":#{module_name}/:#{name}"
    raise FactGraph::NullFactError,
      "Fact #{fact_ref} resolved to nil. A fact must return a value or signal an " \
      "unmet dependency (return the error hash / data_errors), never nil."
  end
end
