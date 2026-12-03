# frozen_string_literal: true

require "json"
require "open3"
require "tmpdir"

RSpec.describe "RSpec reporting compatibility" do
  {"passing" => [0, 3, 0], "failing" => [1, 4, 1], "recovery" => [0, 4, 0], "retries" => [1, 5, 1]}.each do |mode, (exit_code, count, failures)|
    it "reports #{mode} examples once and preserves the command outcome" do
      Dir.mktmpdir("rspec-reporting") do |dir|
        report_path = File.join(dir, "report.json")
        spans_path = File.join(dir, "spans.json")
        stdout, stderr, status = Open3.capture3(
          RbConfig.ruby, File.expand_path("fixtures/rspec_reporting.rb", __dir__), mode, report_path, spans_path
        )
        report = File.exist?(report_path) ? JSON.parse(File.read(report_path)) : {}
        diagnostics = "#{stdout}\n#{stderr}\n#{JSON.pretty_generate(report)}"
        expect(status.exitstatus).to eq(exit_code), diagnostics
        expect(File.exist?(spans_path)).to eq(true), diagnostics

        attempts = {"recovery" => 6, "retries" => 9}.fetch(mode, count)
        expect(report.fetch("summary").values_at("example_count", "failure_count", "pending_count")).to eq([attempts, failures, 2]), diagnostics
        expect(report.fetch("examples").map { |example| example.fetch("description") }.uniq.size).to eq(count)

        data = JSON.parse(File.read(spans_path))
        events = data.fetch("events")
        expect(events.size).to eq(count)
        expect(events.map(&:first).uniq.size).to eq(count)
        expect(events.count { |_, status| status == "failed" }).to eq(failures)
        expect(events.count { |_, status| status == "pending" }).to eq(2)

        spans = data.fetch("spans")
        tests = spans.select { |span| span["type"] == "test" }
        expect(tests.select { |span| span["name"] == "passes" }.map { |span| span["status"] }).to eq(["pass"])
        ["is pending", "is skipped"].each do |name|
          expect(tests.select { |span| span["name"] == name }.map { |span| span["status"] }).to eq(["skip"])
        end
        if mode == "failing"
          expect(tests.select { |span| span["name"] == "fails" }.map { |span| span["status"] }).to eq(["fail"])
        elsif %w[recovery retries].include?(mode)
          expect(tests.select { |span| span["name"] == "recovers" }.map { |span| span["status"] }).to eq(["fail", "fail", "pass"])
          if mode == "retries"
            expect(tests.select { |span| span["name"] == "keeps failing" }.map { |span| span["status"] }).to eq(["fail", "fail", "fail"])
          end
          expect(tests.count { |span| span["retry"] == "true" }).to eq((mode == "retries") ? 4 : 2)
        end
        expect(tests.size).to eq(attempts)
        expect(spans.select { |span| span["type"] == "test_session_end" }.map { |span| span["status"] }).to eq([exit_code.zero? ? "pass" : "fail"])
      end
    end
  end
end
