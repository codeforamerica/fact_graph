def bad_fact_matcher
  have_attributes(
    fact_bad_inputs: anything,
    fact_dependency_unmet: anything
  )
end

RSpec.describe "Entity Facts" do
  before do
    load "spec/fixtures/entities.rb"
  end

  let(:results) { FactGraph::Evaluator.evaluate(input, graph_class: ApplicantFacts) }

  context "with no entities in input" do
    let(:input) { {} }

    it "returns no values for per_entity facts, but does add a hash for the module despite containing no facts" do
      expected_output = {num_eligible_applicants: 0, total_applicant_income: 0}
      expect(results[:applicant_facts]).to eq(expected_output)
    end
  end

  context "with complete entities in input" do
    let(:input) {
      {
        applicants: [
          {
            income: 48,
            age: 101
          },
          {
            income: 380,
            age: 46
          }
        ]
      }
    }

    it "returns a value for all entities" do
      expected_output = {
        income: {0 => 48, 1 => 380},
        age: {0 => 101, 1 => 46},
        eligible: {0 => true, 1 => false},
        num_eligible_applicants: 1,
        total_applicant_income: 428
      }
      expect(results[:applicant_facts]).to eq(expected_output)
    end

    describe "FactGraph.entity_map" do
      it "returns an entity map that includes a correct map of entity names and ids" do
        expect(ApplicantFacts.entity_map(input)).to eq({applicants: [0, 1]})
      end
    end
  end

  context "with incomplete entities in input that can all still have eligibility evaluated" do
    let(:input) {
      {
        applicants: [
          {
            income: 99
          },
          {
            age: 101
          }
        ]
      }
    }

    it "returns a value for all entities" do
      expected_output = {
        income: {0 => 99, 1 => bad_fact_matcher},
        age: {0 => bad_fact_matcher, 1 => 101},
        eligible: {0 => true, 1 => true},
        num_eligible_applicants: 2,
        total_applicant_income: 99
      }
      expect(results[:applicant_facts]).to match(expected_output)
    end
  end

  describe "fact objects" do
    let(:input) { {applicants: [{income: 1}, {income: 2}]} }

    it "builds one Fact per definition, per-entity or not" do
      graph = ApplicantFacts.prepare_fact_objects
      expect(graph[:applicant_facts].values).to all(be_a(FactGraph::Fact))
    end

    it "leaves the graph's fact definitions unchanged" do
      results
      expect(ApplicantFacts.graph_registry.flat_map(&:keys)).not_to include(:entity_id)
    end

    it "freezes each fact definition" do
      expect { ApplicantFacts.graph_registry.first[:entity_id] = 1 }.to raise_error(FrozenError)
    end

    it "finds per-entity facts in graph queries" do
      expect(FactGraph::Evaluator.facts_using_input([:income], graph_class: ApplicantFacts).map(&:name)).to eq [:income]
      expect(FactGraph::Evaluator.facts_with_dependency(:applicant_facts, :income, graph_class: ApplicantFacts).map(&:name))
        .to contain_exactly(:eligible, :total_applicant_income)
      expect(FactGraph::Evaluator.facts_using_input([:income], graph_class: ApplicantFacts, module_filter: [:other])).to eq []
    end
  end

  describe "aggregate facts dependency filtering" do
    context "when all dependency facts have good values" do
      let(:input) { {applicants: [{income: 99}, {income: 101}]} }
      it "aggregates all dependencies successfully" do
        expect(results[:applicant_facts][:total_applicant_income]).to eq 200
      end
    end

    context "when some dependency facts have bad values" do
      let(:input) { {applicants: [{income: 99}, {age: 101}]} }
      it "aggregates only the good dependencies" do
        expect(results[:applicant_facts][:total_applicant_income]).to eq 99
      end
    end
  end
end
