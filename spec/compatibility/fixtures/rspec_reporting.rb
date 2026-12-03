# frozen_string_literal: true

require "bundler/setup"
require "json"
require "socket"
require "rspec/core"
require "rspec/expectations"
require "datadog/ci"

class ReportingFormatter
  RSpec::Core::Formatters.register self, :example_passed, :example_failed, :example_pending

  attr_reader :events

  def initialize(output)
    @events = []
  end

  def example_passed(notification)
    @events << [notification.example.description, "passed"]
  end

  def example_failed(notification)
    @events << [notification.example.description, "failed"]
  end

  def example_pending(notification)
    @events << [notification.example.description, "pending"]
  end
end

mode, report_path, spans_path = ARGV
retrying = %w[recovery retries].include?(mode)
captured_spans = []
RSpec.configuration.add_formatter(ReportingFormatter)
server = TCPServer.new("127.0.0.1", 0)
backend = Thread.new do
  loop do
    client = server.accept
    content_length = 0
    while (line = client.gets) && line != "\r\n"
      content_length = line.split(":", 2).last.to_i if line.downcase.start_with?("content-length:")
    end
    client.read(content_length) if content_length > 0
    body = JSON.generate(data: {attributes: {flaky_test_retries_enabled: true}})
    client.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
    client.close
  end
end

Datadog::Tracing.before_flush do |trace|
  captured_spans.concat(trace.spans)
  nil
end

Datadog.configure do |c|
  c.diagnostics.startup_logs.enabled = false
  c.telemetry.enabled = false
  c.api_key = "test"
  c.ci.enabled = true
  c.ci.agentless_mode_enabled = true
  c.ci.agentless_url = "http://127.0.0.1:#{server.addr[1]}"
  c.ci.itr_enabled = false
  c.ci.git_metadata_upload_enabled = false
  c.ci.retry_failed_tests_enabled = retrying
  c.ci.retry_failed_tests_max_attempts = 2
  c.ci.instrument :rspec
end

attempts = 0
RSpec.describe "reporting" do
  it("passes") { expect(1).to eq(1) }
  it "is pending" do
    pending "not implemented"
    raise "expected pending failure"
  end
  xit("is skipped") { raise "must not run" }

  if mode == "failing"
    it("fails") { raise "expected failure" }
  elsif retrying
    it "recovers" do
      attempts += 1
      raise "retry me" if attempts < 3
    end

    it("keeps failing") { raise "persistent failure" } if mode == "retries"
  end
end

status = RSpec::Core::Runner.run(["--options", File::NULL, "--format", "json", "--out", report_path])
Datadog.shutdown!
backend.kill
server.close
spans = captured_spans.map do |span|
  {
    type: span.type,
    name: span.get_tag("test.name"),
    status: span.get_tag("test.status"),
    retry: span.get_tag("test.is_retry")
  }
end
formatter = RSpec.configuration.formatters.find { |item| item.is_a?(ReportingFormatter) }
File.write(spans_path, JSON.generate(spans: spans, events: formatter.events))
exit status
