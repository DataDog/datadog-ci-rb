# frozen_string_literal: true

require "spec_helper"
require "json"
require "datadog/ci/contrib/rspec/anonymous_example_name"
require "datadog/ci/utils/test_name"

RSpec.describe Datadog::CI::Contrib::RSpec::AnonymousExampleName, "compiled call expressions" do
  cases = JSON.parse(File.read(File.expand_path("../../../../support/fixtures/rspec/anonymous_call_matcher_names.json", __dir__)))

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

  it "does not execute helpers or passed blocks while computing the name" do
    expect(self).not_to receive(:call_value)
    expect(self).not_to receive(:block_value)

    target = proc { should eq(call_value(0, &block_value)) }

    expect(described_class.call(target)).to be_nil
  end
  {
    "should eq([Object.new])" => "is expected to eq ARRAY",
    "should eq([self])" => "is expected to eq ARRAY",
    "should eq([[1]])" => 'is expected to eq ["ARRAY"]',
    'should eq("[Object]")' => 'is expected to eq "[Object]"',
    "should match(/[Object]/)" => "is expected to match /[Object]/"
  }.each do |source, expected_name|
    it "preserves array normalization for #{source}" do
      target = RubyVM::InstructionSequence.compile("proc { #{source} }").eval

      name = described_class.call(target, normalize_arrays: true)

      expect(Datadog::CI::Utils::TestName.normalize(name)).to eq(expected_name)
    end
  end
end
