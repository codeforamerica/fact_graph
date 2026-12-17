module FactGraph
  # The dependencies a resolver receives. Every dependency is available grouped by module
  #   ({module_name => {fact_name => value}}). A fact name declared from only one module can also be read
  #   directly ({fact_name => value}). A name declared from more than one module is ambiguous: reading it
  #   directly raises, so it must be read through its module.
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

    def [](key)
      check_unambiguous!(key)
      super
    end

    def fetch(key, ...)
      check_unambiguous!(key)
      super
    end

    def dig(key, ...)
      check_unambiguous!(key)
      super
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
