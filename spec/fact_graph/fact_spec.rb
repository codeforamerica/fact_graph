# frozen_string_literal: true

RSpec.describe FactGraph::Fact do
  before do
    load "spec/fixtures/contact_info.rb"
  end

  describe "#call" do
    let(:graph) { ContactInfo.prepare_fact_objects(input) }

    context "when called with structured input that contains more fields than are required by a fact" do
      let(:input) do
        {
          unused_input: "foo",
          street_address: {
            street_number: 1,
            street_name: "Sesame St",
            city: "New York",
            state: "New York",
            zip_code: "10123",
            county: "New York"
          }
        }
      end

      it "filters that input before passing it to #validate_input" do
        expect(graph[:contact_info][:formatted_address]).to receive(:validate_input).with(
          {
            street_address: {
              street_number: 1,
              street_name: "Sesame St",
              city: "New York",
              state: "New York",
              zip_code: "10123"
            }
          },
          FactGraph::Error.new(fact_bad_inputs: {}, fact_dependency_unmet: {})
        )
        graph[:contact_info][:formatted_address].call(input, {})
      end
    end

    context "when all dependencies are satisfied" do
      let(:input) do
        {
          snail_mail_opt_in: false,
          street_address: {
            street_number: 1,
            street_name: "Sesame St",
            city: "New York",
            state: "New York",
            zip_code: "10123",
            county: "New York"
          }
        }
      end

      it "should render a good value" do
        results = {}
        graph[:contact_info][:can_receive_mail].call(input, results)
        expect(results[:contact_info][:can_receive_mail]).to eq false
      end
    end

    context "when some dependencies are unsatisfied" do
      let(:input) do
        {
          snail_mail_opt_in: false,
          street_address: {
            street_number: 1,
            street_name: "Sesame St",
            city: "New York",
            state: "New York",
            zip_code: "10123",
            county: "New York"
          }
        }
      end

      context "and the fact cannot resolve because of incomplete definition" do
        before do
          input[:snail_mail_opt_in] = true
          input[:unused_input] = true
        end

        it "should return :fact_incomplete_definition" do
          results = {}
          graph[:contact_info][:can_receive_mail].call(input, results)
          expect(results[:contact_info][:can_receive_mail]).to eq :fact_incomplete_definition
        end
      end

      context "and the fact can resolve despite the presence of data errors" do
        it "should return the appropriate value" do
          results = {}
          graph[:contact_info][:can_receive_mail].call(input, results)
          expect(results[:contact_info][:can_receive_mail]).to eq false
        end
      end
    end
  end

  describe "nested input facts" do
    let(:graph) { ContactInfo.prepare_fact_objects(input) }
    let(:input) do
      {
        snail_mail_opt_in: false,
        street_address: {
          street_number: 1,
          street_name: "Sesame St",
          city: "New York",
          state: "New York",
          zip_code: "10123",
          county: "New York"
        }
      }
    end

    it "can use the input shortcut to describe facts with nested input" do
      results = {}
      graph[:contact_info][:street_number].call(input, results)
      expect(results[:contact_info][:street_number]).to eq 1
    end

    context "when a short-form predicate is violated" do
      before { input[:street_address][:street_number] = -1 }

      it "returns an input-validation error" do
        results = {}
        graph[:contact_info][:street_number].call(input, results)
        expect(results[:contact_info][:street_number]).to eq(
          FactGraph::Error.new(
            fact_bad_inputs: {[:street_address, :street_number] => Set.new(["must be greater than or equal to 0"])},
            fact_dependency_unmet: {}
          )
        )
      end
    end
  end

  describe "missing resolver detection" do
    let(:graph_class) { Class.new(FactGraph::Graph) }

    it "raises when a fact has a dependency but no resolver" do
      graph_class.class_eval do
        fact :no_resolver do
          dependency :something_else
        end
      end
      expect {
        graph_class.prepare_fact_objects({})
      }.to raise_error(/has inputs or dependencies but no callable resolver/)
    end

    it "raises when a fact has multiple inputs but no resolver" do
      graph_class.class_eval do
        fact :two_inputs do
          input :a, value: :integer
          input :b, value: :integer
        end
      end
      expect {
        graph_class.prepare_fact_objects({})
      }.to raise_error(/has inputs or dependencies but no callable resolver/)
    end

    it "does not raise for a single-input pass-through fact" do
      graph_class.class_eval do
        fact :one_input do
          input :a, value: :integer
        end
      end
      expect {
        graph_class.prepare_fact_objects({})
      }.not_to raise_error
    end
  end

  describe "null fact detection" do
    let(:graph_class) { Class.new(FactGraph::Graph) }

    def evaluate_single_fact(module_name, fact_name, input = {})
      graph = graph_class.prepare_fact_objects(input)
      graph[module_name][fact_name].call(input, {})
    end

    it "raises when a resolver proc returns nil" do
      graph_class.class_eval do
        in_module :leaks do
          fact :leaky do
            proc {}
          end
        end
      end
      expect { evaluate_single_fact(:leaks, :leaky) }
        .to raise_error(FactGraph::NullFactError, /:leaks\/:leaky resolved to nil/)
    end

    it "raises when a fact has a non-callable nil resolver" do
      graph_class.class_eval do
        in_module :leaks do
          fact :nil_constant do
            nil
          end
        end
      end
      expect { evaluate_single_fact(:leaks, :nil_constant) }
        .to raise_error(FactGraph::NullFactError, /:leaks\/:nil_constant resolved to nil/)
    end

    it "raises when an allow_unmet_dependencies fact returns nil on its unmet path" do
      graph_class.class_eval do
        in_module :leaks do
          fact :missing_input do
            input :missing_input, value: :integer
          end
          fact :leaky, allow_unmet_dependencies: true do
            dependency :missing_input
            proc {}
          end
        end
      end
      expect { evaluate_single_fact(:leaks, :leaky) }
        .to raise_error(FactGraph::NullFactError, /:leaks\/:leaky resolved to nil/)
    end

    it "raises when an input fact passes through a nil value" do
      graph_class.class_eval do
        in_module :leaks do
          fact :optional do
            input [:wrapper, :optional]
          end
        end
      end
      expect { evaluate_single_fact(:leaks, :optional, {wrapper: {optional: nil}}) }
        .to raise_error(FactGraph::NullFactError, /:leaks\/:optional resolved to nil/)
    end

    it "names the entity for a per-entity fact that returns nil" do
      graph_class.class_eval do
        in_module :leaks do
          fact :leaky, per_entity: :items do
            proc {}
          end
        end
      end
      expect { FactGraph::Evaluator.evaluate({items: [{}]}, graph_class:) }
        .to raise_error(FactGraph::NullFactError, /:leaks\/:leaky \(entity 0\)/)
    end

    it "does not raise when a fact resolves to false" do
      graph_class.class_eval do
        in_module :ok do
          fact :falsey do
            proc { false }
          end
        end
      end
      result = evaluate_single_fact(:ok, :falsey)
      expect(result).to eq false
    end
  end

  describe "short-form input with no value predicates" do
    let(:graph_class) { Class.new(FactGraph::Graph) }

    before do
      graph_class.class_eval do
        in_module :unvalidated_facts do
          fact :anything do
            input [:wrapper, :anything]
          end
        end
      end
    end

    it "requires the key but accepts any value" do
      input = {wrapper: {anything: "some string"}}
      graph = graph_class.prepare_fact_objects(input)
      results = {}
      graph[:unvalidated_facts][:anything].call(input, results)
      expect(results[:unvalidated_facts][:anything]).to eq "some string"
    end

    it "flags a validation error when the required key is missing" do
      input = {wrapper: {}}
      graph = graph_class.prepare_fact_objects(input)
      results = {}
      graph[:unvalidated_facts][:anything].call(input, results)
      expect(results[:unvalidated_facts][:anything]).to have_attributes(
        fact_bad_inputs: hash_including([:wrapper, :anything]),
        fact_dependency_unmet: {}
      )
    end
  end

  describe "dependencies on facts with the same name in different modules" do
    let(:graph_class) do
      Class.new(FactGraph::Graph) do
        in_module :primary do
          fact :dob do
            input :primary_dob, value: :date
          end
        end

        in_module :secondary do
          fact :dob do
            input :secondary_dob, value: :date
          end
        end

        in_module :household do
          fact :dob do
            input :dependent_dob, value: :date
          end

          fact :younger_than_both_filers, allow_unmet_dependencies: true do
            dependency :dob
            dependency :dob, from: :primary
            dependency :dob, from: :secondary

            proc do
              case data[:dependencies]
              in household: {dob: Date => dob}, primary: {dob: Date => primary_dob}, secondary: {dob: Date => secondary_dob}
                dob > primary_dob && dob > secondary_dob
              else
                data_errors
              end
            end
          end
        end
      end
    end

    let(:input) do
      {primary_dob: Date.new(1980, 1, 1), secondary_dob: Date.new(1990, 1, 1), dependent_dob: Date.new(1985, 1, 1)}
    end

    let(:results) { FactGraph::Evaluator.evaluate(input, graph_class:) }

    it "passes each one to the resolver under its own module" do
      expect(results[:household][:younger_than_both_filers]).to eq false
    end

    it "reports an unmet dependency under the module it came from" do
      input.delete(:secondary_dob)

      expect(results[:household][:younger_than_both_filers]).to eq FactGraph::Error.new(
        fact_bad_inputs: {},
        fact_dependency_unmet: {secondary: [:dob]}
      )
    end

    context "when the resolver reads a name declared from more than one module directly" do
      let(:resolver) { proc { data in dependencies: {dob:} } }

      before do
        resolver = self.resolver
        graph_class.class_eval do
          in_module :household do
            fact :reads_dob_directly do
              dependency :dob
              dependency :dob, from: :primary
              resolver
            end
          end
        end
      end

      it "raises naming the modules to read it through" do
        expect { results }.to raise_error(FactGraph::AmbiguousDependencyError, /:dob is a dependency from modules :household, :primary/)
      end

      [
        proc { data[:dependencies][:dob] },
        proc { data[:dependencies].fetch(:dob) },
        proc { data.dig(:dependencies, :dob) },
        proc { data[:dependencies].key?(:dob) },
        proc { data[:dependencies].values_at(:dob) },
        proc { data[:dependencies].slice(:dob) }
      ].each.with_index do |reader, index|
        context "with reader #{index}" do
          let(:resolver) { reader }

          it "raises" do
            expect { results }.to raise_error(FactGraph::AmbiguousDependencyError)
          end
        end
      end
    end
  end

  describe "dependencies on facts with names unique among the fact's dependencies" do
    let(:graph_class) do
      Class.new(FactGraph::Graph) do
        in_module :filing_context do
          constant(:tax_year) { 2025 }
        end

        in_module :filer do
          constant(:year_of_birth) { 1990 }

          fact :age do
            dependency :tax_year, from: :filing_context
            dependency :year_of_birth

            proc do
              data in dependencies: {tax_year:, filer: {year_of_birth:}}
              tax_year - year_of_birth
            end
          end
        end
      end
    end

    it "can be read directly or through their module" do
      expect(FactGraph::Evaluator.evaluate({}, graph_class:)[:filer][:age]).to eq 35
    end
  end

  describe "a dependency named the same as a module it also depends on" do
    let(:graph_class) do
      Class.new(FactGraph::Graph) do
        in_module :primary do
          constant(:dob) { Date.new(1980, 1, 1) }
        end

        in_module :household do
          constant(:primary) { true }

          fact :clashing do
            dependency :primary
            dependency :dob, from: :primary
            proc { true }
          end
        end
      end
    end

    it "raises when the fact is prepared" do
      expect { FactGraph::Evaluator.evaluate({}, graph_class:) }
        .to raise_error(/depends on a fact and a module both named :primary/)
    end

    context "when that fact name is also declared from another module" do
      before do
        graph_class.class_eval do
          in_module :other do
            constant(:primary) { true }
          end

          in_module :household do
            fact :clashing do
              dependency :primary
              dependency :primary, from: :other
              dependency :dob, from: :primary
              proc { true }
            end
          end
        end
      end

      it "raises when the fact is prepared" do
        expect { FactGraph::Evaluator.evaluate({}, graph_class:) }
          .to raise_error(/depends on a fact and a module both named :primary/)
      end
    end
  end
end
