# frozen_string_literal: true

require "spec_helper"
require "json"
require "datadog/ci/contrib/rspec/anonymous_example_name"

RSpec.describe Datadog::CI::Contrib::RSpec::AnonymousExampleName, "compiled matcher expressions" do
  cases = JSON.parse(File.read(File.expand_path("../../../../support/fixtures/rspec/anonymous_matcher_names.json", __dir__)))
  optimized_constructors = Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("4.0")

  before do
    skip "anonymous example names require Ruby #{described_class::MINIMUM_RUBY_VERSION}+" unless described_class.supported?
  end

  {"unspecified" => nil, "mutable" => false, "frozen" => true}.each do |mode, frozen_literals|
    context "with #{mode} string literals" do
      cases.each do |test_case|
        it "renders #{test_case.fetch("source")}" do
          directive = frozen_literals.nil? ? "" : "# frozen_string_literal: #{frozen_literals}\n"
          source = "#{directive}proc { #{test_case.fetch("source")} }"
          target = RubyVM::InstructionSequence.compile(source).eval
          name = test_case.fetch("name")
          name = test_case.fetch("frozen_name", name) if frozen_literals
          name = test_case.fetch("ruby4_name", name) if optimized_constructors

          expect(described_class.call(target)).to eq(name)
        end
      end
    end
  end
end
