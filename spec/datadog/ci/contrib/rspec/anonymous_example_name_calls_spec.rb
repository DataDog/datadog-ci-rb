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

              name = test_case.fetch("name")
              name = test_case.fetch("frozen_name", name) if frozen_literals

              expect(described_class.call(target)).to eq(name)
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

      name = described_class.call(target)

      expect(Datadog::CI::Utils::TestName.normalize(name)).to eq(expected_name)
    end
  end
  it "does not call numeric key comparison callbacks while computing the name" do
    target = proc { should eq({0 => dynamic_value, 1 => 2}) }
    callbacks = []
    observer = TracePoint.new(:call, :c_call) do |event|
      if [:==, :eql?, :hash].include?(event.method_id) && event.self.equal?(0) &&
          event.path.end_with?("/anonymous_example_name.rb")
        callbacks << event.method_id
      end
    end

    name = observer.enable { described_class.call(target) }

    expect(name).not_to be_nil
    expect(callbacks).to be_empty
  end
  {"rational" => "1r", "complex" => "1i"}.each do |label, literal|
    it "does not hash #{label} keys while computing the name" do
      target = RubyVM::InstructionSequence.compile("proc { should eq({#{literal} => dynamic_value, 2 => 3}) }").eval
      callbacks = []
      observer = TracePoint.new(:call, :c_call) do |event|
        if [:hash, :eql?].include?(event.method_id) &&
            (Rational === event.self || Complex === event.self)
          callbacks << event.method_id
        end
      end

      name = observer.enable { described_class.call(target) }

      expect(name).not_to be_nil
      expect(callbacks).to be_empty
    end
  end
  {"integer" => ["0", Integer], "float" => ["0.0", Float]}.each do |label, (literal, type)|
    it "does not call #{label} class comparison callbacks while computing the name" do
      target = RubyVM::InstructionSequence.compile("proc { should eq({#{literal} => dynamic_value, 2 => 3}) }").eval
      callbacks = []
      observer = TracePoint.new(:call, :c_call) do |event|
        if event.method_id == :=== && event.self.equal?(type) &&
            event.path.end_with?("/anonymous_example_name.rb")
          callbacks << event.method_id
        end
      end

      name = observer.enable { described_class.call(target) }

      expect(name).not_to be_nil
      expect(callbacks).to be_empty
    end
  end
  it "keeps normalized identities distinct when literal hash keys have the same shortened text" do
    prefix = "k" * 80
    names = ["a", "b"].map do |value|
      source = "# frozen_string_literal: true\nproc { should eq({#{(prefix + "B").inspect} => \"z\", #{(prefix + "A").inspect} => #{value.inspect}}) }"
      target = RubyVM::InstructionSequence.compile(source).eval
      name = described_class.call(target)

      expect(name).not_to be_nil
      Datadog::CI::Utils::TestName.normalize(name)
    end

    expect(names.uniq.length).to eq(2)
  end
  [true, false].each do |specialized|
    {"unspecified" => nil, "mutable" => false, "frozen" => true}.each do |mode, frozen_literals|
      it "preserves hash key/value associations with #{mode} literals and specialized instructions #{specialized}" do
        prefix = "k" * 80
        names = [["a", "b"], ["b", "a"]].map do |left, right|
          directive = frozen_literals.nil? ? "" : "# frozen_string_literal: #{frozen_literals}\n"
          source = "#{directive}proc { should eq({#{(prefix + "A").inspect} => #{left.inspect}, #{(prefix + "B").inspect} => #{right.inspect}}) }"
          target = RubyVM::InstructionSequence.compile(source, specialized_instruction: specialized).eval
          name = described_class.call(target)

          expect(name).not_to be_nil
          Datadog::CI::Utils::TestName.normalize(name)
        end

        expect(names.uniq.length).to eq(2)
      end
    end
  end
end
