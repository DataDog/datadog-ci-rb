# frozen_string_literal: true

require "pp"

require "datadog/core/telemetry/logging"

require_relative "../ext/test"
require_relative "../ext/telemetry"

require_relative "../async_writer"
require_relative "../contrib/instrumentation"
require_relative "../git/cli"
require_relative "../git/local_repository"

require_relative "../source_code/static_dependencies"

require_relative "../utils/bundle"
require_relative "../utils/parsing"
require_relative "../utils/stateful"
require_relative "../utils/telemetry"

require_relative "coverage/event"
require_relative "coverage/files"
require_relative "coverage/line_coverage"
require_relative "coverage/line_event"
require_relative "coverage/line_files"
require_relative "coverage/opened_files_collector"
require_relative "coverage/shared_event"
require_relative "coverage/transport"
require_relative "skippable"
require_relative "telemetry"

module Datadog
  module CI
    module TestImpactAnalysis
      # Test Impact Analysis implementation
      # Integrates with backend to provide test impact analysis data and
      # skip tests that are not impacted by the changes
      class Component
        include Datadog::CI::Utils::Stateful

        FILE_STORAGE_KEY = "test_impact_analysis_component_state"

        NO_OPENED_FILES = {}.freeze
        NO_CONTEXT_IDS = [].freeze

        # With the suffix, Ruby finds the extension among the loaded features. Without it, Ruby
        # reads the version's dots as an unknown file extension and searches the load path again.
        NATIVE_EXTENSION = "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}.so"

        attr_reader :correlation_id, :skippable_tests, :skippable_suites, :enabled, :test_skipping_enabled,
          :code_coverage_enabled, :test_skipping_mode

        # Starts per-test line coverage before Datadog is configured, so that it sees the
        # code that runs before a test framework loads, such as the initialisers of the
        # files that a test helper requires. Building the component takes the collector
        # over, or stops it.
        #
        # It runs in every process that loads auto instrumentation, whether or not the
        # process runs tests, so it finds the repository root without running git and
        # loads nothing that the process has not loaded, Bundler included.
        def self.start_line_coverage_before_configure(settings)
          return unless settings.ci.tia_line_coverage_enabled && settings.ci.itr_enabled
          return unless defined?(::Bundler)

          root = Git::CLI.find_git_directory(Dir.pwd)
          return unless File.exist?(File.join(root, ".git"))

          require NATIVE_EXTENSION
          return unless Coverage::LineCoverage.supported?

          Coverage::LineCoverage.start(
            root: File.realpath(root),
            ignored_paths: Coverage::LineCoverage.ignored_paths(Utils::Bundle.location(root))
          )
          nil
        rescue LoadError, StandardError => e
          Datadog.logger.debug { "Per-test line coverage did not start before configuration: #{e.class}: #{e.message}" }
          nil
        end

        def self.build(api:, discard_traces:, dd_env:, **options)
          coverage_writer = unless api.nil? || discard_traces
            AsyncWriter.new(transport: Coverage::Transport.new(api: api))
          end

          new(api: api, coverage_writer: coverage_writer, dd_env: dd_env, **options)
        end

        def initialize(
          dd_env:,
          config_tags: {},
          api: nil,
          coverage_writer: nil,
          enabled: false,
          test_skipping_mode: Ext::Test::TIATestSkippingMode::TEST,
          bundle_location: nil,
          use_single_threaded_coverage: false,
          use_allocation_tracing: true,
          static_dependencies_tracking_enabled: false,
          opened_files_coverage_enabled: true,
          line_coverage_enabled: false
        )
          @enabled = enabled
          @api = api
          @dd_env = dd_env
          @config_tags = config_tags || {}
          @test_skipping_mode = test_skipping_mode

          @bundle_location = if bundle_location && !File.absolute_path?(bundle_location)
            File.join(Git::LocalRepository.root, bundle_location)
          else
            bundle_location
          end
          @use_single_threaded_coverage = use_single_threaded_coverage
          @use_allocation_tracing = use_allocation_tracing
          @static_dependencies_tracking_enabled = static_dependencies_tracking_enabled
          @opened_files_coverage_enabled = opened_files_coverage_enabled

          @test_skipping_enabled = false
          @code_coverage_enabled = false

          @coverage_writer = coverage_writer

          @correlation_id = nil
          @skippable_tests = Set.new
          @skippable_suites = Set.new

          @mutex = Mutex.new

          # Context coverage: stores coverage collected during before(:context)/before(:all) hooks
          # keyed by context_id (e.g., RSpec scoped_id for example groups)
          # Only used when use_single_threaded_coverage is false (multi-threaded mode)
          @context_coverages = {}
          @context_coverages_mutex = Mutex.new

          # Files opened by tests whose framework integration writes their line coverage
          # after the test span finishes, keyed by test span ID
          @opened_files_until_close = {}
          @opened_files_until_close_mutex = Mutex.new

          # Currently active context ID for context coverage collection
          @current_context_id = nil
          @current_context_id_mutex = Mutex.new

          # Line coverage starts here, before the library settings say at test session start
          # whether to collect coverage: by then the code the suite loaded has already run
          # its initialisers.
          @line_coverage = if @enabled && line_coverage_enabled
            start_line_coverage
          else
            # A previous configuration may have started the collector.
            Coverage::LineCoverage.stop_collector
            nil
          end
          @line_coverage_test_session_id = nil

          Datadog.logger.debug("TestImpactAnalysis initialized with enabled: #{@enabled}")
        end

        def configure(remote_configuration, test_session)
          return unless enabled?

          Datadog.logger.debug("Configuring TestImpactAnalysis with remote configuration: #{remote_configuration}")

          @enabled = remote_configuration.itr_enabled?
          @test_skipping_enabled = @enabled && remote_configuration.tests_skipping_enabled?
          @code_coverage_enabled = @enabled && remote_configuration.code_coverage_enabled?

          test_session.set_internal_tag(Ext::Test::TAG_ITR_TEST_SKIPPING_ENABLED, @test_skipping_enabled)
          test_session.set_internal_tag(Ext::Test::TAG_CODE_COVERAGE_ENABLED, @code_coverage_enabled)
          test_session.set_internal_tag(Ext::Test::TAG_ITR_TEST_SKIPPING_TYPE, @test_skipping_mode)

          configure_line_coverage(test_session)

          if @code_coverage_enabled
            if @line_coverage
              start_opened_files_collector
            elsif load_datadog_cov!
              populate_static_dependencies_map!
              start_opened_files_collector
            end
          end

          # Load external cache or component state first, and if successful, skip fetching skippable tests
          if skipping_tests? || skipping_suites?
            return if load_component_state

            fetch_skippables(test_session)
            store_component_state if test_session.distributed
          end

          Datadog.logger.debug("Configured TestImpactAnalysis with enabled: #{@enabled}, skipping_tests: #{@test_skipping_enabled}, code_coverage: #{@code_coverage_enabled}")
        end

        def enabled?
          @enabled
        end

        def skipping_tests?
          @test_skipping_enabled && test_skipping_mode?
        end

        def skipping_suites?
          @test_skipping_enabled && suite_skipping_mode?
        end

        def test_skipping_mode?
          @test_skipping_mode == Ext::Test::TIATestSkippingMode::TEST
        end

        def suite_skipping_mode?
          @test_skipping_mode == Ext::Test::TIATestSkippingMode::SUITE
        end

        def code_coverage?
          @code_coverage_enabled
        end

        def opened_files_coverage?
          @opened_files_coverage_enabled && code_coverage?
        end

        def record_file_dependency(file)
          @opened_files_collector&.record(file) if code_coverage?
        end

        # Starts coverage collection.
        # This is a low-level method that starts both collectors. Line coverage replaces
        # the native file-level collector, so with line coverage only the opened files
        # collector starts.
        #
        # @return [void]
        def start_coverage
          return if !enabled? || !code_coverage?

          coverage_collector&.start if @line_coverage.nil?
          @opened_files_collector&.start
        end

        # Stops coverage collection and returns raw coverage data.
        # This is a low-level method that stops both collectors.
        #
        # @return [Hash, nil] Raw coverage data or nil
        def stop_coverage
          return if !enabled? || !code_coverage?

          coverage = coverage_collector&.stop if @line_coverage.nil?
          files = @opened_files_collector&.stop
          return coverage if files.nil? || files.empty?

          (coverage || {}).merge!(files)
        end

        # Called when a test context (e.g., RSpec example group with before(:context)) starts.
        # Starts collecting coverage that will be merged into all tests within this context.
        #
        # @param context_id [String] A stable identifier for the context (e.g., RSpec scoped_id)
        # @return [void]
        def on_test_context_started(context_id)
          return unless context_coverage_enabled?

          @line_coverage&.start_fixture(context_id)
          # File-level coverage has no context coverage in single-threaded mode.
          return if @use_single_threaded_coverage

          # Stop and store any existing context coverage before starting new one.
          # This ensures that outer context coverage is preserved when nested contexts start.
          stop_context_coverage_and_store

          Datadog.logger.debug { "Starting context coverage collection for context [#{context_id}]" }

          # Store the context_id we're collecting for
          @current_context_id_mutex.synchronize do
            @current_context_id = context_id
          end

          start_coverage
        end

        # Called when a test starts within a context. This method:
        # 1. Stops any in-progress context coverage collection and stores it
        # 2. Starts coverage collection for the test itself
        #
        # @param test [Datadog::CI::Test] The test that is starting
        # @return [void]
        def on_test_started(test)
          inherit_suite_impacted_files(test) if test_skipping_mode?

          return if !enabled? || !code_coverage?
          return if suite_skipping_mode?

          # Stop any in-progress context coverage and store it
          stop_context_coverage_and_store

          Telemetry.code_coverage_started(test)
          @line_coverage&.start_test(test.id)

          Datadog.logger.debug do
            "Starting test coverage for [#{test.name}] with context chain: #{(test.context_ids || []).inspect}"
          end

          start_coverage
        end

        # Called when a test finishes. This method:
        # 1. Stops test coverage collection
        # 2. Merges context coverage from all relevant contexts
        # 3. Writes the combined coverage event
        # 4. Records ITR statistics if test was skipped by TIA
        #
        # @param test [Datadog::CI::Test] The test that finished
        # @param context [Datadog::CI::TestTracing::Context] The test tracing context for ITR stats
        # @return [Datadog::CI::TestImpactAnalysis::Coverage::Event, nil] The coverage event or nil
        def on_test_finished(test, context)
          return unless enabled?

          if suite_skipping_mode?
            test.test_suite&.add_impacted_files(test.lock_custom_impacted_files)
            return
          end

          # Handle ITR statistics
          if test.skipped_by_test_impact_analysis?
            Telemetry.itr_skipped

            context.incr_tests_skipped_by_tia_count
            test.test_suite&.incr_tests_skipped_by_tia_count
          end

          # Handle code coverage
          return unless code_coverage?
          Telemetry.code_coverage_finished(test)

          line_coverage = @line_coverage
          if line_coverage
            opened_files = stop_coverage
            context_ids = test.context_ids
            if context_ids && !context_ids.empty?
              opened_files ||= {}
              merge_context_coverages_into_test(opened_files, context_ids)
            end
            opened_files ||= NO_OPENED_FILES
            if test.line_coverage_closed_by_integration?
              keep_opened_files_until_close(test, opened_files)
              return
            end

            return write_line_coverage_event(test, line_coverage, opened_files)
          end

          coverage = stop_coverage

          # if test was skipped, we discard coverage data
          return if test.skipped?
          coverage ||= {}

          # Merge context coverage from all relevant contexts
          context_ids = test.context_ids || []
          merge_context_coverages_into_test(coverage, context_ids)

          write_coverage_event(
            test_id: test.id.to_s,
            test_suite_id: test.test_suite_id.to_s,
            test_session_id: test.test_session_id.to_s,
            source_file: test.source_file,
            coverage: coverage,
            custom_impacted_files: test.lock_custom_impacted_files
          )
        end

        # Writes the line coverage of a test marked with
        # Test#line_coverage_closed_by_integration! once the test's code has run.
        #
        # @param test [Datadog::CI::Test] The test, after its span finished
        # @return [Datadog::CI::TestImpactAnalysis::Coverage::Event, Datadog::CI::TestImpactAnalysis::Coverage::LineEvent, nil]
        #   The coverage event or nil
        def close_line_coverage(test)
          # Only this test's thread stores its files, before it closes, so an empty store has none of them.
          opened_files = unless @opened_files_until_close.empty?
            @opened_files_until_close_mutex.synchronize { @opened_files_until_close.delete(test.id) }
          end
          line_coverage = @line_coverage
          return if line_coverage.nil? || !enabled? || !code_coverage?

          write_line_coverage_event(test, line_coverage, opened_files || NO_OPENED_FILES)
        end

        # Clears stored context coverage for a specific context.
        # Should be called when a context finishes (e.g., after(:context) completes).
        #
        # @param context_id [String] The context ID to clear
        # @return [void]
        def clear_context_coverage(context_id)
          return unless context_coverage_enabled?

          @line_coverage&.release_fixture(context_id)

          @current_context_id_mutex.synchronize do
            if @current_context_id == context_id
              # A skipped or failed before(:context) hook may leave collection active.
              stop_coverage
              @current_context_id = nil
            end
          end

          @context_coverages_mutex.synchronize do
            @context_coverages.delete(context_id)

            Datadog.logger.debug { "Cleared context coverage for [#{context_id}]" }
          end
        end

        # Returns whether context coverage collection is enabled.
        # Context coverage is disabled in single-threaded mode, which line coverage ignores.
        #
        # @return [Boolean]
        def context_coverage_enabled?
          enabled? && code_coverage? && !suite_skipping_mode? && (!@line_coverage.nil? || !@use_single_threaded_coverage)
        end

        def skippable?(datadog_test_id)
          return false if !enabled? || !skipping_tests?

          @mutex.synchronize { @skippable_tests.include?(datadog_test_id) }
        end

        def skippable_suite?(test_suite_name)
          return false if !enabled? || !skipping_suites?

          @mutex.synchronize { @skippable_suites.include?(test_suite_name) }
        end

        def mark_if_skippable(test)
          return if !enabled? || !skipping_tests?

          if skippable?(test.datadog_test_id) && !test.should_retry_attempt_to_fix?
            test.set_internal_tag(Ext::Test::TAG_ITR_SKIPPED_BY_ITR, "true")

            Datadog.logger.debug { "Marked test as skippable: #{test.datadog_test_id}" }
          else
            Datadog.logger.debug { "Test is not skippable: #{test.datadog_test_id}" }
          end
        end

        def mark_if_suite_skippable(test_suite)
          return if !enabled? || !skipping_suites?

          unskippable = test_suite.itr_unskippable?
          Utils::Telemetry.itr_unskippable if unskippable

          unless skippable_suite?(test_suite.name)
            Datadog.logger.debug { "Test suite is not skippable: #{test_suite.name}" }
            return
          end

          if unskippable
            Utils::Telemetry.itr_forced_run
            test_suite.set_internal_tag(Ext::Test::TAG_ITR_FORCED_RUN, "true")

            Datadog.logger.debug { "Forced run of skippable test suite: #{test_suite.name}" }
            return
          end

          test_suite.set_internal_tag(Ext::Test::TAG_ITR_SKIPPED_BY_ITR, "true")
          test_suite.skipped!(reason: Ext::Test::SkipReason::TEST_IMPACT_ANALYSIS)

          Datadog.logger.debug { "Marked test suite as skippable: #{test_suite.name}" }
        end

        def on_test_suite_started(test_suite)
          return unless enabled? && suite_skipping_mode?

          mark_if_suite_skippable(test_suite)
          return if test_suite.should_skip?
          return unless code_coverage?

          Telemetry.code_coverage_started(test_suite)
          start_coverage
        end

        def on_test_suite_finished(test_suite, context)
          return unless enabled?

          skipped_count = if suite_skipping_mode?
            test_suite.skipped_by_test_impact_analysis? ? 1 : 0
          else
            test_suite.tests_skipped_by_tia_count
          end
          test_suite.set_internal_tag(Ext::Test::TAG_ITR_TESTS_SKIPPED, skipped_count.positive?.to_s)
          test_suite.set_internal_tag(Ext::Test::TAG_ITR_TEST_SKIPPING_COUNT, skipped_count)

          return unless suite_skipping_mode?

          if test_suite.skipped_by_test_impact_analysis?
            Telemetry.itr_skipped
            context.incr_tests_skipped_by_tia_count
            return
          end

          return unless code_coverage?

          Telemetry.code_coverage_finished(test_suite)

          coverage = stop_coverage

          write_coverage_event(
            test_id: nil,
            test_suite_id: test_suite.id.to_s,
            test_session_id: test_suite.get_tag(Ext::Test::TAG_TEST_SESSION_ID).to_s,
            source_file: test_suite.source_file,
            coverage: coverage,
            custom_impacted_files: test_suite.lock_custom_impacted_files
          )
        end

        def write_test_session_tags(test_session, skipped_tests_count)
          return if !enabled?

          Datadog.logger.debug { "Finished optimised session with test skipping enabled: #{@test_skipping_enabled}" }
          Datadog.logger.debug { "#{skipped_tests_count} tests were skipped" }

          test_session.set_internal_tag(Ext::Test::TAG_ITR_TESTS_SKIPPED, skipped_tests_count.positive?.to_s)
          test_session.set_internal_tag(Ext::Test::TAG_ITR_TEST_SKIPPING_COUNT, skipped_tests_count)
        end

        def shutdown!
          write_shared_line_coverage
          @coverage_writer&.stop
          Telemetry.send_session_counts
        end

        # Implementation of Stateful interface
        def serialize_state
          {
            correlation_id: @correlation_id,
            skippable_tests: @skippable_tests,
            skippable_suites: @skippable_suites
          }
        end

        def restore_state(state)
          set_skippables(
            correlation_id: state[:correlation_id],
            tests: state[:skippable_tests] || Set.new,
            suites: state[:skippable_suites] || Set.new
          )
        end

        def storage_key
          FILE_STORAGE_KEY
        end

        def restore_state_from_datadog_test_runner
          Datadog.logger.debug { "Restoring skippables from Test Optimization cache" }

          skippables_data = load_cached_skippable_tests
          if skippables_data.nil?
            Datadog.logger.debug { "Restoring skippables failed, will request again" }
            return false
          end

          Datadog.logger.debug { "Restored skippables from Test Optimization: #{skippables_data}" }

          skippable_response = Skippable::Response.from_json(skippables_data)
          apply_skippable_response(skippable_response)

          Datadog.logger.debug { "Found [#{skippables_count}] skippable #{@test_skipping_mode}s from context" }
          Datadog.logger.debug { "ITR correlation ID from context: #{@correlation_id}" }

          true
        end

        private

        def skippables_count
          current_skippables.count
        end

        def write(event)
          # skip sending events if writer is not configured
          @coverage_writer&.write(event)
        end

        def coverage_collector
          Thread.current[:dd_coverage_collector] ||= Coverage::DDCov.new(
            root: Git::LocalRepository.root,
            ignored_path: @bundle_location,
            threading_mode: code_coverage_mode,
            use_allocation_tracing: @use_allocation_tracing
          )
        end

        def load_datadog_cov!
          require NATIVE_EXTENSION

          # A process can load the extension before datadog-ci and remove the constants it
          # defined, as the bootstrap of a covered child process does.
          unless defined?(Coverage::DDCov) && Coverage::DDCov.method_defined?(:start)
            Datadog.logger.warn(
              "Datadog code coverage collector was loaded before datadog-ci and is not available. " \
              "Code coverage will not be collected."
            )
            @code_coverage_enabled = false
            return false
          end

          Datadog.logger.debug("Loaded Datadog code coverage collector, using coverage mode: #{code_coverage_mode}")
          true
        rescue LoadError => e
          Datadog.logger.error("Failed to load coverage collector: #{e}. Code coverage will not be collected.")
          Core::Telemetry::Logger.report(e, description: "Failed to load coverage collector")

          @code_coverage_enabled = false
        end

        def start_line_coverage
          return unless load_datadog_cov!

          Coverage::LineCoverage.start(
            root: File.realpath(Git::LocalRepository.root),
            ignored_paths: Coverage::LineCoverage.ignored_paths(@bundle_location)
          )
        rescue => e
          Datadog.logger.warn("Failed to start per-test line coverage: #{e.class}: #{e.message}")
          nil
        end

        # Line coverage replaces file-level coverage for tests, so it runs only in test
        # skipping mode.
        def configure_line_coverage(test_session)
          line_coverage = @line_coverage
          return if line_coverage.nil?

          if @code_coverage_enabled && test_skipping_mode?
            @line_coverage_test_session_id = test_session.id.to_s
            line_coverage.collect_child_processes
            Datadog.logger.debug("Collecting per-test line coverage")
            return
          end

          line_coverage.stop
          @line_coverage = nil
        end

        def start_opened_files_collector
          return unless @opened_files_coverage_enabled

          @opened_files_collector = Coverage::OpenedFilesCollector.new(
            root: Git::LocalRepository.root,
            ignored_path: @bundle_location
          )
          Contrib::Instrumentation.instrument(:fileaccess)
        end

        def keep_opened_files_until_close(test, opened_files)
          return if opened_files.empty?

          @opened_files_until_close_mutex.synchronize { @opened_files_until_close[test.id] = opened_files }
        end

        # A record holds the lines the test ran, its fixtures' lines and the initialiser
        # lines of the files with any of those. As in file-level coverage, it also names
        # the files the test opened and the test's source file. It leaves out the static
        # dependencies and the files of the classes the test instantiates, which
        # file-level coverage adds. Unlike file-level coverage, a skipped test that ran
        # code, such as an RSpec pending example or a test that calls skip, keeps the lines
        # it ran. A test skipped before it starts has no record: one that Test Impact
        # Analysis skips or Test Management disables, and one that its framework skips by
        # declaration.
        def write_line_coverage_event(test, line_coverage, opened_files)
          if test.should_skip? || test.skipped_before_start?
            line_coverage.discard_test(test.id)
            return
          end

          custom_impacted_files = test.lock_custom_impacted_files
          context_ids = test.context_ids || NO_CONTEXT_IDS
          coverage_event = write_packed_line_coverage_event(test, line_coverage, context_ids, custom_impacted_files, opened_files)
          return coverage_event unless coverage_event == false

          bitmap_count, packed_bitmaps, files_with_lines = line_coverage.finish_test(test.id, context_ids)
          if bitmap_count.zero? && custom_impacted_files.empty? && opened_files.empty?
            Telemetry.code_coverage_is_empty
            return
          end

          source_file = test.source_file
          files_without_lines =
            if custom_impacted_files.empty? && opened_files.empty?
              source_file ? [source_file] : Coverage::Files::EMPTY_FILES
            else
              files = custom_impacted_files + opened_files.keys
              files << source_file if source_file
              files
            end
          files = Coverage::LineFiles.new(bitmap_count, packed_bitmaps, files_without_lines, files_with_lines)
          Telemetry.code_coverage_files(files.size)

          coverage_event = Coverage::Event.new(
            test_id: test.id.to_s,
            test_suite_id: test.test_suite_id.to_s,
            test_session_id: test.test_session_id.to_s,
            files: files
          )

          Datadog.logger.debug { "Writing line coverage event \n #{coverage_event.pretty_inspect}" }

          write(coverage_event)

          coverage_event
        rescue => e
          Datadog.logger.warn("Failed to write the line coverage of a test: #{e.class}: #{e.message}")
          # The test's context stays open if the failure came before the collector closed it.
          line_coverage.discard_test(test.id)
          nil
        end

        # The same event as the rest of write_line_coverage_event writes, packed by the line
        # collector. Returns false when the collector cannot pack it (see
        # LineCoverage#finish_test_event), and nil when the test has no file to report.
        def write_packed_line_coverage_event(test, line_coverage, context_ids, custom_impacted_files, opened_files)
          files_without_lines =
            if custom_impacted_files.empty? && opened_files.empty?
              Coverage::Files::EMPTY_FILES
            else
              (custom_impacted_files + opened_files.keys).map { |file| Coverage::LineFiles.repository_path(file) }
            end
          source_file = test.source_file
          source_file = Coverage::LineFiles.repository_path(source_file) if source_file

          packed = line_coverage.finish_test_event(
            test.id, context_ids, test.test_session_id, test.test_suite_id, files_without_lines, source_file
          )
          unless packed.is_a?(Array)
            Telemetry.code_coverage_is_empty if packed.nil?
            return packed
          end

          file_count, encoded = packed
          Telemetry.code_coverage_files(file_count)
          coverage_event = Coverage::LineEvent.new(
            test_id: test.id,
            test_suite_id: test.test_suite_id,
            test_session_id: test.test_session_id,
            encoded: encoded
          )

          Datadog.logger.debug { "Writing line coverage event \n #{coverage_event.pretty_inspect}" }

          write(coverage_event)

          coverage_event
        end

        def write_shared_line_coverage
          line_coverage = @line_coverage
          test_session_id = @line_coverage_test_session_id
          return if line_coverage.nil? || test_session_id.nil?

          @line_coverage_test_session_id = nil
          line_coverage.shared.each do |part, bitmaps|
            next if bitmaps.empty?

            write(
              Coverage::SharedEvent.new(
                test_session_id: test_session_id,
                part: part,
                files: Coverage::LineFiles.from_bitmaps(bitmaps)
              )
            )
          end
        end

        def populate_static_dependencies_map!
          return unless @code_coverage_enabled
          return unless @static_dependencies_tracking_enabled

          Datadog::CI::SourceCode::StaticDependencies.populate!(Git::LocalRepository.root, @bundle_location)
        end

        def enrich_coverage_with_static_dependencies(coverage)
          return unless @static_dependencies_tracking_enabled

          coverage.keys.each do |file|
            coverage.merge!(
              Datadog::CI::SourceCode::StaticDependencies.fetch_static_dependencies(file)
            )
          end
        end

        def ensure_test_source_covered(test_source_file, coverage)
          absolute_test_source_file_path = File.join(Git::LocalRepository.root, test_source_file)
          return if coverage.key?(absolute_test_source_file_path)

          coverage[absolute_test_source_file_path] = true
        end

        def write_coverage_event(
          test_id:,
          test_suite_id:,
          test_session_id:,
          source_file:,
          coverage:,
          custom_impacted_files: Coverage::Files::EMPTY_FILES
        )
          coverage ||= {}
          if coverage.empty? && custom_impacted_files.empty?
            Telemetry.code_coverage_is_empty
            return
          end

          ensure_test_source_covered(source_file, coverage) unless source_file.nil?

          enrich_coverage_with_static_dependencies(coverage)

          # Avoid normalizing paths on the test thread. The writer serializes
          # each entry and telemetry only needs the resulting entry count.
          Telemetry.code_coverage_files(coverage.size + custom_impacted_files.size)

          files = Coverage::Files.new(coverage, custom_impacted_files)

          coverage_event = Coverage::Event.new(
            test_id: test_id,
            test_suite_id: test_suite_id,
            test_session_id: test_session_id,
            files: files
          )

          Datadog.logger.debug { "Writing coverage event \n #{coverage_event.pretty_inspect}" }

          write(coverage_event)

          coverage_event
        end

        def inherit_suite_impacted_files(test)
          test_suite = test.test_suite
          return if test_suite.nil?

          test.inherit_impacted_files(test_suite.lock_custom_impacted_files)
        end

        def fetch_skippables(test_session)
          return unless skipping_tests? || skipping_suites?

          # we can only request skippable tests if git metadata is already uploaded
          git_tree_upload_worker.wait_until_done

          skippable_response =
            Skippable.new(
              api: @api,
              dd_env: @dd_env,
              config_tags: @config_tags,
              test_skipping_mode: @test_skipping_mode
            )
              .fetch_skippables(test_session)

          apply_skippable_response(skippable_response)

          Datadog.logger.debug { "Fetched skippable #{@test_skipping_mode}s: \n #{current_skippables}" }
          Datadog.logger.debug { "Found #{skippables_count} skippable #{@test_skipping_mode}s." }
          Datadog.logger.debug { "ITR correlation ID: #{@correlation_id}" }

          Utils::Telemetry.inc(skippable_response_metric, skippables_count)
        end

        def apply_skippable_response(skippable_response)
          set_skippables(
            correlation_id: skippable_response.correlation_id,
            tests: skippable_response.tests,
            suites: skippable_response.suites
          )
        end

        def set_skippables(correlation_id:, tests:, suites:)
          @mutex.synchronize do
            @correlation_id = correlation_id
            @skippable_tests = tests
            @skippable_suites = suites
          end
        end

        def current_skippables
          suite_skipping_mode? ? @skippable_suites : @skippable_tests
        end

        def skippable_response_metric
          if skipping_suites?
            Ext::Telemetry::METRIC_ITR_SKIPPABLE_TESTS_RESPONSE_SUITES
          else
            Ext::Telemetry::METRIC_ITR_SKIPPABLE_TESTS_RESPONSE_TESTS
          end
        end

        def code_coverage_mode
          @use_single_threaded_coverage ? :single : :multi
        end

        def git_tree_upload_worker
          Datadog.send(:components).git_tree_upload_worker
        end

        # Stops any in-progress context coverage collection and stores it.
        # Called when a test starts to capture coverage from before(:context) hooks.
        def stop_context_coverage_and_store
          return unless context_coverage_enabled?
          # Read without the lock first: most tests start with no context collecting.
          return if @current_context_id.nil?

          context_id = @current_context_id_mutex.synchronize do
            id = @current_context_id
            @current_context_id = nil
            id
          end
          return if context_id.nil?

          coverage = stop_coverage
          return if coverage.nil? || coverage.empty?

          @context_coverages_mutex.synchronize do
            (@context_coverages[context_id] ||= {}).merge!(coverage)
          end

          Datadog.logger.debug do
            "Stored context coverage for [#{context_id}] with #{coverage.size} files"
          end
        end

        # Merges context coverage from all relevant contexts into the test's coverage.
        #
        # @param coverage [Hash] The test's coverage hash to merge into
        # @param context_ids [Array<String>] List of context IDs to merge coverage from
        def merge_context_coverages_into_test(coverage, context_ids)
          return if @use_single_threaded_coverage
          return if context_ids.empty?

          @context_coverages_mutex.synchronize do
            context_ids.each do |context_id|
              context_coverage = @context_coverages[context_id]
              next unless context_coverage

              coverage.merge!(context_coverage)
            end
          end

          Datadog.logger.debug do
            "Merged context coverage for contexts: #{context_ids.inspect} into test coverage"
          end
        end
      end
    end
  end
end
