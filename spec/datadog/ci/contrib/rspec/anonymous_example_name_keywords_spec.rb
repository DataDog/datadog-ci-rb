# frozen_string_literal: true

require "spec_helper"
require "json"
require "datadog/ci/contrib/rspec/anonymous_example_name"

RSpec.describe Datadog::CI::Contrib::RSpec::AnonymousExampleName, "compiled keyword expressions" do
  cases = JSON.parse(File.read(File.expand_path("../../../../support/fixtures/rspec/anonymous_keyword_matcher_names.json", __dir__)))

  before do
    skip "anonymous example names require Ruby #{described_class::MINIMUM_RUBY_VERSION}+" unless described_class.supported?
  end

  [true, false].each do |specialized|
    context "with specialized instructions #{specialized}" do
      {"unspecified" => nil, "mutable" => false, "frozen" => true}.each do |mode, frozen_literals|
        context "with #{mode} string literals" do
          cases.each do |test_case|
            it "renders #{test_case.fetch("source")}" do
              directive = frozen_literals.nil? ? "" : "# frozen_string_literal: #{frozen_literals}\n"
              source = "#{directive}proc { #{test_case.fetch("source")} }"
              target = RubyVM::InstructionSequence.compile(source, specialized_instruction: specialized).eval

              expect(described_class.call(target)).to eq(test_case.fetch("name"))
            end
          end
        end
      end
    end
  end

  it "does not execute keyword helper calls while computing the name" do
    expect(self).not_to receive(:keyword_value)

    target = proc { should eq({left: 0, right: keyword_value(0, option: keyword_value(0, option: 0))}) }

    expect(described_class.call(target)).to be_nil
  end
end
