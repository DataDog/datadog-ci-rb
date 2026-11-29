# frozen_string_literal: true

# Run by line_coverage_spec.rb from a copy outside the repository root, with RUBYOPT unset, so
# that the collector starts outside repository code, as it does from datadog/ci/auto_instrument
# in RUBYOPT, and no repository Ruby file loads unless a step requires one. Runs the steps given
# after the arguments, then prints JSON: after each step, which call prepared the collector and
# what the latest start did about the code loaded before it; the lines of the test and the
# lines outside tests, as base64 bitmaps by file.
require "json"
require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"

collector = Datadog::CI::TestImpactAnalysis::Coverage::LineCollector
root, directory, record_prefix, *steps = ARGV
serial = nil
output = {"states" => [], "coverage" => nil, "shared" => nil}
steps.each do |step|
  case step
  when "idle"
    nil
  when "start"
    collector.start(root, [])
  when "require_loaded", "require_later", "require_starts"
    require File.join(directory, "#{step.delete_prefix("require_")}.rb")
  when "open"
    serial = collector.open_context
    Fiber[collector::CONTEXT_KEY] = serial
  when "run_loaded"
    Object.const_get(:DiscoveryLoaded).run
  when "run_later"
    Object.const_get(:DiscoveryLater).run
  when "coverage"
    output["coverage"] = [collector.coverage(serial, [])[1]].pack("m0")
  when "shared"
    output["shared"] = collector.shared.transform_values do |bitmaps|
      bitmaps.transform_values { |bitmap| [bitmap].pack("m0") }
    end
  when "record"
    collector.write_record_at_exit(record_prefix, serial || 0, false)
  when "stop"
    collector.stop
  when "gc"
    GC.start
    GC.compact if GC.respond_to?(:compact)
  else
    raise ArgumentError, "unknown step #{step}"
  end
  output["states"] << [step, *collector.stats.values_at(:prepared_by, :discovery)]
end
puts JSON.generate(output)
