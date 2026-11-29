# frozen_string_literal: true

require "msgpack"
require "pp"

require_relative "../../../../../lib/datadog/ci/test_impact_analysis/coverage/event"
require_relative "../../../../../lib/datadog/ci/test_impact_analysis/coverage/line_event"

RSpec.describe Datadog::CI::TestImpactAnalysis::Coverage::LineEvent do
  subject(:event) { described_class.new(test_id: 3, test_suite_id: 2, test_session_id: 1, encoded: encoded) }

  let(:line_files) { Datadog::CI::TestImpactAnalysis::Coverage::LineFiles }
  let(:bitmaps) { {"lib/a.rb" => [0b0000_0110].pack("C"), "lib/b.rb" => [0, 0b1000_0000].pack("C*")} }
  let(:encoded) do
    count, packed = line_files.pack(bitmaps)
    Datadog::CI::TestImpactAnalysis::Coverage::Event.new(
      test_id: "3",
      test_suite_id: "2",
      test_session_id: "1",
      files: line_files.new(count, packed, ["spec/a_spec.rb"], bitmaps.keys)
    ).to_msgpack.to_s
  end

  it "reports its ids as strings" do
    expect([event.test_id, event.test_suite_id, event.test_session_id]).to eq(%w[3 2 1])
  end

  it "is valid" do
    expect(event).to be_valid
  end

  it "appends its packed bytes to a packer as they are" do
    packer = MessagePack::Packer.new
    packer.write_array_header(1)
    event.to_msgpack(packer)

    expect(packer.to_s).to eq("\x91".b + encoded)
    expect(event.to_msgpack.to_s).to eq(encoded)
  end

  it "reads its executed lines by file, with true for a file without lines" do
    expect(event.inspect_coverage).to eq("lib/a.rb" => [1, 2], "lib/b.rb" => [15], "spec/a_spec.rb" => true)
  end

  it "prints its ids and files" do
    expect(event.to_s).to eq(
      "Coverage::LineEvent[test_id=3, test_suite_id=2, test_session_id=1, coverage=#{event.inspect_coverage}]"
    )
    expect(event.pretty_inspect).to include("Test ID: 3", "Test Suite ID: 2", "Test Session ID: 1", "lib/a.rb", "spec/a_spec.rb")
  end
end
