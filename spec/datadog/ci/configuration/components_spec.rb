# frozen_string_literal: true

require_relative "../../../../lib/datadog/ci/configuration/components"

RSpec.describe Datadog::CI::Configuration::Components do
  context "when used to extend Datadog::Core::Configuration::Components" do
    subject(:components) do
      # When 'datadog/ci' is required, it automatically extends Components.
      components = if described_class >= Datadog::Core::Configuration::Components
        Datadog::Core::Configuration::Components.new(settings)
      else
        components_class = Datadog::Core::Configuration::Components.dup
        components_class.prepend(described_class)
        components_class.new(settings)
      end

      components
    end

    let(:settings) do
      # When 'datadog/ci' is required, it automatically extends Settings.
      if Datadog::Core::Configuration::Settings <= Datadog::CI::Configuration::Settings
        Datadog::Core::Configuration::Settings.new
      else
        Datadog::Core::Configuration::Settings.new.tap do |settings|
          settings.extend(Datadog::CI::Configuration::Settings)
        end
      end
    end

    after do
      components.shutdown!
    end

    describe "::new" do
      context "when #ci" do
        before do
          # Configure CI mode
          settings.tracing.enabled = tracing_enabled
          settings.ci.enabled = enabled
          settings.ci.agentless_mode_enabled = agentless_enabled
          settings.ci.agentless_logs_submission_enabled = agentless_logs_submission_enabled
          settings.ci.trace_setup_teardown_enabled = trace_setup_teardown_enabled

          settings.ci.agentless_url = agentless_url
          settings.ci.itr_enabled = itr_enabled
          settings.ci.tia_test_skipping_mode = tia_test_skipping_mode
          unless tia_static_dependencies_tracking_enabled.nil?
            settings.ci.tia_static_dependencies_tracking_enabled = tia_static_dependencies_tracking_enabled
          end
          unless tia_opened_files_coverage_enabled.nil?
            settings.ci.tia_opened_files_coverage_enabled = tia_opened_files_coverage_enabled
          end
          unless tia_code_coverage_enabled.nil?
            settings.ci.tia_code_coverage_enabled = tia_code_coverage_enabled
          end
          settings.ci.itr_code_coverage_use_single_threaded_mode = itr_code_coverage_use_single_threaded_mode
          settings.ci.itr_test_impact_analysis_use_allocation_tracing = itr_test_impact_analysis_use_allocation_tracing
          settings.ci.discard_traces = discard_traces
          settings.ci.test_discovery_enabled = test_discovery_enabled
          settings.ci.minitest_no_plugins = minitest_no_plugins
          settings.ci.code_coverage_flags = code_coverage_flags
          settings.site = dd_site
          settings.api_key = api_key

          agent_info_transport = instance_double(Datadog::Core::Remote::Transport::Negotiation::Transport)
          agent_info_response = double(
            :agent_info_response,
            internal_error?: !agent_available,
            ok?: agent_available,
            endpoints: [
              ("/evp_proxy/v4/" if evp_proxy_v4_supported),
              ("/evp_proxy/v2/" if evp_proxy_v2_supported)
            ].compact
          )

          telemetry_double = instance_double(
            Datadog::Core::Telemetry::Component,
            emit_closing!: nil,
            shutdown!: nil
          )
          allow(Datadog::Core::Telemetry::Component).to receive(:build).and_return(telemetry_double)

          allow(Datadog::Core::Remote::Transport::HTTP)
            .to receive(:root)
            .and_return(agent_info_transport)
          allow(agent_info_transport)
            .to receive(:send_info)
            .and_return(agent_info_response)

          # Spy on test mode behavior
          allow(settings.tracing.test_mode)
            .to receive(:enabled=).and_call_original

          allow(settings.tracing.test_mode)
            .to receive(:trace_flush=).and_call_original

          allow(settings.tracing.test_mode)
            .to receive(:writer_options=).and_call_original

          allow(settings.tracing.test_mode)
            .to receive(:async=).and_call_original

          allow(settings.telemetry).to receive(:enabled=).and_call_original
          allow(settings.telemetry).to receive(:agentless_enabled=).and_call_original

          allow(Datadog::CI::Ext::Environment)
            .to receive(:tags).and_return({})

          allow(Datadog::CI::TestImpactAnalysis::Component).to receive(:new).and_call_original
          allow(Datadog::CI::Remote::LibrarySettingsClient).to receive(:new).and_call_original
          allow(Datadog::CI::CodeCoverage::Component).to receive(:new).and_call_original

          logger = spy(:logger)
          allow(Datadog).to receive(:logger).and_return(logger)

          allow(Datadog.logger)
            .to receive(:debug)

          allow(Datadog.logger)
            .to receive(:warn)

          allow(Datadog.logger)
            .to receive(:error)

          stub_const("RUBY_VERSION", ruby_version)

          components

          allow(Datadog).to receive(:components).and_return(components)
        end

        let(:api_key) { nil }
        let(:agentless_url) { nil }
        let(:dd_site) { nil }
        let(:agentless_enabled) { false }
        let(:agentless_logs_submission_enabled) { false }
        let(:trace_setup_teardown_enabled) { false }
        let(:evp_proxy_v2_supported) { true }
        let(:evp_proxy_v4_supported) { false }
        let(:agent_available) { true }
        let(:itr_enabled) { false }
        let(:tia_test_skipping_mode) { "test" }
        let(:tia_static_dependencies_tracking_enabled) { nil }
        let(:tia_opened_files_coverage_enabled) { nil }
        let(:tia_code_coverage_enabled) { nil }
        let(:tracing_enabled) { true }
        let(:ruby_version) { RUBY_VERSION }
        let(:itr_code_coverage_use_single_threaded_mode) { false }
        let(:itr_test_impact_analysis_use_allocation_tracing) { true }
        let(:discard_traces) { false }
        let(:test_discovery_enabled) { false }
        let(:minitest_no_plugins) { nil }
        let(:code_coverage_flags) { nil }

        context "is enabled" do
          let(:enabled) { true }

          context "when setup and teardown tracing is enabled" do
            let(:trace_setup_teardown_enabled) { true }

            it "passes the setting to test tracing" do
              expect(components.test_tracing.trace_setup_teardown_enabled).to be(true)
            end
          end

          it "configures the tracing compatibility flush" do
            expect(settings.tracing.test_mode.trace_flush)
              .to be_a(Datadog::CI::Configuration::TracingCompatibility::Flush::Partial)
          end

          context "when DD_SYMBOL_DATABASE_UPLOAD_ENABLED is true" do
            around do |example|
              ClimateControl.modify("DD_SYMBOL_DATABASE_UPLOAD_ENABLED" => "true") { example.run }
            end

            it "disables Symbol Database upload" do
              expect(settings.symbol_database.enabled).to be(false)
            end
          end

          it "shuts down Test Optimization components before telemetry" do
            shutdown_order = []
            allow(components.test_impact_analysis).to receive(:shutdown!) { shutdown_order << :test_impact_analysis }
            allow(components.telemetry).to receive(:shutdown!) { shutdown_order << :telemetry }

            components.shutdown!

            expect(shutdown_order).to eq([:test_impact_analysis, :telemetry])
          end

          it "shuts down telemetry when a Test Optimization component fails to shut down" do
            shutdown_attempts = 0
            allow(components.test_impact_analysis).to receive(:shutdown!) do
              shutdown_attempts += 1
              raise "Test Optimization shutdown failed" if shutdown_attempts == 1
            end
            allow(components.telemetry).to receive(:shutdown!)

            expect { components.shutdown! }.to raise_error("Test Optimization shutdown failed")
            expect(components.telemetry).to have_received(:shutdown!).once
          end

          context "when tracing is disabled" do
            let(:tracing_enabled) { false }

            it "logs an error message and disables Test Optimization" do
              expect(Datadog.logger).to have_received(:error)

              expect(settings.ci.enabled).to eq(false)
            end
          end

          context "when static dependencies tracking is enabled by default" do
            let(:agentless_enabled) { true }
            let(:api_key) { "api_key" }

            it "passes the default value to test impact analysis" do
              expect(Datadog::CI::TestImpactAnalysis::Component).to have_received(:new).with(
                hash_including(static_dependencies_tracking_enabled: true)
              )
            end

            context "when the setting is explicitly disabled" do
              let(:tia_static_dependencies_tracking_enabled) { false }

              it "passes the configured value to test impact analysis" do
                expect(Datadog::CI::TestImpactAnalysis::Component).to have_received(:new).with(
                  hash_including(static_dependencies_tracking_enabled: false)
                )
              end
            end
          end

          context "when opened files coverage is enabled by default" do
            let(:agentless_enabled) { true }
            let(:api_key) { "api_key" }

            it "passes the default value to test impact analysis" do
              expect(Datadog::CI::TestImpactAnalysis::Component).to have_received(:new).with(
                hash_including(opened_files_coverage_enabled: true)
              )
            end

            context "when the setting is explicitly disabled" do
              let(:tia_opened_files_coverage_enabled) { false }

              it "passes the configured value to test impact analysis" do
                expect(Datadog::CI::TestImpactAnalysis::Component).to have_received(:new).with(
                  hash_including(opened_files_coverage_enabled: false)
                )
              end
            end
          end

          context "when TIA code coverage is allowed by default" do
            let(:agentless_enabled) { true }
            let(:api_key) { "api_key" }

            it "passes the default value to test impact analysis" do
              expect(Datadog::CI::TestImpactAnalysis::Component).to have_received(:new).with(
                hash_including(code_coverage_allowed: true)
              )
            end

            context "when the setting is explicitly disabled" do
              let(:tia_code_coverage_enabled) { false }

              it "passes the configured value to test impact analysis" do
                expect(Datadog::CI::TestImpactAnalysis::Component).to have_received(:new).with(
                  hash_including(code_coverage_allowed: false)
                )
              end
            end
          end

          context "when code coverage flags are configured" do
            let(:agentless_enabled) { true }
            let(:api_key) { "api_key" }
            let(:code_coverage_flags) { "type:unit-tests,jvm-21" }

            it "passes them to the code coverage component" do
              expect(Datadog::CI::CodeCoverage::Component).to have_received(:new).with(
                hash_including(flags: code_coverage_flags)
              )
            end
          end

          context "when test suite skipping mode is configured" do
            let(:agentless_enabled) { true }
            let(:api_key) { "api_key" }
            let(:tia_test_skipping_mode) { "suite" }

            it "passes the configured mode to Test Impact Analysis and remote settings" do
              expect(Datadog::CI::TestImpactAnalysis::Component).to have_received(:new).with(
                hash_including(test_skipping_mode: "suite")
              )
              expect(Datadog::CI::Remote::LibrarySettingsClient).to have_received(:new).with(
                hash_including(test_skipping_mode: "suite")
              )
            end
          end

          context "and when #agentless_mode" do
            context "is disabled" do
              let(:agentless_enabled) { false }

              context "when environment value for telemetry is not present" do
                it "enables telemetry" do
                  expect(settings.telemetry).to have_received(:enabled=).with(true)
                end

                it "patches Datadog::Core::Transport::HTTP::Adapters::Net" do
                  expect(Datadog::Core::Transport::HTTP::Adapters::Net).to be < Datadog::CI::Transport::Adapters::TelemetryWebmockSafeAdapter
                end
              end

              context "when environment value for telemetry is present" do
                around do |example|
                  ClimateControl.modify(Datadog::Core::Telemetry::Ext::ENV_ENABLED => telemetry_enabled) do
                    example.run
                  end
                end

                context "when telemetry is explicitly disabled" do
                  let(:telemetry_enabled) { "false" }

                  it "disables telemetry" do
                    expect(settings.telemetry).to have_received(:enabled=).with(false)
                  end
                end

                context "when telemetry is explicitly enabled" do
                  let(:telemetry_enabled) { "true" }

                  it "enables telemetry" do
                    expect(settings.telemetry).to have_received(:enabled=).with(true)
                  end
                end
              end

              context "and when agent supports EVP proxy v2" do
                let(:evp_proxy_v2_supported) { true }

                it "sets async for test mode and constructs transport with EVP proxy API" do
                  expect(settings.tracing.test_mode)
                    .to have_received(:async=)
                    .with(true)

                  expect(settings.tracing.test_mode).to have_received(:writer_options=) do |options|
                    expect(options[:transport]).to be_kind_of(Datadog::CI::TestTracing::Transport)
                    expect(options[:transport].api).to be_kind_of(Datadog::CI::Transport::Api::EvpProxy)
                    expect(options[:shutdown_timeout]).to eq(60)
                  end
                end
              end

              context "and when agent supports EVP proxy v4" do
                let(:evp_proxy_v4_supported) { true }

                it "sets async for test mode and constructs transport with EVP proxy API" do
                  expect(settings.tracing.test_mode)
                    .to have_received(:async=)
                    .with(true)

                  expect(settings.tracing.test_mode).to have_received(:writer_options=) do |options|
                    expect(options[:transport]).to be_kind_of(Datadog::CI::TestTracing::Transport)
                    expect(options[:transport].api).to be_kind_of(Datadog::CI::Transport::Api::EvpProxy)
                    expect(options[:shutdown_timeout]).to eq(60)
                  end
                end
              end

              context "and when agent does not support EVP proxy" do
                let(:evp_proxy_v2_supported) { false }

                it "logs an unsupported Agent error and disables Test Optimization" do
                  expect(Datadog.logger).to have_received(:error).with(
                    "Test Optimization cannot use the configured Datadog Agent because it does not support EVP proxy. " \
                    "Disabling Test Optimization. Please upgrade the Datadog Agent."
                  )
                  expect(settings.ci.enabled).to eq(false)
                  expect(components.test_tracing).to be_kind_of(Datadog::CI::TestTracing::NullComponent)
                  expect(components.ci_remote).to be_kind_of(Datadog::CI::Remote::NullComponent)
                  expect(components.test_retries).to be_kind_of(Datadog::CI::TestRetries::NullComponent)
                  expect(settings.tracing.test_mode).not_to have_received(:enabled=)
                end
              end

              context "and when the agent is unavailable" do
                let(:evp_proxy_v2_supported) { false }
                let(:agent_available) { false }

                it "logs an unavailable Agent error and disables Test Optimization" do
                  expect(Datadog.logger).to have_received(:error).with(
                    "Test Optimization cannot connect to the Datadog Agent. " \
                    "Disabling Test Optimization. Please ensure the Agent is running and configured to accept traces."
                  )
                  expect(settings.ci.enabled).to eq(false)
                  expect(components.test_tracing).to be_kind_of(Datadog::CI::TestTracing::NullComponent)
                  expect(components.ci_remote).to be_kind_of(Datadog::CI::Remote::NullComponent)
                  expect(components.test_retries).to be_kind_of(Datadog::CI::TestRetries::NullComponent)
                  expect(settings.tracing.test_mode).not_to have_received(:enabled=)
                end
              end

              context "and when discard_traces setting is enabled" do
                let(:discard_traces) { true }

                it "sets tracing transport to TestTracing::NullTransport" do
                  expect(settings.tracing.test_mode).to have_received(:writer_options=) do |options|
                    expect(options[:transport]).to be_kind_of(Datadog::CI::TestTracing::NullTransport)
                  end
                end
              end
            end

            context "is enabled" do
              let(:agentless_enabled) { true }

              context "when api key is set" do
                let(:api_key) { "api_key" }

                it "enables telemetry by default" do
                  expect(settings.telemetry).to have_received(:enabled=).with(true)
                  expect(settings.telemetry).to have_received(:agentless_enabled=).with(true)
                end

                it "sets async for test mode and constructs transport with CI intake API" do
                  expect(Datadog.logger).not_to have_received(:warn)
                  expect(Datadog.logger).not_to have_received(:error)

                  expect(settings.tracing.test_mode)
                    .to have_received(:async=)
                    .with(true)

                  expect(settings.tracing.test_mode).to have_received(:writer_options=) do |options|
                    expect(options[:transport]).to be_kind_of(Datadog::CI::TestTracing::Transport)
                    expect(options[:transport].api).to be_kind_of(Datadog::CI::Transport::Api::Agentless)
                    expect(options[:shutdown_timeout]).to eq(60)
                  end
                end

                context "when DD_SITE is set to a wrong value" do
                  let(:dd_site) { "wrong" }

                  it "logs a warning" do
                    expect(Datadog.logger).to have_received(:warn) do |*_args, &block|
                      expect(block.call).to match(
                        /TEST OPTIMIZATION CONFIGURATION Agentless mode was enabled but DD_SITE is not set to one of the following/
                      )
                    end
                  end
                end

                context "when DD_SITE is set to a correct value" do
                  let(:dd_site) { "datadoghq.eu" }

                  it "does not log a warning" do
                    expect(Datadog.logger).not_to have_received(:warn)
                  end
                end

                context "when ITR is disabled" do
                  let(:itr_enabled) { false }

                  it "creates test visibility component with ITR disabled" do
                    expect(components.test_tracing.itr_enabled?).to eq(false)
                  end
                end

                context "when ITR is enabled" do
                  let(:itr_enabled) { true }

                  it "creates test visibility component with ITR enabled" do
                    expect(components.test_tracing.itr_enabled?).to eq(true)
                    expect(settings.ci.itr_test_impact_analysis_use_allocation_tracing).to eq(true)
                  end

                  context "when single threaded mode for line coverage is enabled" do
                    let(:itr_code_coverage_use_single_threaded_mode) { true }

                    it "logs a warning and disables allocation tracing for ITR" do
                      expect(Datadog.logger).to have_received(:warn)

                      expect(settings.ci.itr_test_impact_analysis_use_allocation_tracing).to eq(false)
                    end
                  end

                  context "when running on a Ruby version affected by the allocation tracing VM bug" do
                    let(:ruby_version) { "3.2.2" }

                    it "logs a warning and disables allocation tracing for ITR" do
                      expect(Datadog.logger).to have_received(:warn).with(/Allocation tracing is not supported/)

                      expect(settings.ci.itr_test_impact_analysis_use_allocation_tracing).to eq(false)
                    end
                  end

                  context "when running on a Ruby 3.2 patch version that is not affected by the VM bug" do
                    # Regression test: a previous lexicographic compare
                    # (`RUBY_VERSION < "3.2.3"`) incorrectly fired here because
                    # "3.2.11" < "3.2.3" is true as a string compare.
                    let(:ruby_version) { "3.2.11" }

                    it "does not log a warning and leaves allocation tracing enabled" do
                      expect(Datadog.logger).not_to have_received(:warn).with(/Allocation tracing is not supported/)

                      expect(settings.ci.itr_test_impact_analysis_use_allocation_tracing).to eq(true)
                    end
                  end
                end

                context "when test discovery is enabled with other features" do
                  let(:test_discovery_enabled) { true }
                  let(:itr_enabled) { true }
                  let(:agentless_logs_submission_enabled) { true }

                  it "disables other features" do
                    expect(settings.ci.test_discovery_enabled).to eq(true)
                    expect(settings.ci.discard_traces).to eq(true)
                    expect(settings.ci.itr_enabled).to eq(false)
                    expect(settings.ci.agentless_logs_submission_enabled).to eq(false)
                  end

                  it "enables Minitest plugin auto-loading by default" do
                    expect(components.test_discovery.minitest_plugin_autoload_enabled?).to be(true)
                  end

                  context "when Minitest plugin auto-loading is disabled" do
                    let(:minitest_no_plugins) { "0" }

                    it "passes the opt-out to discovery" do
                      expect(components.test_discovery.minitest_plugin_autoload_enabled?).to be(false)
                    end
                  end
                end
              end

              context "when api key is not set" do
                let(:api_key) { nil }
                let(:itr_enabled) { true }

                it "logs an error message and disables Test Optimization" do
                  expect(Datadog.logger).to have_received(:error)

                  expect(settings.ci.enabled).to eq(false)
                  expect(components.test_tracing.itr_enabled?).to eq(false)
                end
              end
            end
          end

          context "and when agentless_logs_submission" do
            context "is enabled" do
              let(:agentless_logs_submission_enabled) { true }

              context "when agentless mode is enabled" do
                let(:agentless_enabled) { true }
                let(:api_key) { "api_key" }

                it "creates logs component with enabled=true" do
                  expect(components.agentless_logs_submission).to be_kind_of(Datadog::CI::Logs::Component)
                  expect(components.agentless_logs_submission.enabled).to eq(true)
                end
              end

              context "when agentless mode is disabled" do
                let(:agentless_enabled) { false }

                it "logs an error and disables agentless logs submission" do
                  expect(Datadog.logger).to have_received(:warn).with(
                    /Agentless logs submission is enabled but agentless mode is not enabled./
                  )

                  expect(settings.ci.agentless_logs_submission_enabled).to eq(false)
                  expect(components.agentless_logs_submission).to be_kind_of(Datadog::CI::Logs::Component)
                  expect(components.agentless_logs_submission.enabled).to eq(false)
                end
              end
            end

            context "is disabled" do
              let(:agentless_logs_submission_enabled) { false }

              it "creates logs component with enabled=false" do
                expect(components.agentless_logs_submission).to be_kind_of(Datadog::CI::Logs::Component)
                expect(components.agentless_logs_submission.enabled).to eq(false)
              end
            end
          end
        end

        context "is disabled" do
          let(:enabled) { false }
          let(:agentless_enabled) { false }

          context "when DD_SYMBOL_DATABASE_UPLOAD_ENABLED is true" do
            around do |example|
              ClimateControl.modify("DD_SYMBOL_DATABASE_UPLOAD_ENABLED" => "true") { example.run }
            end

            it "leaves Symbol Database upload enabled" do
              expect(settings.symbol_database.enabled).to be(true)
            end
          end

          it do
            expect(settings.tracing.test_mode)
              .to_not have_received(:enabled=)
          end

          it do
            expect(settings.tracing.test_mode)
              .to_not have_received(:trace_flush=)
          end

          it do
            expect(settings.tracing.test_mode)
              .to_not have_received(:writer_options=)
          end
        end
      end
    end
  end
end
