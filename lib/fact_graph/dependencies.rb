module FactGraph
  # The dependencies a resolver receives. Every dependency is available grouped by module
  #   ({module_name => {fact_name => value}}). A fact name declared from only one module can also be read
  #   directly ({fact_name => value}). A name declared from more than one module is ambiguous: reading it
  #   directly raises, so it must be read through its module. Iterating, or matching with `**rest`, sees both
  #   the module hashes and the directly readable names.
  class Dependencies < Hash
    def initialize(by_module)
      super()
      update(by_module)

      modules_by_fact_name = Hash.new { |h, fact_name| h[fact_name] = [] }
      by_module.each do |module_name, facts|
        facts.each_key { |fact_name| modules_by_fact_name[fact_name] << module_name }
      end

      @ambiguous = modules_by_fact_name.select { |_fact_name, module_names| module_names.size > 1 }
      modules_by_fact_name.each do |fact_name, module_names|
        self[fact_name] = by_module[module_names.first][fact_name] if module_names.size == 1
      end
    end

    [:[], :fetch, :dig, :key?, :has_key?, :include?, :member?].each do |method_name|
      define_method(method_name) do |key, *args, &block|
        check_unambiguous!(key)
        super(key, *args, &block)
      end
    end

    [:values_at, :fetch_values, :slice].each do |method_name|
      define_method(method_name) do |*keys, &block|
        keys.each { check_unambiguous!(it) }
        super(*keys, &block)
      end
    end

    def deconstruct_keys(keys)
      keys&.each { |key| check_unambiguous!(key) }
      self
    end

    private

    def check_unambiguous!(key)
      return unless @ambiguous.key?(key)

      module_names = @ambiguous[key]
      raise AmbiguousDependencyError,
        ":#{key} is a dependency from modules #{module_names.map { ":#{it}" }.join(", ")}; " \
        "read it through its module, e.g. `#{module_names.first}: {#{key}:}`"
    end
  end
end
