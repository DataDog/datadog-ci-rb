# frozen_string_literal: true

require_relative "../ext/telemetry"
require_relative "../ext/test"
require_relative "../utils/telemetry"

module Datadog
  module CI
    module TestImpactAnalysis
      # Telemetry for test impact analysis component
      module Telemetry
        # The coverage counts are summed in the process and sent when the component shuts down: sending each one
        # builds a metric object and takes the telemetry lock, on every test.
        @session_counts_mutex = Mutex.new
        @session_counts = {}
        @session_counts_pid = Process.pid

        def self.code_coverage_started(test)
          count_in_session(Ext::Telemetry::METRIC_CODE_COVERAGE_STARTED, tags_for_test(test))
        end

        def self.code_coverage_finished(test)
          count_in_session(Ext::Telemetry::METRIC_CODE_COVERAGE_FINISHED, tags_for_test(test))
        end

        def self.code_coverage_is_empty
          count_in_session(Ext::Telemetry::METRIC_CODE_COVERAGE_IS_EMPTY, Utils::Telemetry::NO_TAGS)
        end

        # Sends the coverage counts summed since the process started, forked or last sent them.
        def self.send_session_counts
          counts = @session_counts_mutex.synchronize do
            forget_counts_of_parent_process
            taken = @session_counts
            @session_counts = {}
            taken
          end

          counts.each do |metric_name, count_by_tags|
            count_by_tags.each { |tags, count| Utils::Telemetry.inc(metric_name, count, tags) }
          end
        end

        def self.code_coverage_files(count)
          Utils::Telemetry.distribution(Ext::Telemetry::METRIC_CODE_COVERAGE_FILES, count.to_f)
        end

        def self.itr_skipped
          Utils::Telemetry.inc(Ext::Telemetry::METRIC_ITR_SKIPPED, 1, tags_for_itr_metrics)
        end

        # Every test takes these tags twice, and their framework seldom changes, so the last ones are reused.
        def self.tags_for_test(test)
          framework = test.get_tag(Ext::Test::TAG_FRAMEWORK)
          tags = @tags_for_last_framework
          return tags if tags && tags[Ext::Telemetry::TAG_TEST_FRAMEWORK] == framework

          @tags_for_last_framework = {
            Ext::Telemetry::TAG_TEST_FRAMEWORK => framework,
            Ext::Telemetry::TAG_LIBRARY => Ext::Telemetry::Library::CUSTOM
          }.freeze
        end

        def self.tags_for_itr_metrics
          {
            Ext::Telemetry::TAG_EVENT_TYPE => Ext::Telemetry::EventType::TEST
          }
        end

        def self.count_in_session(metric_name, tags)
          @session_counts_mutex.synchronize do
            forget_counts_of_parent_process
            count_by_tags = (@session_counts[metric_name] ||= {})
            count_by_tags[tags] = count_by_tags.fetch(tags, 0) + 1
          end
        end

        # A forked child counts from zero, as the telemetry component does: its parent sends what it counted.
        def self.forget_counts_of_parent_process
          pid = Process.pid
          return if pid == @session_counts_pid

          @session_counts_pid = pid
          @session_counts = {}
        end

        private_class_method :count_in_session, :forget_counts_of_parent_process
      end
    end
  end
end
