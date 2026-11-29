# frozen_string_literal: true

# Run by line_coverage_spec.rb in a child process, so that YJIT stays off in the spec process.
# The third argument says when YJIT turns on: "off" (never), "start" (Ruby started with --yjit)
# or "enable" (Ruby started with --yjit-disable; the script turns YJIT on after the first test,
# before ten more files load). Prints the lines of both tests, the collector's route before and
# after those loads, how many TracePoints it had enabled before them and how many during them,
# and how many times the loads made YJIT throw away all its code (nil where Ruby does not count
# it).
require "json"
require "datadog/ci/test_impact_analysis/coverage/line_coverage"
require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"

coverage = Datadog::CI::TestImpactAnalysis::Coverage
root, directory, yjit = ARGV

load_file = lambda do |index|
  path = File.join(directory, "route_#{index}.rb")
  File.write(path, <<~RUBY)
    module YjitRoute#{index}
      def self.run(x)
        y = x * 2
        [1, 2].map do |v|
          v + y
        end
      end
    end
  RUBY
  load path
end

record_test = lambda do |line_coverage, id, file_count|
  line_coverage.start_test(id)
  file_count.times { |index| Object.const_get("YjitRoute#{index}").run(index) }
  _count, packed = line_coverage.finish_test(id, [])
  coverage::LineFiles.unpack(packed).transform_values { |bitmap| coverage::LineFiles.lines(bitmap) }
end

route = lambda { coverage::LineCollector.stats.values_at(:start_mode, :fallback_reason) }
trace_points = lambda { coverage::LineCollector.stats.fetch(:local_trap_points) }

full_invalidations = lambda do
  RubyVM::YJIT.runtime_stats&.fetch(:invalidate_everything, nil) if RubyVM::YJIT.enabled?
end

line_coverage = coverage::LineCoverage.start(root: root, ignored_paths: [])
load_file.call(0)
first_test = record_test.call(line_coverage, 1, 1)
route_before = route.call
trace_points_before = trace_points.call
RubyVM::YJIT.enable(stats: :quiet) if yjit == "enable"
invalidations_before = full_invalidations.call
(1..10).each { |index| load_file.call(index) }
invalidations_after = full_invalidations.call
trace_points_after = trace_points.call
second_test = record_test.call(line_coverage, 2, 11)

puts JSON.generate(
  "tests" => [first_test, second_test],
  "route before" => route_before,
  "route after" => route.call,
  "TracePoints before the loads" => trace_points_before,
  "TracePoints during the loads" => trace_points_after - trace_points_before,
  "full invalidations during the loads" =>
    (invalidations_after - invalidations_before if invalidations_before && invalidations_after)
)
