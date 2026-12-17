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

  describe "dependency aliases" do
    let(:graph_class) do
      Class.new(FactGraph::Graph) do
        in_module :parent do
          fact :age do
            input [:parent, :age], value: :integer
          end
        end

        in_module :child do
          fact :age do
            input [:child, :age], value: :integer
          end

          fact :age_gap do
            dependency :age
            dependency :age, from: :parent, as: :parent_age

            proc do
              data in dependencies: {age:, parent_age:}
              parent_age - age
            end
          end
        end
      end
    end

    it "exposes the dependency under its alias" do
      results = FactGraph::Evaluator.evaluate({parent: {age: 40}, child: {age: 10}}, graph_class:)
      expect(results[:child][:age_gap]).to eq 30
    end

    it "reports an unmet aliased dependency under its own module and name" do
      results = FactGraph::Evaluator.evaluate({child: {age: 10}}, graph_class:)
      expect(results[:child][:age_gap].fact_dependency_unmet).to eq({parent: [:age]})
    end

    it "reports a fact aliased twice once" do
      graph_class.class_eval do
        in_module :child do
          fact :both_parent_ages, allow_unmet_dependencies: true do
            dependency :age, from: :parent, as: :first_parent_age
            dependency :age, from: :parent, as: :second_parent_age

            proc { data_errors }
          end
        end
      end
      results = FactGraph::Evaluator.evaluate({child: {age: 10}}, graph_class:)
      expect(results[:child][:both_parent_ages].fact_dependency_unmet).to eq({parent: [:age]})
    end

    context "on a per-entity fact that allows unmet dependencies" do
      let(:graph_class) do
        Class.new(FactGraph::Graph) do
          in_module :parent do
            fact :age do
              input [:parent, :age], value: :integer
            end
          end

          in_module :kids do
            fact :age, per_entity: :kids do
              input :age, per_entity: true, value: :integer
            end

            fact :younger_than_parent, per_entity: :kids, allow_unmet_dependencies: true do
              dependency :age
              dependency :age, from: :parent, as: :parent_age

              proc do
                case data[:dependencies]
                in parent_age: FactGraph::Error
                  data_errors
                in {age:, parent_age:}
                  age < parent_age
                end
              end
            end
          end
        end
      end

      it "resolves each entity against the aliased dependency" do
        results = FactGraph::Evaluator.evaluate({parent: {age: 40}, kids: [{age: 10}, {age: 50}]}, graph_class:)
        expect(results[:kids][:younger_than_parent]).to eq({0 => true, 1 => false})
      end

      it "reports the unmet aliased dependency under its own module and name" do
        results = FactGraph::Evaluator.evaluate({kids: [{age: 10}]}, graph_class:)
        expect(results[:kids][:younger_than_parent][0].fact_dependency_unmet).to eq({parent: [:age]})
      end
    end

    it "raises when two dependencies share a name" do
      graph_class.class_eval do
        in_module :child do
          fact :clash do
            dependency :age
            dependency :age, from: :parent

            proc { true }
          end
        end
      end
      expect { graph_class.prepare_fact_objects({}) }
        .to raise_error(/:child\/:clash declares dependency name :age twice/)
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
end
