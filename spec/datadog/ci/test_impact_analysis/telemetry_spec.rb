# frozen_string_literal: true

require "json"

require_relative "../../../../lib/datadog/ci/test_impact_analysis/telemetry"

RSpec.describe Datadog::CI::TestImpactAnalysis::Telemetry do
  describe "coverage counts" do
    include_context "Telemetry spy"

    def test_with_framework(framework)
      Datadog::Tracing::SpanOperation.new(
        "test",
        type: Datadog::CI::Ext::AppTypes::TYPE_TEST,
        tags: {Datadog::CI::Ext::Test::TAG_FRAMEWORK => framework}
      )
    end

    def tags_for_framework(framework)
      {
        Datadog::CI::Ext::Telemetry::TAG_TEST_FRAMEWORK => framework,
        Datadog::CI::Ext::Telemetry::TAG_LIBRARY => Datadog::CI::Ext::Telemetry::Library::CUSTOM
      }
    end

    let(:rspec_test) { test_with_framework("rspec") }
    let(:minitest_test) { test_with_framework("minitest") }

    it "sends nothing while the tests run" do
      described_class.code_coverage_started(rspec_test)
      described_class.code_coverage_finished(rspec_test)
      described_class.code_coverage_is_empty

      expect(@metrics[:inc]).to be_empty
    end

    it "sends each count once, summed per metric and tags" do
      2.times { described_class.code_coverage_started(rspec_test) }
      described_class.code_coverage_started(minitest_test)
      described_class.code_coverage_started(rspec_test)
      described_class.code_coverage_finished(rspec_test)
      3.times { described_class.code_coverage_is_empty }

      described_class.send_session_counts

      expect(@metrics[:inc]).to contain_exactly(
        SpiedMetric.new(Datadog::CI::Ext::Telemetry::METRIC_CODE_COVERAGE_STARTED, 3, tags_for_framework("rspec")),
        SpiedMetric.new(Datadog::CI::Ext::Telemetry::METRIC_CODE_COVERAGE_STARTED, 1, tags_for_framework("minitest")),
        SpiedMetric.new(Datadog::CI::Ext::Telemetry::METRIC_CODE_COVERAGE_FINISHED, 1, tags_for_framework("rspec")),
        SpiedMetric.new(Datadog::CI::Ext::Telemetry::METRIC_CODE_COVERAGE_IS_EMPTY, 3, {})
      )
    end

    it "counts from zero after sending" do
      described_class.code_coverage_started(rspec_test)
      described_class.send_session_counts
      reset_telemetry_spy!

      described_class.send_session_counts

      expect(@metrics[:inc]).to be_empty
    end

    it "sends from a forked child only what the child counted" do
      described_class.code_coverage_started(rspec_test)

      reader, writer = IO.pipe
      child = fork do
        reader.close
        described_class.code_coverage_finished(rspec_test)
        described_class.send_session_counts
        writer.write(JSON.generate(@metrics[:inc].map(&:to_a)))
        writer.close
        exit!(0)
      end
      writer.close
      sent_by_child = JSON.parse(reader.read)
      reader.close
      Process.wait(child)

      described_class.send_session_counts

      expect(sent_by_child).to eq(
        [[Datadog::CI::Ext::Telemetry::METRIC_CODE_COVERAGE_FINISHED, 1, tags_for_framework("rspec")]]
      )
      expect(@metrics[:inc]).to eq(
        [SpiedMetric.new(Datadog::CI::Ext::Telemetry::METRIC_CODE_COVERAGE_STARTED, 1, tags_for_framework("rspec"))]
      )
    end
  end

  describe ".tags_for_test" do
    def test_with_framework(framework)
      Datadog::Tracing::SpanOperation.new(
        "test",
        type: Datadog::CI::Ext::AppTypes::TYPE_TEST,
        tags: {Datadog::CI::Ext::Test::TAG_FRAMEWORK => framework}
      )
    end

    it "reuses the tags while the framework stays the same" do
      tags = described_class.tags_for_test(test_with_framework("minitest"))

      expect(described_class.tags_for_test(test_with_framework("minitest"))).to equal(tags)
    end

    it "builds new tags when the framework changes" do
      described_class.tags_for_test(test_with_framework("minitest"))

      expect(described_class.tags_for_test(test_with_framework("rspec"))).to eq(
        Datadog::CI::Ext::Telemetry::TAG_TEST_FRAMEWORK => "rspec",
        Datadog::CI::Ext::Telemetry::TAG_LIBRARY => Datadog::CI::Ext::Telemetry::Library::CUSTOM
      )
    end
  end

  describe ".code_coverage_files" do
    subject(:code_coverage_files) { described_class.code_coverage_files(count) }

    let(:count) { 42 }

    before do
      expect(Datadog::CI::Utils::Telemetry).to receive(:distribution)
        .with(Datadog::CI::Ext::Telemetry::METRIC_CODE_COVERAGE_FILES, count.to_f)
    end

    it { code_coverage_files }
  end

  describe ".itr_skipped" do
    subject(:itr_skipped) { described_class.itr_skipped }

    before do
      expect(Datadog::CI::Utils::Telemetry).to receive(:inc)
        .with(Datadog::CI::Ext::Telemetry::METRIC_ITR_SKIPPED, 1, expected_tags)
    end

    let(:expected_tags) do
      {
        Datadog::CI::Ext::Telemetry::TAG_EVENT_TYPE => Datadog::CI::Ext::Telemetry::EventType::TEST
      }
    end

    it { itr_skipped }
  end
end
