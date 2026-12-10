require "time"
require "stringio"
require "ostruct"

require_relative "some_constants"

RSpec.describe "RSpec instrumentation" do
  let(:integration) { Datadog::CI::Contrib::Instrumentation.fetch_integration(:rspec) }
  let(:before_all_spy) { spy(:before_all, call: nil) }
  let(:before_context_spy) { spy(:before_context, call: nil) }

  before do
    # expect that public manual API isn't used
    expect(Datadog::CI).to receive(:start_test_session).never
    expect(Datadog::CI).to receive(:start_test_module).never
    expect(Datadog::CI).to receive(:start_test_suite).never
    expect(Datadog::CI).to receive(:start_test).never
  end

  def rspec_session_run(
    with_failed_test: false,
    with_shared_test: false,
    with_shared_context: false,
    with_flaky_test: false,
    with_canceled_test: false,
    with_flaky_test_that_fails_once: false,
    with_test_outside_context: false,
    with_invalid_end_line: false,
    with_skipped_test: false,
    with_reconfiguration: false,
    unskippable: {
      test: false,
      context: false,
      suite: false
    },
    dry_run: false
  )
    test_meta = unskippable[:test] ? {Datadog::CI::Ext::Test::ITR_UNSKIPPABLE_OPTION => true} : {}
    context_meta = unskippable[:context] ? {Datadog::CI::Ext::Test::ITR_UNSKIPPABLE_OPTION => true} : {}
    suite_meta = unskippable[:suite] ? {Datadog::CI::Ext::Test::ITR_UNSKIPPABLE_OPTION => true} : {}

    max_flaky_test_failures = 4
    flaky_test_failures = 0

    max_flaky_test_that_fails_once_passes = 9
    flaky_test_that_fails_once_passes = 0

    current_let_value = 0
    before_all_spy_local = before_all_spy
    before_context_spy_local = before_context_spy

    with_new_rspec_environment do
      spec = RSpec.describe "SomeTest", suite_meta do
        if with_reconfiguration
          before(:context) { Datadog.configure { |c| c.service = "context-setup" } }
          before { Datadog.configure { |c| c.service = "example-setup" } }
          after { Datadog.configure { |c| c.service = "example-cleanup" } }
          after(:context) { Datadog.configure { |c| c.ci.enabled = false } }
        end

        before(:all) do
          before_all_spy_local.call
        end

        context "nested", context_meta do
          before(:all) do
            before_context_spy_local.call
            @before_context_value = "set in before(:context)"
          end

          let(:let_value) { current_let_value += 1 }

          it "foo", test_meta do
            expect(41 + 1).to eq(Constants::MY_CONSTANT)
          end

          if with_failed_test
            it "fails" do
              expect(1).to eq(2)
            end
          end

          if with_shared_test
            require_relative "some_shared_examples"
            include_examples "Testing shared examples", 2
            include_examples "Testing shared examples", 1
          end

          if with_shared_context
            require_relative "some_shared_context"
            include_context "Shared context"
          end

          if with_flaky_test
            it "flaky" do
              Datadog::CI.active_test&.set_tag("let_value", let_value)
              @memoized_value ||= let_value
              Datadog::CI.active_test&.set_tag("memoized_value", @memoized_value)
              Datadog::CI.active_test&.set_tag("before_context_value", @before_context_value)
              if flaky_test_failures < max_flaky_test_failures
                flaky_test_failures += 1
                expect(1 + 1).to eq(3)
              else
                expect(1 + 1).to eq(2)
              end
            end
          end

          if with_flaky_test_that_fails_once
            it "flaky that fails once" do
              if flaky_test_that_fails_once_passes < max_flaky_test_that_fails_once_passes
                flaky_test_that_fails_once_passes += 1
                expect(1 + 1).to eq(2)
              else
                expect(1 + 1).to eq(3)
              end
            end
          end

          if with_canceled_test
            it "canceled during execution" do
              RSpec.world.wants_to_quit = true

              expect(1 + 1).to eq(34)
            end
          end

          if with_invalid_end_line
            it "invalid end line" do
              Datadog::CI.active_test&.set_internal_tag(Datadog::CI::Ext::Test::TAG_SOURCE_END, "1")
              expect(Datadog::CI.active_test&.get_tag(Datadog::CI::Ext::Test::TAG_SOURCE_END)).to eq("1")
            end
          end

          if with_skipped_test
            xit "skipped" do
              expect(1 + 1).to eq(2)
            end
          end
        end

        if with_test_outside_context
          it "is outside of context" do
            expect(1 + 1).to eq(2)
          end
        end
      end

      options_array = %w[--pattern none --format documentation]
      if dry_run
        options_array << "--dry-run"
      end
      options = ::RSpec::Core::ConfigurationOptions.new(options_array)

      stdout = StringIO.new
      stderr = StringIO.new
      ::RSpec::Core::Runner.new(options).run(stderr, stdout)

      OpenStruct.new(spec: spec, stdout: stdout, stderr: stderr)
    end
  end

  context "running individual tests" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }
    end

    before do
      Datadog.send(:components).test_tracing.start_test_session
    end

    it "creates span for example" do
      spec = with_new_rspec_environment do
        RSpec.describe "some test" do
          it "foo" do
            # DO NOTHING
          end
        end.tap(&:run)
      end

      expect(first_test_span.type).to eq(Datadog::CI::Ext::AppTypes::TYPE_TEST)
      expect(first_test_span.service).to eq("lspec")

      expect(first_test_span.name).to eq("foo")
      expect(first_test_span.resource).to eq("foo")

      expect(first_test_span).to have_test_tag(:name, "foo")
      expect(first_test_span).to have_test_tag(:suite, "some test at #{spec.file_path}")

      expect(first_test_span).to have_test_tag(:span_kind, "test")
      expect(first_test_span).to have_test_tag(:type, "test")

      expect(first_test_span).to have_test_tag(:framework, "rspec")
      expect(first_test_span).to have_test_tag(
        :framework_version,
        integration.version.to_s
      )

      expect(first_test_span).to have_pass_status
      expect(first_test_span).to have_test_tag(:final_status, "pass")

      expect(first_test_span).to have_test_tag(
        :source_file,
        "spec/datadog/ci/contrib/rspec/instrumentation_spec.rb"
      )
      expect(first_test_span).to have_test_tag(:source_start, "176")
      expect(first_test_span).to have_test_tag(:source_end, "178")

      expect(first_test_span).to have_test_tag(
        :codeowners,
        "[\"@DataDog/ci-app-libraries\"]"
      )
    end

    it "creates spans for several examples" do
      expect(Datadog::CI::Ext::Environment).to receive(:tags).never

      num_examples = 20
      with_new_rspec_environment do
        RSpec.describe "many tests" do
          num_examples.times do |n|
            it n do
              # DO NOTHING
            end
          end
        end.run
      end

      expect(test_spans).to have(num_examples).items
    end

    it "creates span for unnamed examples" do
      with_new_rspec_environment do
        RSpec.describe "some unnamed test" do
          it {}
        end.run
      end

      expected_name = first_test_span.name

      expect(expected_name).to eq("anonymous example")
      expect(first_test_span).to have_test_tag(:name, expected_name)
    end

    it "creates span for deeply nested examples" do
      spec = with_new_rspec_environment do
        RSpec.describe "some nested test" do
          context "1" do
            context "2" do
              context "3" do
                context "4" do
                  context "5" do
                    context "6" do
                      context "7" do
                        context "8" do
                          context "9" do
                            context "10" do
                              it "foo" do
                                # DO NOTHING
                              end
                            end
                          end
                        end
                      end
                    end
                  end
                end
              end
            end
          end
        end.tap(&:run)
      end

      expect(first_test_span.resource).to eq("1 2 3 4 5 6 7 8 9 10 foo")
      expect(first_test_span).to have_test_tag(:name, "1 2 3 4 5 6 7 8 9 10 foo")
      expect(first_test_span).to have_test_tag(:suite, "some nested test at #{spec.file_path}")
    end

    context "when setup and teardown tracing is enabled" do
      let(:trace_setup_teardown_enabled) { true }

      it "creates spans for example with instrumentation" do
        active_span_names = []

        with_new_rspec_environment do
          RSpec.describe "some test" do
            before do
              active_span_names << Datadog::Tracing.active_span.name
            end

            after do
              active_span_names << Datadog::Tracing.active_span.name
            end

            it "foo" do
              active_span_names << Datadog::Tracing.active_span.name
              Datadog::Tracing.trace("get_time") do
                Time.now
              end
            end
          end.tap(&:run)
        end

        expect(active_span_names).to eq(%w[before foo after])
        expect(test_spans).to have(1).items
        expect(custom_spans.map(&:name)).to contain_exactly("before", "get_time", "after")
        expect(custom_spans).to all satisfy { |step_span| step_span.parent_id == first_test_span.id }
        expect(custom_spans).to all have_origin(Datadog::CI::Ext::Test::CONTEXT_ORIGIN)
      end
    end

    it "executes hooks without tracing lifecycle steps by default" do
      hook_calls = []

      with_new_rspec_environment do
        RSpec.describe "some test" do
          before { hook_calls << :before }
          after { hook_calls << :after }
          it("foo") { hook_calls << :test }
        end.run
      end

      expect(hook_calls).to eq([:before, :test, :after])
      expect(first_test_span).to have_pass_status
      expect(custom_spans).to be_empty
    end

    it "keeps using the test tracing component selected before the example" do
      with_new_rspec_environment do
        RSpec.describe "some test" do
          it "replaces the global test tracing component" do
            allow(Datadog.send(:components)).to receive(:test_tracing).and_return(Object.new)
          end
        end.run
      end

      expect(first_test_span).to have_pass_status
      expect(custom_spans).to be_empty
    end

    it "does not trace lifecycle steps when the RSpec integration is disabled" do
      rspec_configuration = Datadog.configuration.ci[:rspec]
      allow(rspec_configuration).to receive(:[]).and_call_original
      allow(rspec_configuration).to receive(:[]).with(:enabled).and_return(false)

      result = with_new_rspec_environment do
        RSpec.describe "some test" do
          after { raise "failure" }
          it("fails in after") {}
        end.run
      end

      expect(result).to be(false)
      expect(spans).to be_empty
    end

    it "does not trace lifecycle steps when Datadog CI is disabled" do
      allow(Datadog.configuration.ci).to receive(:enabled).and_return(false)

      result = with_new_rspec_environment do
        RSpec.describe "some test" do
          after { raise "failure" }
          it("fails in after") {}
        end.run
      end

      expect(result).to be(false)
      expect(spans).to be_empty
    end

    context "catches failures" do
      let(:trace_setup_teardown_enabled) { true }

      def expect_failure
        expect(first_test_span).to have_fail_status
        expect(first_test_span).to have_error
        expect(first_test_span).to have_error_type
        expect(first_test_span).to have_error_message
        expect(first_test_span).to have_error_stack
      end

      it "within let" do
        with_new_rspec_environment do
          RSpec.describe "some failed test with let" do
            let(:let_failure) { raise "failure" }

            it "foo" do
              let_failure
            end
          end.run
        end

        expect_failure
      end

      it "within around" do
        with_new_rspec_environment do
          RSpec.describe "some failed test with around" do
            around do |example|
              example.run
              raise "failure"
            end

            it "foo" do
              # DO NOTHING
            end
          end.run
        end

        expect_failure
      end

      it "within before" do
        with_new_rspec_environment do
          RSpec.describe "some failed test with before" do
            before do
              raise "failure"
            end

            it "foo" do
              # DO NOTHING
            end
          end.run
        end

        expect_failure
        expect(custom_spans.find { |step_span| step_span.name == "before" }).to have_error
      end

      it "within after" do
        with_new_rspec_environment do
          RSpec.describe "some failed test with after" do
            after do
              raise "failure"
            end

            it "foo" do
              # DO NOTHING
            end
          end.run
        end

        expect_failure
        expect(custom_spans.find { |step_span| step_span.name == "after" }).to have_error
      end
    end

    context "supports skipped examples" do
      let(:trace_setup_teardown_enabled) { true }

      it "with skip: true" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            it "foo", skip: true do
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "No reason given")
        expect(first_test_span).not_to have_error
      end

      it "with skip: reason" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            it "foo", skip: "reason in it block" do
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "reason in it block")
        expect(first_test_span).not_to have_error
      end

      it "with skip instead of it" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            skip "foo" do
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "No reason given")
        expect(first_test_span).not_to have_error
      end

      it "with xit" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            xit "foo" do
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "Temporarily skipped with xit")
        expect(first_test_span).not_to have_error
      end

      it "with skip call" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            it "foo" do
              skip
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "No reason given")
        expect(first_test_span).not_to have_error
      end

      it "with skip call in before hook" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            before { skip }

            it "foo" do
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_skip_status
        expect(first_test_span).not_to have_error
        expect(custom_spans.map(&:name)).to include("before")
        expect(custom_spans.find { |span| span.name == "before" }).not_to have_error
      end

      it "with skip call and reason given" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            it "foo" do
              skip("reason")
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "reason")
        expect(first_test_span).not_to have_error
      end

      it "with empty body" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            it "foo"
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "Not yet implemented")
        expect(first_test_span).not_to have_error
      end

      it "with xcontext" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            xcontext "foo" do
              it "bar" do
                expect(1 + 1).to eq(5)
              end
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo bar")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "Temporarily skipped with xcontext")
        expect(first_test_span).not_to have_error
      end

      it "with pending keyword and failure" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            it "foo", pending: "did not fix the math yet" do
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "did not fix the math yet")
        expect(first_test_span).to have_error
      end

      it "with pending keyword and passing" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            it "foo", pending: "did not fix the math yet" do
              expect(1 + 1).to eq(2)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_fail_status
        expect(first_test_span).to have_error
        expect(first_test_span).to have_error_message("Expected example to fail since it is pending, but it passed.")
      end

      it "with pending method, reason and failure" do
        with_new_rspec_environment do
          RSpec.describe "some skipped test" do
            it "foo" do
              pending("did not fix the math yet")
              expect(1 + 1).to eq(5)
            end
          end.run
        end

        expect(first_test_span).to have_test_tag(:name, "foo")

        expect(first_test_span).to have_skip_status
        expect(first_test_span).to have_test_tag(:skip_reason, "did not fix the math yet")
        expect(first_test_span).to have_error
      end
    end

    context "with git root changed" do
      before do
        allow(Datadog::CI::Git::LocalRepository).to receive(:root).and_return("#{Dir.pwd}/spec")
      end

      it "provides source file path relative to git root" do
        with_new_rspec_environment do
          RSpec.describe "some test" do
            it "foo" do
              # DO NOTHING
            end
          end.tap(&:run)
        end

        expect(first_test_span).to have_test_tag(
          :source_file,
          "datadog/ci/contrib/rspec/instrumentation_spec.rb"
        )
      end
    end
  end

  context "with rspec runner" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }
    end

    it "creates test session span" do
      rspec_session_run

      expect(test_session_span).not_to be_nil

      expect(test_session_span.type).to eq("test_session_end")

      expect(test_session_span).to have_test_tag(:span_kind, "test")
      expect(test_session_span).to have_test_tag(:framework, "rspec")
      expect(test_session_span).to have_test_tag(
        :framework_version,
        integration.version.to_s
      )

      expect(test_session_span).not_to have_test_tag(:code_coverage_enabled)

      # ITR
      expect(test_session_span).not_to have_test_tag(:itr_test_skipping_enabled)
      expect(test_session_span).not_to have_test_tag(:itr_test_skipping_type)
      expect(test_session_span).not_to have_test_tag(:itr_tests_skipped)
      expect(test_session_span).not_to have_test_tag(:itr_test_skipping_count)

      # Total code coverage
      expect(test_session_span).to have_test_tag(:code_coverage_lines_pct)

      expect(test_session_span).to have_pass_status
    end

    it "creates test module span" do
      rspec_session_run

      expect(test_module_span).not_to be_nil

      expect(test_module_span.type).to eq("test_module_end")
      expect(test_module_span.name).to eq("rspec")

      expect(test_module_span).to have_test_tag(:span_kind, "test")
      expect(test_module_span).to have_test_tag(:framework, "rspec")
      expect(test_module_span).to have_test_tag(
        :framework_version,
        integration.version.to_s
      )
      expect(test_module_span).to have_pass_status
    end

    it "creates test suite span" do
      result = rspec_session_run
      spec = result.spec

      expect(first_test_suite_span).not_to be_nil

      expect(first_test_suite_span.type).to eq("test_suite_end")
      expect(first_test_suite_span.name).to eq("SomeTest at #{spec.file_path}")

      expect(first_test_suite_span).to have_test_tag(:span_kind, "test")
      expect(first_test_suite_span).to have_test_tag(:framework, "rspec")
      expect(first_test_suite_span).to have_test_tag(
        :framework_version,
        integration.version.to_s
      )

      expect(first_test_suite_span).to have_test_tag(
        :source_file,
        "spec/datadog/ci/contrib/rspec/instrumentation_spec.rb"
      )
      expect(first_test_suite_span).to have_test_tag(:source_start, "53")
      expect(first_test_suite_span).to have_test_tag(
        :codeowners,
        "[\"@DataDog/ci-app-libraries\"]"
      )

      expect(first_test_suite_span).to have_pass_status
    end

    it "connects test to the session, module, and suite" do
      rspec_session_run

      expect(first_test_span).to have_test_tag(:test_session_id, test_session_span.id.to_s)
      expect(first_test_span).to have_test_tag(:test_module_id, test_module_span.id.to_s)
      expect(first_test_span).to have_test_tag(:test_suite_id, first_test_suite_span.id.to_s)
    end

    context "with runtime tag overrides configured" do
      around do |example|
        ClimateControl.modify(
          Datadog::CI::Ext::Settings::ENV_RUNTIME_TAGS => '{"os.version":"ubuntu-22.04","runtime.version":"3.2.0"}'
        ) do
          example.run
        end
      end

      it "sends test spans with overridden runtime tags" do
        rspec_session_run

        expect(test_spans).to all have_test_tag(:os_version, "ubuntu-22.04")
        expect(test_spans).to all have_test_tag(:runtime_version, "3.2.0")
      end
    end

    context "with failures" do
      it "creates test session span with failed state" do
        rspec_session_run(with_failed_test: true)

        expect(test_session_span).to have_fail_status
      end

      it "creates test module span with failed state" do
        rspec_session_run(with_failed_test: true)

        expect(test_module_span).to have_fail_status
      end

      it "creates test suite span with failed state" do
        rspec_session_run(with_failed_test: true)

        expect(first_test_suite_span).to have_fail_status
      end
    end

    context "with skipped test" do
      it "creates test span with skipped status" do
        rspec_session_run(with_skipped_test: true)

        skipped_test = test_spans.find { |span| span.name == "nested skipped" }
        expect(skipped_test).to have_skip_status
      end
    end

    context "with shared examples" do
      let!(:result) { rspec_session_run(with_shared_test: true) }
      let!(:spec) { result.spec }

      it "creates correct test spans connects all tests to a single test suite" do
        shared_test_spans = test_spans.filter { |test_span| test_span.name == "nested shared examples adds 1 and 1" }
        expect(shared_test_spans).to have(2).items

        shared_test_spans.each_with_index do |shared_test_span, index|
          expect(shared_test_span).to have_test_tag(:suite, "SomeTest at #{spec.file_path}")

          expect(shared_test_span).to have_test_tag(
            :parameters,
            "{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:1:#{2 + index}:1\"}}"
          )

          expect(shared_test_span).to have_test_tag(:source_start, "3")
          expect(shared_test_span).to have_test_tag(:source_end, "5")
        end

        expect(test_spans).to all have_test_tag(:test_suite_id, first_test_suite_span.id.to_s)
      end
    end

    context "with invalid end line" do
      it "creates test span without source end line" do
        rspec_session_run(with_invalid_end_line: true)

        invalid_end_line_test = test_spans.find { |span| span.name == "nested invalid end line" }
        expect(invalid_end_line_test).to have_pass_status
        expect(invalid_end_line_test).to have_test_tag(:source_start)
        expect(invalid_end_line_test).not_to have_test_tag(:source_end)
      end
    end

    context "with skipped test suite" do
      def rspec_skipped_session_run
        with_new_rspec_environment do
          RSpec.describe "SomeTest" do
            it "foo" do
              # DO NOTHING
            end
          end

          spec = RSpec.describe "SkippedTest" do
            context "nested" do
              it "skipped foo", skip: true do
                # DO NOTHING
              end

              it "pending fails" do
                pending("did not fix the math yet")
                expect(1).to eq(2)
              end
            end
          end

          options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none])

          stdout = StringIO.new
          stderr = StringIO.new
          ::RSpec::Core::Runner.new(options).run(stdout, stderr)

          OpenStruct.new(spec: spec, stdout: stdout, stderr: stderr)
        end
      end

      before do
        rspec_skipped_session_run
      end

      it "marks test session as passed" do
        expect(test_session_span).to have_pass_status
      end

      it "marks test suite as skipped" do
        skipped_suite = test_suite_spans.find do |suite_span|
          suite_span.get_tag(Datadog::CI::Ext::Test::TAG_SUITE).include?("SkippedTest")
        end

        expect(skipped_suite).to have_skip_status
      end
    end
  end

  context "with code coverage collected" do
    before do
      allow(Datadog::CI::Git::LocalRepository).to receive(:root).and_return(__dir__)
    end

    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
      let(:static_dependencies_tracking_enabled) { true }
    end

    it "collects code coverage" do
      rspec_session_run(with_failed_test: true, with_shared_context: true)

      expect(test_session_span).not_to be_nil
      expect(test_session_span).to have_test_tag(:code_coverage_enabled, "true")
      expect(test_session_span).to have_test_tag(:itr_test_skipping_type, "test")
      expect(test_session_span).to have_test_tag(:itr_test_skipping_enabled, "false")

      expect(test_spans).to have(3).items

      expect(coverage_events).to have(3).items
      expect_coverage_events_belong_to_session(test_session_span)
      expect_coverage_events_belong_to_suite(first_test_suite_span)
      expect_coverage_events_belong_to_tests(test_spans)
      expect_non_empty_coverages

      # collects coverage from shared context files
      shared_context_test = test_spans.find { |span| span.name == "nested is 42" }
      shared_context_coverage = find_coverage_for_test(shared_context_test)

      expect(shared_context_coverage.inspect_coverage.keys).to include(
        File.join(__dir__, "some_shared_context.rb")
      )

      if Datadog::CI::SourceCode::ISeqCollector::STATIC_DEPENDENCIES_EXTRACTION_AVAILABLE
        expect(shared_context_coverage.inspect_coverage.keys).to include(
          File.join(__dir__, "some_constants.rb")
        )
      end
    end
  end

  context "with code coverage disabled by DD_CIVISIBILITY_CODE_COVERAGE_ENABLED" do
    around do |example|
      ClimateControl.modify("DD_CIVISIBILITY_CODE_COVERAGE_ENABLED" => "false") { example.run }
    end

    before do
      allow(Datadog::CI::Git::LocalRepository).to receive(:root).and_return(__dir__)
    end

    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
      let(:tests_skipping_enabled) { true }
      let(:itr_skippable_tests) do
        Set.new([
          'SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo.{"arguments":{},"metadata":{"scoped_id":"1:1:1"}}'
        ])
      end
    end

    it "skips tests without collecting code coverage" do
      rspec_session_run(with_failed_test: true)

      expect(test_session_span).to have_test_tag(:code_coverage_enabled, "false")
      expect(test_session_span).to have_test_tag(:itr_test_skipping_enabled, "true")
      expect(test_session_span).to have_test_tag(:itr_tests_skipped, "true")

      expect(test_spans).to have(2).items
      itr_skipped_test = test_spans.find { |span| span.name == "nested foo" }
      expect(itr_skipped_test).to have_test_tag(:itr_skipped_by_itr, "true")

      expect(coverage_events).to be_empty
    end
  end

  context "with externally collected impacted files" do
    around do |example|
      local_repository = Datadog::CI::Git::LocalRepository
      if local_repository.instance_variable_defined?(:@prefix_to_root)
        local_repository.remove_instance_variable(:@prefix_to_root)
      end

      example.run
    ensure
      if local_repository.instance_variable_defined?(:@prefix_to_root)
        local_repository.remove_instance_variable(:@prefix_to_root)
      end
    end

    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
    end

    it "serializes documented path inputs when tests run from a subfolder" do
      repository_root = Datadog::CI::Git::LocalRepository.root
      working_directory = __dir__
      expected_absolute_file = "app/frontend/absolute/user_profile.tsx"
      expected_repository_relative_file = "app/frontend/repository/user_profile.html"
      expected_cwd_relative_file = "app/frontend/cwd/user_profile.js"
      expected_shared_file = "app/frontend/shared/user_profile.js"
      expected_explicit_cwd_file = Pathname.new(File.join(working_directory, "fixtures/missing.js"))
        .relative_path_from(Pathname.new(repository_root))
        .to_s

      absolute_file = File.join(repository_root, expected_absolute_file)
      repository_relative_file = expected_repository_relative_file
      cwd_relative_file = Pathname.new(File.join(repository_root, expected_cwd_relative_file))
        .relative_path_from(Pathname.new(working_directory))
        .to_s
      cwd_relative_shared_file = Pathname.new(File.join(repository_root, expected_shared_file))
        .relative_path_from(Pathname.new(working_directory))
        .to_s
      explicit_cwd_file = "./fixtures/missing.js"
      outside_file = File.join(File.dirname(repository_root), "outside.js")
      payload = nil

      Dir.chdir(working_directory) do
        with_new_rspec_environment do
          RSpec.describe "User profile feature" do
            before(:context) do
              Datadog::CI.active_test_suite.add_impacted_files([expected_shared_file])
            end

            before do
              Datadog::CI.active_test.add_impacted_files(
                [absolute_file, repository_relative_file]
              )
              Datadog::CI.active_test.add_impacted_files(
                [File.expand_path(explicit_cwd_file, Dir.pwd)]
              )
            end

            after do
              Datadog::CI.active_test.add_impacted_files(
                [cwd_relative_file, cwd_relative_shared_file].map do |path|
                  File.expand_path(path, Dir.pwd)
                end
              )
              Datadog::CI.active_test.add_impacted_files([outside_file])
            end

            it "renders the user profile" do
              # Capybara drives the browser here.
            end
          end

          options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none])
          ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
        end

        test_coverage = find_coverage_for_test(first_test_span)
        payload = MessagePack.unpack(MessagePack.pack(test_coverage))
      end

      expect(payload.fetch("files")).to include(
        {"filename" => expected_absolute_file},
        {"filename" => expected_repository_relative_file},
        {"filename" => expected_cwd_relative_file},
        {"filename" => expected_explicit_cwd_file},
        {"filename" => expected_shared_file}
      )
      expect(payload.fetch("files").count { |file| file["filename"] == expected_shared_file }).to eq(2)
      expect(payload.fetch("files")).not_to include({"filename" => "outside.js"}, {"filename" => ""})
    end

    it "rejects suite impacted files after the first test starts" do
      active_addition_error = nil
      late_addition_error = nil

      with_new_rspec_environment do
        RSpec.describe "User profile feature" do
          before do
            Datadog::CI.active_test_suite.add_impacted_files(
              ["app/frontend/active_suite_file.js"]
            )
          rescue => e
            active_addition_error = e
          end

          after(:context) do
            Datadog::CI.active_test_suite.add_impacted_files(
              ["app/frontend/late_suite_file.js"]
            )
          rescue => e
            late_addition_error = e
          end

          it("renders the user profile") {}
        end

        options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none])
        ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
      end

      expect(active_addition_error).to be_a(RuntimeError)
      expect(active_addition_error.message).to eq(
        "Custom impacted files must be added to a test suite before the first test in the suite starts"
      )
      expect(late_addition_error).to be_a(RuntimeError)
      expect(late_addition_error.message).to eq(
        "Custom impacted files must be added to a test suite before the first test in the suite starts"
      )
    end

    context "in suite skipping mode" do
      let(:tia_test_skipping_mode) { Datadog::CI::Ext::Test::TIATestSkippingMode::SUITE }

      it "writes suite and every test's impacted files in one deduplicated suite event" do
        suite_file = "app/frontend/suite.js"
        shared_file = "app/frontend/shared.js"
        first_test_file = "app/frontend/first_test.js"
        second_test_file = "app/frontend/second_test.js"
        late_suite_file = "app/frontend/late_suite.js"

        with_new_rspec_environment do
          RSpec.describe "User profile feature" do
            before(:context) do
              Datadog::CI.active_test_suite.add_impacted_files([suite_file, shared_file])
            end

            after(:context) do
              Datadog::CI.active_test_suite.add_impacted_files([late_suite_file])
            end

            after do
              Datadog::CI.active_test.add_impacted_files(
                [RSpec.current_example.metadata.fetch(:impacted_file), shared_file]
              )
            end

            it("renders the first profile", impacted_file: first_test_file) {}
            it("renders the second profile", impacted_file: second_test_file) {}
          end

          options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none])
          ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
        end

        expect(coverage_events).to have(1).item
        suite_coverage = coverage_events.first
        expect(suite_coverage.test_id).to be_nil
        expect(suite_coverage.inspect_coverage.keys).to include(
          suite_file,
          shared_file,
          first_test_file,
          second_test_file,
          late_suite_file
        )

        payload_files = MessagePack.unpack(MessagePack.pack(suite_coverage)).fetch("files")
        expected_files = [suite_file, shared_file, first_test_file, second_test_file, late_suite_file]
        expected_files.each do |file|
          expect(payload_files.count { |payload_file| payload_file["filename"] == file }).to eq(1)
        end
      end
    end
  end

  context "with context coverage from before(:context) hooks" do
    before do
      allow(Datadog::CI::Git::LocalRepository).to receive(:root).and_return(__dir__)
    end

    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
      # Explicitly disable static dependencies tracking to ensure
      # fixture files are only included via context coverage
      let(:static_dependencies_tracking_enabled) { false }
    end

    it "collects coverage from code executed in before(:context) hooks" do
      with_new_rspec_environment do
        # Load the helpers inside the RSpec environment
        require_relative "fixtures/user"
        require_relative "fixtures/order"

        RSpec.describe "ContextCoverageTest" do
          # Top-level before(:context) - executes before any test
          user = nil
          before(:context) do
            user = ContextCoverageHelper::User.new("John", "Doe")
            user.full_name
          end

          context "nested context" do
            # Nested before(:context) - executes before tests in this context
            order = nil
            before(:context) do
              order = ContextCoverageHelper::Order.new
              order.add_item(10)
              order.add_item(20)
              order.total
            end

            it "runs a simple test" do
              expect(1 + 1).to eq(2)
            end
          end
        end

        options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format documentation])
        stdout = StringIO.new
        stderr = StringIO.new
        ::RSpec::Core::Runner.new(options).run(stderr, stdout)
      end

      expect(test_session_span).not_to be_nil
      expect(test_session_span).to have_test_tag(:code_coverage_enabled, "true")

      expect(test_spans).to have(1).item
      expect(coverage_events).to have(1).item

      # Verify that the test coverage includes the fixture files
      # These files are only called in before(:context) hooks, not in the test itself
      test_span = test_spans.first
      test_coverage = find_coverage_for_test(test_span)

      expect(test_coverage.inspect_coverage.keys).to include(
        File.join(__dir__, "fixtures/user.rb"),
        File.join(__dir__, "fixtures/order.rb")
      )
    end
  end

  context "with suite mode coverage from before(:context) hooks" do
    before do
      allow(Datadog::CI::Git::LocalRepository).to receive(:root).and_return(__dir__)
    end

    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
      let(:tests_skipping_enabled) { true }
      let(:tia_test_skipping_mode) { Datadog::CI::Ext::Test::TIATestSkippingMode::SUITE }
      let(:static_dependencies_tracking_enabled) { false }
    end

    it "collects suite coverage including before(:all) and before(:context) hooks" do
      with_new_rspec_environment do
        require_relative "fixtures/user"
        require_relative "fixtures/order"

        RSpec.describe "SuiteModeContextCoverageTest" do
          before(:all) do
            user = ContextCoverageHelper::User.new("John", "Doe")
            user.full_name
          end

          context "nested context" do
            before(:context) do
              order = ContextCoverageHelper::Order.new
              order.add_item(10)
              order.total
            end

            it "runs a simple test" do
              expect(1 + 1).to eq(2)
            end
          end
        end

        options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format documentation])
        stdout = StringIO.new
        stderr = StringIO.new
        ::RSpec::Core::Runner.new(options).run(stderr, stdout)
      end

      expect(test_spans).to have(1).item
      expect(coverage_events).to have(1).item

      coverage_event = coverage_events.first
      expect(coverage_event.test_id).to be_nil
      expect(coverage_event.test_session_id).to eq(test_session_span.id.to_s)
      expect(coverage_event.test_suite_id).to eq(first_test_suite_span.id.to_s)
      expect(coverage_event.inspect_coverage.keys).to include(
        File.join(__dir__, "fixtures/user.rb"),
        File.join(__dir__, "fixtures/order.rb")
      )
    end
  end

  context "with nested sibling contexts and outer before(:context) hooks" do
    before do
      allow(Datadog::CI::Git::LocalRepository).to receive(:root).and_return(__dir__)
    end

    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
      # Explicitly disable static dependencies tracking to ensure
      # fixture files are only included via context coverage
      let(:static_dependencies_tracking_enabled) { false }
    end

    it "includes outer context coverage in all nested sibling contexts" do
      with_new_rspec_environment do
        # Load the helpers inside the RSpec environment
        require_relative "fixtures/outer_context"
        require_relative "fixtures/user"
        require_relative "fixtures/order"

        RSpec.describe "OuterContextCoverageTest" do
          # Outer before(:context) - executes code in outer_context.rb
          before(:context) do
            ContextCoverageHelper::OuterContext.setup
          end

          context "first nested context" do
            before(:context) do
              user = ContextCoverageHelper::User.new("John", "Doe")
              user.full_name
            end

            it "runs first test" do
              expect(1 + 1).to eq(2)
            end
          end

          context "second nested context" do
            before(:context) do
              order = ContextCoverageHelper::Order.new
              order.add_item(10)
            end

            it "runs second test" do
              expect(2 + 2).to eq(4)
            end
          end
        end

        options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format documentation])
        stdout = StringIO.new
        stderr = StringIO.new
        ::RSpec::Core::Runner.new(options).run(stderr, stdout)
      end

      expect(test_session_span).not_to be_nil
      expect(test_spans).to have(2).items
      expect(coverage_events).to have(2).items

      first_test = test_spans.find { |span| span.name.include?("first") }
      second_test = test_spans.find { |span| span.name.include?("second") }

      expect(first_test).not_to be_nil, "Could not find first test. Test names: #{test_spans.map(&:name).inspect}"
      expect(second_test).not_to be_nil, "Could not find second test. Test names: #{test_spans.map(&:name).inspect}"

      first_coverage = find_coverage_for_test(first_test)
      second_coverage = find_coverage_for_test(second_test)

      outer_context_file = File.join(__dir__, "fixtures/outer_context.rb")

      # Both tests should include outer context coverage
      expect(first_coverage.inspect_coverage.keys).to include(outer_context_file)
      expect(second_coverage.inspect_coverage.keys).to include(outer_context_file)

      # Both tests should also have their own nested context's fixture files
      expect(first_coverage.inspect_coverage.keys).to include(File.join(__dir__, "fixtures/user.rb"))
      expect(second_coverage.inspect_coverage.keys).to include(File.join(__dir__, "fixtures/order.rb"))
    end
  end

  context "with nested contexts without tests and a test outside of contexts" do
    before do
      allow(Datadog::CI::Git::LocalRepository).to receive(:root).and_return(__dir__)
    end

    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
      # Explicitly disable static dependencies tracking to ensure
      # fixture files are only included via context coverage
      let(:static_dependencies_tracking_enabled) { false }
    end

    it "test outside contexts does not include context coverage" do
      with_new_rspec_environment do
        # Load the helpers inside the RSpec environment
        require_relative "fixtures/outer_context"
        require_relative "fixtures/user"

        RSpec.describe "ContextsWithoutTestsTest" do
          # Outer before(:context) - executes code in outer_context.rb
          before(:context) do
            ContextCoverageHelper::OuterContext.setup
          end

          context "outer context without tests" do
            before(:context) do
              user = ContextCoverageHelper::User.new("John", "Doe")
              user.full_name
            end

            context "inner context without tests" do
              # No tests here, just nested context
              before(:context) do
                order = ContextCoverageHelper::Order.new
                order.add_item(10)
              end
            end
          end

          # This test is NOT inside any nested context
          it "runs outside of nested contexts" do
            expect(1 + 1).to eq(2)
          end
        end

        options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format documentation])
        stdout = StringIO.new
        stderr = StringIO.new
        ::RSpec::Core::Runner.new(options).run(stderr, stdout)
      end

      expect(test_session_span).not_to be_nil
      expect(test_spans).to have(1).item
      expect(coverage_events).to have(1).item

      test_span = test_spans.first
      test_coverage = find_coverage_for_test(test_span)

      outer_context_file = File.join(__dir__, "fixtures/outer_context.rb")
      user_file = File.join(__dir__, "fixtures/user.rb")

      # The test outside of nested contexts should NOT have coverage from those contexts
      # It should only have coverage from its own execution
      expect(test_coverage.inspect_coverage.keys).not_to include(user_file),
        "Test should not include user.rb from nested context's before(:context)"

      # But it SHOULD include outer_context.rb because the test is still
      # inside the top-level describe block which has before(:context)
      expect(test_coverage.inspect_coverage.keys).to include(outer_context_file),
        "Test should include outer_context.rb from top-level before(:context)"
    end
  end

  context "with debug logging enabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }
    end

    it "works with " do
      expect do
        with_new_rspec_environment do
          # Enable debug logging INSIDE the rspec environment to ensure it's active
          # when the test examples run
          original_level = Datadog.logger.level
          Datadog.logger.level = Logger::DEBUG

          RSpec.describe "DebugLoggingTest" do
            context "nested context" do
              it "runs without stack overflow" do
                expect(1 + 1).to eq(2)
              end
            end
          end

          options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format documentation])
          stdout = StringIO.new
          stderr = StringIO.new
          ::RSpec::Core::Runner.new(options).run(stderr, stdout)

          Datadog.logger.level = original_level
        end
      end.not_to raise_error

      expect(test_spans).to have(1).item
      expect(first_test_span).to have_pass_status
    end
  end

  context "when skipping tests" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:itr_enabled) { true }
      let(:tests_skipping_enabled) { true }

      let(:test_management_enabled) { true }
    end

    context "skipped a single test" do
      let(:itr_skippable_tests) do
        Set.new([
          'SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo.{"arguments":{},"metadata":{"scoped_id":"1:1:1"}}'
        ])
      end

      it "skips test" do
        result = rspec_session_run(with_failed_test: true)

        expect(test_spans).to have(2).items
        expect(test_spans).to have_tag_values_no_order(:status, ["skip", "fail"])

        itr_skipped_test = test_spans.find { |span| span.name == "nested foo" }
        expect(itr_skipped_test).to have_test_tag(:itr_skipped_by_itr, "true")

        expect(result.stdout.string).to include("Datadog Test Optimization Summary:")
        expect(result.stdout.string).to include("1 skipped by test impact analysis")
      end

      it "runs context hooks" do
        rspec_session_run(with_failed_test: true)

        expect(before_all_spy).to have_received(:call)
        expect(before_context_spy).to have_received(:call)
      end

      it "sends test session level tags" do
        rspec_session_run(with_failed_test: true)

        expect(test_session_span).to have_test_tag(:itr_test_skipping_enabled, "true")
        expect(test_session_span).to have_test_tag(:itr_test_skipping_type, "test")
        expect(test_session_span).to have_test_tag(:itr_tests_skipped, "true")
        expect(test_session_span).to have_test_tag(:itr_test_skipping_count, 1)
      end

      it "propagates test skipping enabled tag to child events" do
        rspec_session_run(with_failed_test: true)

        expect([test_module_span, first_test_suite_span]).to all(
          have_test_tag(:itr_test_skipping_enabled, "true")
        )
        expect(test_spans).to all have_test_tag(:itr_test_skipping_enabled, "true")
      end
    end

    context "skipped a whole test suite" do
      let(:tia_test_skipping_mode) { Datadog::CI::Ext::Test::TIATestSkippingMode::SUITE }
      let(:itr_skippable_suites) do
        Set.new(["SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb"])
      end

      it "skips the suite at the existing suite boundary" do
        rspec_session_run(with_failed_test: true)

        expect(test_spans).to be_empty
        expect(test_suite_spans).to have(1).item
        expect(first_test_suite_span).to have_skip_status
        expect(first_test_suite_span).to have_test_tag(:itr_skipped_by_itr, "true")

        expect(before_all_spy).not_to have_received(:call)
        expect(before_context_spy).not_to have_received(:call)

        expect(test_session_span).to have_test_tag(:itr_test_skipping_enabled, "true")
        expect(test_session_span).to have_test_tag(:itr_test_skipping_type, "suite")
        expect(test_session_span).to have_test_tag(:itr_tests_skipped, "true")
        expect(test_session_span).to have_test_tag(:itr_test_skipping_count, 1)
      end

      it "runs the suite when an example is unskippable" do
        rspec_session_run(with_failed_test: true, unskippable: {test: true})

        expect(test_spans).to have(2).items
        expect(test_spans).to have_tag_values_no_order(:status, ["pass", "fail"])
        expect(first_test_suite_span).not_to have_test_tag(:itr_skipped_by_itr)
        expect(first_test_suite_span).to have_test_tag(:itr_forced_run, "true")
        expect(first_test_suite_span).to have_test_tag(:itr_unskippable, "true")
        expect(test_session_span).to have_test_tag(:itr_tests_skipped, "false")
        expect(test_session_span).to have_test_tag(:itr_test_skipping_count, 0)
      end
    end

    context "skipped all tests" do
      let(:itr_skippable_tests) do
        Set.new([
          'SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo.{"arguments":{},"metadata":{"scoped_id":"1:1:1"}}',
          'SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested fails.{"arguments":{},"metadata":{"scoped_id":"1:1:2"}}'
        ])
      end

      it "skips tests and suite" do
        rspec_session_run(with_failed_test: true)

        expect(test_spans).to have(2).items
        expect(test_spans).to all have_skip_status
        expect(test_spans).to all have_test_tag(:itr_skipped_by_itr, "true")
        expect(first_test_suite_span).to have_skip_status
      end

      it "sends test session level tags" do
        rspec_session_run(with_failed_test: true)

        expect(test_session_span).to have_test_tag(:itr_tests_skipped, "true")
        expect(test_session_span).to have_test_tag(:itr_test_skipping_count, 2)
      end

      it "does not run context hooks" do
        rspec_session_run(with_failed_test: true)

        expect(before_all_spy).not_to have_received(:call)
        expect(before_context_spy).not_to have_received(:call)
      end

      it "runs top-level hook when there is a test not skipped by datadog, but it skips hooks for the context where all tests are skipped" do
        rspec_session_run(with_failed_test: true, with_test_outside_context: true)

        expect(before_all_spy).to have_received(:call)
        expect(before_context_spy).not_to have_received(:call)
      end

      it "runs context hook if any test is marked unskippable" do
        rspec_session_run(with_failed_test: true, unskippable: {test: true})

        expect(before_all_spy).to have_received(:call)
        expect(before_context_spy).to have_received(:call)
      end

      context "but some test is an attempt to fix" do
        let(:test_properties) do
          {
            "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo." => {
              "quarantined" => false,
              "disabled" => false,
              "attempt_to_fix" => true
            }
          }
        end

        it "does not skip context hooks" do
          rspec_session_run(with_failed_test: true)

          expect(before_context_spy).to have_received(:call)
        end
      end

      context "but some tests are unskippable" do
        context "when a test is unskippable" do
          it "runs the test and adds forced run tag" do
            rspec_session_run(with_failed_test: true, unskippable: {test: true})

            expect(test_spans).to have(2).items
            expect(test_spans).to have_tag_values_no_order(:status, ["skip", "pass"])

            itr_unskippable_test = test_spans.find { |span| span.name == "nested foo" }
            expect(itr_unskippable_test).not_to have_test_tag(:itr_skipped_by_itr)
            expect(itr_unskippable_test).to have_test_tag(:itr_forced_run, "true")

            itr_skipped_test = test_spans.find { |span| span.name == "nested fails" }
            expect(itr_skipped_test).to have_test_tag(:itr_skipped_by_itr, "true")

            expect(test_session_span).to have_test_tag(:itr_tests_skipped, "true")
            expect(test_session_span).to have_test_tag(:itr_test_skipping_count, 1)
          end
        end

        context "when a context is unskippable" do
          it "runs all tests in context and adds forced run tag" do
            rspec_session_run(with_failed_test: true, unskippable: {context: true})

            expect(test_spans).to have(2).items
            expect(test_spans).to have_tag_values_no_order(:status, ["fail", "pass"])
            expect(test_spans).to all have_test_tag(:itr_forced_run, "true")

            expect(test_session_span).to have_test_tag(:itr_tests_skipped, "false")
            expect(test_session_span).to have_test_tag(:itr_test_skipping_count, 0)
          end
        end

        context "when a suite is unskippable" do
          it "runs all tests in context and adds forced run tag" do
            rspec_session_run(with_failed_test: true, unskippable: {suite: true})

            expect(test_spans).to have(2).items
            expect(test_spans).to have_tag_values_no_order(:status, ["fail", "pass"])
            expect(test_spans).to all have_test_tag(:itr_forced_run, "true")

            expect(test_session_span).to have_test_tag(:itr_tests_skipped, "false")
            expect(test_session_span).to have_test_tag(:itr_test_skipping_count, 0)
          end
        end
      end
    end
  end

  context "with dry run" do
    context "normal instrumentation" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:integration_options) { {service_name: "lspec"} }
      end

      it "does not instrument test session" do
        rspec_session_run(dry_run: true)

        expect(test_session_span).to be_nil
        expect(test_spans).to be_empty
      end
    end

    context "when dry run is enabled for rspec" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:integration_options) { {service_name: "lspec", dry_run_enabled: true} }
      end

      it "instruments test session" do
        rspec_session_run(dry_run: true)

        expect(test_session_span).not_to be_nil
        expect(test_spans).not_to be_empty
      end
    end
  end

  [false, true].each do |dynamic_atr|
    context "when a failed test skips its retry with dynamic ATR #{dynamic_atr}" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:flaky_test_retries_enabled) { true }
        let(:retry_failed_tests_max_attempts) { 2 }
      end

      before do
        Datadog.configure do |configuration|
          configuration.ci.dynamic_atr_enabled = dynamic_atr
          configuration.ci.dynamic_atr_buckets = [2, 2, 2, 2, 2]
        end
      end

      it "stops after the skip and preserves the original failure" do
        attempts = 0
        with_new_rspec_environment do
          example_group = RSpec.describe "Skipped retry" do
            it "fails then skips" do
              attempts += 1
              skip "retry skipped" if attempts > 1
              raise "original failure"
            end
          end

          options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none])
          output = StringIO.new
          expect(::RSpec::Core::Runner.new(options).run(output, output)).to eq(1)
          expect(example_group.examples.first.exception.message).to eq("original failure")
        end

        expect(test_spans.map { |span| span.get_tag("test.status") }).to eq(%w[fail skip])
        expect(test_spans.last.get_tag("test.final_status")).to eq("fail")
        expect(test_spans.last.get_tag("test.has_failed_all_retries")).to be_nil
        expect(test_suite_spans.first).to have_fail_status
        expect(test_session_span).to have_fail_status
      end
    end
  end

  context "session with flaky spec and failed test retries enabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:flaky_test_retries_enabled) { true }
    end

    it "retries test until it passes" do
      result = rspec_session_run(with_flaky_test: true)

      # 1 initial run of flaky test + 4 retries until pass + 1 passing test = 6 spans
      expect(test_spans).to have(6).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(4).items
      expect(passed_spans).to have(2).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }
      expect(test_spans_by_test_name["nested flaky"]).to have(5).items

      # check that let values are cleared between retries
      let_values = test_spans_by_test_name["nested flaky"].map { |span| span.get_tag("let_value") }
      expect(let_values).to eq([1, 2, 3, 4, 5])

      # check that instance variables set during an attempt are cleared between retries,
      # while those set in before(:context) are kept
      memoized_values = test_spans_by_test_name["nested flaky"].map { |span| span.get_tag("memoized_value") }
      expect(memoized_values).to eq([1, 2, 3, 4, 5])
      before_context_values = test_spans_by_test_name["nested flaky"].map { |span| span.get_tag("before_context_value") }
      expect(before_context_values).to eq(["set in before(:context)"] * 5)

      # count how many spans were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(4)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq([Datadog::CI::Ext::Test::RetryReason::RETRY_FAILED] * 4)

      # check that we set final status on last retry - once for flaky test, once for normal test
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(2)

      expect(test_spans_by_test_name["nested foo"]).to have(1).item

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status

      expect(result.stdout.string).to include("Retried 4 times by Datadog Auto Test Retries")
      expect(result.stdout.string).to include("Results were: 3 / 4 fail, 1 / 4 pass")
      expect(result.stdout.string).to include("Flaky test detected")

      expect(result.stdout.string).to include("Datadog Test Optimization Summary:")
      expect(result.stdout.string).to include("1 flaky detected")
    end

    it "runs metadata-filtered context hooks once per attempt" do
      hook_calls = []
      attempts = 0

      exit_code = with_new_rspec_environment do
        RSpec.configure do |config|
          config.before(:context, retry_context: true) { hook_calls << :before_context }
          config.after(:context, retry_context: true) { hook_calls << :after_context }
        end

        RSpec.describe "Filtered context hooks" do
          it "passes on its third attempt", retry_context: true do
            hook_calls << :example
            attempts += 1
            expect(attempts).to eq(3)
          end
        end

        options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format progress])
        ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
      end

      expect(attempts).to eq(3)
      expect(hook_calls).to eq([:before_context, :example, :after_context] * 3)
      expect(exit_code).to eq(0)
      expect(test_spans).to have(3).items
    end
  end

  context "session with flaky spec and failed test retries enabled with insufficient retries limit" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:flaky_test_retries_enabled) { true }
      let(:retry_failed_tests_max_attempts) { 3 }
    end

    it "retries test until it passes" do
      rspec_session_run(with_flaky_test: true)

      # 1 initial run of flaky test + 3 unsuccessful retries + 1 passing test = 5 spans
      expect(test_spans).to have(5).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(4).items
      expect(passed_spans).to have(1).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }
      expect(test_spans_by_test_name["nested flaky"]).to have(4).items

      # count how many spans were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(3)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq([Datadog::CI::Ext::Test::RetryReason::RETRY_FAILED] * 3)

      # check that we set final status on last retry

      # there is one test that passed and was not retried
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      # there is one test that failed on all retries
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(1)

      expect(test_spans_by_test_name["nested foo"]).to have(1).item

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_fail_status

      expect(test_session_span).to have_fail_status
    end
  end

  context "session with flaky and failed specs and failed test retries enabled with low overall retries limit" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }

      let(:flaky_test_retries_enabled) { true }
      let(:retry_failed_tests_total_limit) { 1 }
    end

    it "retries failed test with no success and bails out of retrying flaky test" do
      rspec_session_run(with_flaky_test: true, with_failed_test: true)

      # 1 passing test + 1 failed test + 5 unsuccessful retries + 1 failed run of flaky test without retries = 8 spans
      expect(test_spans).to have(8).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(7).items
      expect(passed_spans).to have(1).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }

      # it bailed out of retrying flaky test because global failed tests limit was exhausted already
      expect(test_spans_by_test_name["nested flaky"]).to have(1).item

      # count how many spans were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(5)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq([Datadog::CI::Ext::Test::RetryReason::RETRY_FAILED] * 5)

      # check that we set final status on last retry for both failed tests
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(2)

      # there is one test that passed and was not retried
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      # it retried failing test 5 times
      expect(test_spans_by_test_name["nested fails"]).to have(6).items

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_fail_status

      expect(test_session_span).to have_fail_status
    end
  end

  context "session that is canceled during the test execution" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }
    end

    it "does not report the test that failed when RSpec was quitting" do
      rspec_session_run(with_canceled_test: true)

      expect(test_spans).to have(2).items
      test_spans.each do |test_span|
        expect(test_span).not_to have_test_tag(:status, "fail")
        expect(test_span.status).to eq(0)
      end
    end
  end

  context "session with early flake detection enabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
      let(:known_tests) { Set.new(["SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested fails."]) }
    end

    it "retries the new test nine times" do
      result = rspec_session_run(with_failed_test: true)

      # 1 passing test + 9 new test retries + 1 failed test run = 11 spans
      expect(test_spans).to have(11).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(1).items
      expect(passed_spans).to have(10).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }

      # it retried the new test nine times
      expect(test_spans_by_test_name["nested foo"]).to have(10).item

      # count how many tests were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(9)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq([Datadog::CI::Ext::Test::RetryReason::RETRY_DETECT_FLAKY] * 9)

      # count how many tests were marked as new
      new_tests_count = test_spans.count { |span| span.get_tag("test.is_new") == "true" }
      expect(new_tests_count).to eq(10)

      # check final statuses
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(1)

      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_fail_status

      expect(test_session_span).to have_fail_status
      expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")

      # validate that we have the Datadog's output
      expect(result.stdout.string).to include("Retried 9 times by Datadog Early Flake Detection")
      expect(result.stdout.string).to include("Results were: 9 / 9 pass")
    end

    context "when test is slower than 5 seconds" do
      before do
        allow_any_instance_of(Datadog::CI::Test).to receive(:peek_duration).and_return(6.0)
      end

      it "retries the new test four times" do
        rspec_session_run(with_failed_test: true)

        # 1 passing test + 4 new test retries + 1 failed test run = 6 spans
        expect(test_spans).to have(6).items

        test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }
        # it retried the new test four times
        expect(test_spans_by_test_name["nested foo"]).to have(5).item

        # count how many spans were marked as retries
        retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
        expect(retries_count).to eq(4)

        # check retry reasons
        retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
        expect(retry_reasons).to eq([Datadog::CI::Ext::Test::RetryReason::RETRY_DETECT_FLAKY] * 4)

        # count how many tests were marked as new
        new_tests_count = test_spans.count { |span| span.get_tag("test.is_new") == "true" }
        expect(new_tests_count).to eq(5)

        # check final statuses
        final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
        expect(final_status_fail_tests).to eq(1)

        final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
        expect(final_status_pass_tests).to eq(1)

        expect(test_suite_spans).to have(1).item
        expect(test_session_span).to have_fail_status
        expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")
      end
    end

    context "when test is slower than 10 minutes" do
      before do
        allow_any_instance_of(Datadog::CI::Test).to receive(:peek_duration).and_return(601.0)
      end

      it "doesn't retry the new test" do
        rspec_session_run(with_failed_test: true)

        # 1 passing test + 1 failed test run = 2 spans
        expect(test_spans).to have(2).items

        test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }
        # it retried the new test 0 times
        expect(test_spans_by_test_name["nested foo"]).to have(1).item

        # count how many spans were marked as retries
        retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
        expect(retries_count).to eq(0)

        # count how many tests were marked as new
        new_tests_count = test_spans.count { |span| span.get_tag("test.is_new") == "true" }
        expect(new_tests_count).to eq(1)

        # check final statuses
        final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
        expect(final_status_fail_tests).to eq(1)

        final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
        expect(final_status_pass_tests).to eq(1)

        expect(test_suite_spans).to have(1).item
        expect(test_session_span).to have_fail_status
        expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")
      end
    end
  end

  context "session with early flake detection enabled but unique tests set is empty" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
    end

    it "doesn't retry" do
      rspec_session_run

      expect(test_spans).to have(1).item

      # count how many spans were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(0)

      # count how many tests were marked as new
      new_tests_count = test_spans.count { |span| span.get_tag("test.is_new") == "true" }
      expect(new_tests_count).to eq(0)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")
      expect(test_session_span).to have_test_tag(:early_flake_abort_reason, "faulty")
    end
  end

  context "session with early flake detection enabled and retrying failed tests enabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
      let(:known_tests) { Set.new(["SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested flaky."]) }

      let(:flaky_test_retries_enabled) { true }
    end

    it "retries the new test nine times and the flaky test until it passes" do
      rspec_session_run(with_flaky_test: true)

      # 1 initial run of flaky test + 4 retries until pass + 1 passing new test + 9 new test retries = 15 spans
      expect(test_spans).to have(15).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(4).items
      expect(passed_spans).to have(11).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }
      expect(test_spans_by_test_name["nested flaky"]).to have(5).items
      expect(test_spans_by_test_name["nested foo"]).to have(10).item

      # count how many spans were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(13)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact.sort
      expect(retry_reasons).to eq(
        ([Datadog::CI::Ext::Test::RetryReason::RETRY_FAILED] * 4) +
          ([Datadog::CI::Ext::Test::RetryReason::RETRY_DETECT_FLAKY] * 9)
      )

      # count how many tests were marked as new
      new_tests_count = test_spans.count { |span| span.get_tag("test.is_new") == "true" }
      expect(new_tests_count).to eq(10)

      # check final statuses
      # 0 failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(0)

      # 2 passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(2)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")
    end
  end

  context "session with early flake detection enabled and retrying failed tests enabled and both tests are new" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
      # avoid bailing out of EFD
      let(:faulty_session_threshold) { 75 }
      let(:known_tests) do
        Set.new(
          [
            "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested x."
          ]
        )
      end

      let(:flaky_test_retries_enabled) { true }
    end

    it "retries both new tests, stopping the flaky one early once flakiness is detected" do
      rspec_session_run(with_flaky_test: true)

      # 1 initial run of flaky test + 4 retries (stop on first pass) + 1 passing new test + 9 new test retries = 15 spans
      expect(test_spans).to have(15).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(4).items
      expect(passed_spans).to have(11).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }
      expect(test_spans_by_test_name["nested flaky"]).to have(5).items
      expect(test_spans_by_test_name["nested foo"]).to have(10).item

      # count how many spans were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(13)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq([Datadog::CI::Ext::Test::RetryReason::RETRY_DETECT_FLAKY] * 13)

      # count how many tests were marked as new
      new_tests_count = test_spans.count { |span| span.get_tag("test.is_new") == "true" }
      expect(new_tests_count).to eq(15)

      # check final statuses
      # 0 failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(0)

      # 2 passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(2)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")
    end
  end

  context "session with early flake detection enabled and both tests are new and faulty percentage is reached" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
      let(:faulty_session_threshold) { 30 }
      let(:known_tests) do
        Set.new(
          [
            "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested x."
          ]
        )
      end
    end

    it "retries first test only and then bails out of retrying new tests" do
      rspec_session_run(with_flaky_test: true)

      # 1 initial run of passing test + 9 retries + 1 flaky test = 11 spans
      expect(test_spans).to have(11).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(1).items
      expect(passed_spans).to have(10).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }
      expect(test_spans_by_test_name["nested flaky"]).to have(1).item
      expect(test_spans_by_test_name["nested foo"]).to have(10).items

      # count how many spans were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(9)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq([Datadog::CI::Ext::Test::RetryReason::RETRY_DETECT_FLAKY] * 9)

      # count how many tests were marked as new
      new_tests_count = test_spans.count { |span| span.get_tag("test.is_new") == "true" }
      expect(new_tests_count).to eq(11)

      # no attempt_to_fix_passed tags as the test was not retried because of attempt_to_fix tag
      fix_passed_tests_count = test_spans.count { |span| span.get_tag("test.test_management.attempt_to_fix_passed") }
      expect(fix_passed_tests_count).to eq(0)

      # check final statuses
      # 1 test failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(1)

      # 1 test passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_fail_status

      expect(test_session_span).to have_fail_status
      expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")
      expect(test_session_span).to have_test_tag(:early_flake_abort_reason, "faulty")
    end
  end

  context "session with early flake detection enabled and test fails on last retry" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
      let(:known_tests) { Set.new(["SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo."]) }

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
    end

    it "retries the new test nine times" do
      result = rspec_session_run(with_flaky_test_that_fails_once: true)

      # 1 passing test + 1 flaky test run + 9 new test retries = 11 spans
      expect(test_spans).to have(11).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(1).items
      expect(passed_spans).to have(10).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }
      expect(test_spans_by_test_name["nested foo"]).to have(1).item
      expect(test_spans_by_test_name["nested flaky that fails once"]).to have(10).items

      # count how many tests were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(9)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq([Datadog::CI::Ext::Test::RetryReason::RETRY_DETECT_FLAKY] * 9)

      # count how many tests were marked as new
      new_tests_count = test_spans.count { |span| span.get_tag("test.is_new") == "true" }
      expect(new_tests_count).to eq(10)

      # check final statuses
      # no tests failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(0)

      # 2 tests passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(2)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")

      expect(result.stdout.string).to include("Datadog Test Optimization Summary:")
      expect(result.stdout.string).to include("1 flaky detected")
    end
  end

  context "session with early flake detection and ITR enabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
      let(:faulty_session_threshold) { 30 }
      let(:known_tests) do
        Set.new(
          [
            "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested x."
          ]
        )
      end

      let(:itr_enabled) { true }
      let(:code_coverage_enabled) { true }
      let(:tests_skipping_enabled) { true }
      let(:itr_skippable_tests) do
        Set.new([
          'SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo.{"arguments":{},"metadata":{"scoped_id":"1:1:1"}}'
        ])
      end
    end

    it "skips the test even though it wasn't known" do
      rspec_session_run

      # 1 test skipped by ITR
      expect(test_spans).to have(1).items
      test_span = test_spans.first

      expect(test_span).to have_skip_status
      expect(test_span).not_to have_test_tag(:is_retry)
      # skipped test is not marked as new
      expect(test_span).not_to have_test_tag(:is_new)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_skip_status

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:early_flake_enabled, "true")
    end
  end

  context "session with test management enabled and failing test is quarantined" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:test_management_enabled) { true }
      let(:test_properties) do
        {
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested fails." => {
            "quarantined" => true
          }
        }
      end
    end

    it "preserves quarantine and remote-disabled retries across setup and cleanup reconfiguration" do
      original = Datadog.send(:components)
      result = rspec_session_run(with_failed_test: true, with_reconfiguration: true)

      expect(Datadog.send(:components)).to equal(original)
      expect(test_spans).to have(2).items
      test_spans.each do |test_span|
        expect(test_span).to have_test_tag(:test_session_id, test_session_span.id.to_s)
        expect(test_span).to have_test_tag(:test_module_id, test_module_span.id.to_s)
        expect(test_span).not_to have_test_tag(:is_retry)
      end

      quarantined_test = test_spans.find { |test_span| test_span.name == "nested fails" }
      expect(quarantined_test).to have_test_tag(:is_quarantined)
      expect(quarantined_test).to have_fail_status
      expect(test_session_span).to have_pass_status
      expect(result.stdout.string).to include("0 failures")
    end

    it "runs failing test but ignores its failure" do
      result = rspec_session_run(with_failed_test: true)

      expect(test_spans).to have(2).items
      quarantined_test_span = test_spans.find { |span| span.name == "nested fails" }

      expect(quarantined_test_span).to have_fail_status
      expect(quarantined_test_span).to have_test_tag(:is_quarantined)
      expect(quarantined_test_span).not_to have_test_tag(:is_test_disabled)
      expect(quarantined_test_span).not_to have_test_tag(:is_attempt_to_fix)

      # check final statuses
      # no tests failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(0)

      # 2 tests passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(2)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:test_management_enabled, "true")
      expect(result.stdout.string).to include("Test was quarantined by Datadog Flaky Test Management")

      expect(result.stdout.string).to include("Datadog Test Optimization Summary:")
      expect(result.stdout.string).to include("1 quarantined")
    end
  end

  context "session with test management enabled and failing test is disabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:test_management_enabled) { true }
      let(:test_properties) do
        {
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested fails." => {
            "quarantined" => false,
            "disabled" => true
          }
        }
      end
    end

    it "runs failing test but ignores its failure" do
      rspec_session_run(with_failed_test: true)

      expect(test_spans).to have(2).items
      disabled_test_span = test_spans.find { |span| span.name == "nested fails" }

      expect(disabled_test_span).to have_skip_status
      expect(disabled_test_span).to have_test_tag(:skip_reason, "Flaky test is disabled by Datadog")
      expect(disabled_test_span).not_to have_test_tag(:is_quarantined)
      expect(disabled_test_span).to have_test_tag(:is_test_disabled)
      expect(disabled_test_span).not_to have_test_tag(:is_attempt_to_fix)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      # check final statuses
      # no tests failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(0)

      # one test passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      # disabled test is skipped
      final_status_skip_tests = test_spans.count { |span| span.get_tag("test.final_status") == "skip" }
      expect(final_status_skip_tests).to eq(1)

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:test_management_enabled, "true")
    end
  end

  context "session with test management enabled and all tests are disabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:test_management_enabled) { true }
      let(:test_properties) do
        {
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo." => {
            "quarantined" => false,
            "disabled" => true
          },
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested fails." => {
            "quarantined" => false,
            "disabled" => true
          }
        }
      end
    end

    it "skips tests and suite" do
      rspec_session_run(with_failed_test: true)

      expect(test_spans).to have(2).items
      expect(test_spans).to all have_skip_status
      expect(test_spans).to all have_test_tag(:is_test_disabled)
      expect(first_test_suite_span).to have_skip_status
    end

    it "does not run context hooks" do
      rspec_session_run(with_failed_test: true)

      expect(before_all_spy).not_to have_received(:call)
      expect(before_context_spy).not_to have_received(:call)
    end

    it "runs top-level hook when there is a test not disabled by test management, but it skips hooks for the context where all tests are disabled" do
      rspec_session_run(with_failed_test: true, with_test_outside_context: true)

      expect(before_all_spy).to have_received(:call)
      expect(before_context_spy).not_to have_received(:call)
    end

    context "but some test is an attempt to fix" do
      let(:test_properties) do
        {
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo." => {
            "quarantined" => false,
            "disabled" => true,
            "attempt_to_fix" => true
          },
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested fails." => {
            "quarantined" => false,
            "disabled" => true
          }
        }
      end

      it "does not skip context hooks because attempt_to_fix test should run" do
        rspec_session_run(with_failed_test: true)

        expect(before_all_spy).to have_received(:call)
        expect(before_context_spy).to have_received(:call)
      end
    end
  end

  context "session with test management enabled and a test is both disabled and attempt_to_fix" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:test_management_enabled) { true }
      let(:test_properties) do
        {
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo." => {
            "quarantined" => false,
            "disabled" => true,
            "attempt_to_fix" => true
          }
        }
      end
    end

    it "runs the test and retries it" do
      result = rspec_session_run

      # 1 original execution and 12 retries (attempt_to_fix_retries_count)
      expect(test_spans).to have(attempt_to_fix_retries_count + 1).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(0).items
      expect(passed_spans).to have(attempt_to_fix_retries_count + 1).items

      # count how many tests were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(attempt_to_fix_retries_count)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq(["attempt_to_fix"] * attempt_to_fix_retries_count)

      # count how many tests were marked as attempt_to_fix
      attempt_to_fix_count = test_spans.count { |span| span.get_tag("test.test_management.is_attempt_to_fix") == "true" }
      expect(attempt_to_fix_count).to eq(attempt_to_fix_retries_count + 1)

      # count how many tests were marked as disabled
      disabled_count = test_spans.count { |span| span.get_tag("test.test_management.is_test_disabled") == "true" }
      expect(disabled_count).to eq(attempt_to_fix_retries_count + 1)

      # we set test.test_management.attempt_to_fix_passed tag on the last retry here
      fix_passed_tests_count = test_spans.count { |span| span.get_tag("test.test_management.attempt_to_fix_passed") == "true" }
      expect(fix_passed_tests_count).to eq(1)

      # check final statuses
      # 0 failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(0)

      # 1 test passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:test_management_enabled, "true")

      expect(result.stdout.string).to include("Test was disabled by Datadog Flaky Test Management")

      expect(result.stdout.string).to include("Datadog Test Optimization Summary:")
      expect(result.stdout.string).to include("1 disabled")
    end
  end

  context "session with test management enabled and a flaky test is attempt_to_fix" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:test_management_enabled) { true }
      let(:test_properties) do
        {
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested flaky." => {
            "quarantined" => false,
            "disabled" => false,
            "attempt_to_fix" => true
          }
        }
      end
    end

    it "stops retrying after first failure because the fix did not work" do
      rspec_session_run(with_flaky_test: true)

      # 1 passing test + 1 original flaky test execution (failed, no retries) = 2 spans
      expect(test_spans).to have(2).items

      test_spans_by_test_name = test_spans.group_by { |span| span.get_tag("test.name") }

      # the passing test runs once
      expect(test_spans_by_test_name["nested foo"]).to have(1).item

      # flaky test: only 1 execution (failed on first run, no retries)
      flaky_test_spans = test_spans_by_test_name["nested flaky"]
      expect(flaky_test_spans).to have(1).items

      # the single execution failed
      failed_flaky_spans = flaky_test_spans.count { |span| span.get_tag("test.status") == "fail" }
      expect(failed_flaky_spans).to eq(1)

      # count how many tests were marked as attempt_to_fix
      attempt_to_fix_count = test_spans.count { |span| span.get_tag("test.test_management.is_attempt_to_fix") == "true" }
      expect(attempt_to_fix_count).to eq(1)

      # no retries were made
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(0)

      # attempt_to_fix test should have attempt_to_fix_passed tag set to false (fix didn't work)
      fix_passed_tests_count = test_spans.count { |span| span.get_tag("test.test_management.attempt_to_fix_passed") == "true" }
      expect(fix_passed_tests_count).to eq(0)

      fix_failed_tests_count = test_spans.count { |span| span.get_tag("test.test_management.attempt_to_fix_passed") == "false" }
      expect(fix_failed_tests_count).to eq(1)

      # tagged with has_failed_all_retries
      failed_all_retries_count = test_spans.count { |span| span.get_tag("test.has_failed_all_retries") }
      expect(failed_all_retries_count).to eq(1)

      # check final statuses
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(1)

      # 1 test passed (the non-flaky one)
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_fail_status

      # session should fail because attempt_to_fix test had failures
      expect(test_session_span).to have_fail_status
      expect(test_session_span).to have_test_tag(:test_management_enabled, "true")
    end
  end

  context "session with test management and test impact analysis enabled and a test is both attempt_to_fix and skipped" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:test_management_enabled) { true }
      let(:test_properties) do
        {
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo." => {
            "quarantined" => false,
            "disabled" => true,
            "attempt_to_fix" => true
          }
        }
      end

      let(:itr_enabled) { true }
      let(:tests_skipping_enabled) { true }
      let(:itr_skippable_tests) do
        Set.new([
          'SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo.{"arguments":{},"metadata":{"scoped_id":"1:1:1"}}'
        ])
      end
    end

    it "runs the test and retries it" do
      rspec_session_run

      # 1 original execution and 12 retries (attempt_to_fix_retries_count)
      expect(test_spans).to have(attempt_to_fix_retries_count + 1).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(0).items
      expect(passed_spans).to have(attempt_to_fix_retries_count + 1).items

      # count how many tests were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(attempt_to_fix_retries_count)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq(["attempt_to_fix"] * attempt_to_fix_retries_count)

      # count how many tests were marked as attempt_to_fix
      attempt_to_fix_count = test_spans.count { |span| span.get_tag("test.test_management.is_attempt_to_fix") == "true" }
      expect(attempt_to_fix_count).to eq(attempt_to_fix_retries_count + 1)

      # count how many tests were marked as disabled
      disabled_count = test_spans.count { |span| span.get_tag("test.test_management.is_test_disabled") == "true" }
      expect(disabled_count).to eq(attempt_to_fix_retries_count + 1)

      # we set test.test_management.attempt_to_fix_passed tag on the last retry here
      fix_passed_tests_count = test_spans.count { |span| span.get_tag("test.test_management.attempt_to_fix_passed") }
      expect(fix_passed_tests_count).to eq(1)

      # check final statuses
      # 0 failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(0)

      # 1 test passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status
      expect(test_session_span).to have_test_tag(:test_management_enabled, "true")
    end
  end

  context "session with early flake detection and impacted tests detection enabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
      let(:impacted_tests_enabled) { true }
      let(:faulty_session_threshold) { 100 }

      let(:known_tests) do
        Set.new([
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested fails.",
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo."
        ])
      end
      let(:changed_files) do
        Set.new([
          "spec/datadog/ci/contrib/rspec/instrumentation_spec.rb:40:120"
        ])
      end
    end

    it "retries each of the modified tests nine times" do
      rspec_session_run(with_failed_test: true)

      expect(test_spans).to have(20).items

      failed_spans, passed_spans = test_spans.partition { |span| span.get_tag("test.status") == "fail" }
      expect(failed_spans).to have(10).item
      expect(passed_spans).to have(10).item

      # count how many tests were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(18)

      # check retry reasons
      retry_reasons = test_spans.map { |span| span.get_tag("test.retry_reason") }.compact
      expect(retry_reasons).to eq(["early_flake_detection"] * 18)

      # count how many test spans were marked as modified
      modified_count = test_spans.count { |span| span.get_tag("test.is_modified") == "true" }
      expect(modified_count).to eq(20)

      # check final statuses
      # 1 failed all retries
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(1)

      # 1 passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_fail_status

      expect(test_session_span).to have_fail_status
    end
  end

  context "session with early flake detection and impacted tests detection enabled, but the test is not modified" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:early_flake_detection_enabled) { true }
      let(:impacted_tests_enabled) { true }
      let(:faulty_session_threshold) { 100 }

      let(:known_tests) do
        Set.new([
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested fails.",
          "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo."
        ])
      end
      let(:changed_files) do
        Set.new([
          "spec/datadog/ci/contrib/rspec/instrumentation_spec.rb:118:120"
        ])
      end
    end

    it "does not retry the test" do
      rspec_session_run

      expect(test_spans).to have(1).item

      # count how many tests were marked as retries
      retries_count = test_spans.count { |span| span.get_tag("test.is_retry") == "true" }
      expect(retries_count).to eq(0)

      # count how many test spans were marked as modified
      modified_count = test_spans.count { |span| span.get_tag("test.is_modified") == "true" }
      expect(modified_count).to eq(0)

      # check final statuses
      # 0 failed
      final_status_fail_tests = test_spans.count { |span| span.get_tag("test.final_status") == "fail" }
      expect(final_status_fail_tests).to eq(0)

      # 1 passed
      final_status_pass_tests = test_spans.count { |span| span.get_tag("test.final_status") == "pass" }
      expect(final_status_pass_tests).to eq(1)

      expect(test_suite_spans).to have(1).item
      expect(test_suite_spans.first).to have_pass_status

      expect(test_session_span).to have_pass_status
    end
  end

  context "when skipping tests and Datadog formatter is disabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec", datadog_formatter_enabled: false} }

      let(:itr_enabled) { true }
      let(:tests_skipping_enabled) { true }

      let(:itr_skippable_tests) do
        Set.new([
          'SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb.nested foo.{"arguments":{},"metadata":{"scoped_id":"1:1:1"}}'
        ])
      end
    end

    it "doesn't add Datadog output" do
      result = rspec_session_run(with_failed_test: true)

      expect(result.stdout.string).not_to include("Datadog Test Optimization Summary:")
      expect(result.stdout.string).not_to include("1 skipped by test impact analysis")
    end
  end

  context "when test discovery is enabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec", datadog_formatter_enabled: false} }

      let(:test_discovery_enabled) { true }
    end

    after do
      FileUtils.rm_rf(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH)
    end

    it "creates JSON file with tests" do
      rspec_session_run(with_failed_test: true, with_skipped_test: true, dry_run: true)
      expect(test_spans).to be_empty

      expect(File.exist?(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH)).to be true

      tests_json =
        File.read(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH)
          .split("\n")
          .map { |line| JSON.parse(line) }
          .sort_by { |test| test["name"] }

      expect(tests_json).to eq(
        [
          {
            "name" => "nested fails",
            "suite" => "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb",
            "module" => "rspec",
            "parameters" => "{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:1:2\"}}",
            "suiteSourceFile" => "spec/datadog/ci/contrib/rspec/instrumentation_spec.rb"
          },
          {
            "name" => "nested foo",
            "suite" => "SomeTest at ./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb",
            "module" => "rspec",
            "parameters" => "{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:1:1\"}}",
            "suiteSourceFile" => "spec/datadog/ci/contrib/rspec/instrumentation_spec.rb"
          }
        ]
      )
    end
  end

  context "when test discovery is enabled but CI mode initialization fails" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:agentless_mode_enabled) { true }
      let(:api_key) { nil }
      let(:test_discovery_enabled) { true }
    end

    it "runs specs without raising errors and without test discovery output" do
      expect { rspec_session_run }.not_to raise_error

      expect(test_session_span).to be_nil
      expect(File.exist?(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH)).to be false
      expect(test_spans).to be_empty
    end
  end

  context "when impacted tests detection is enabled but CI mode initialization fails" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }

      let(:agentless_mode_enabled) { true }
      let(:api_key) { nil }
      let(:impacted_tests_enabled) { true }
    end

    it "runs specs without raising errors" do
      expect { rspec_session_run }.not_to raise_error

      expect(test_session_span).to be_nil
      expect(test_spans).to be_empty
    end
  end

  context "when test discovery is enabled and custom output path is used" do
    let(:custom_output_path) { "/tmp/custom_output.json" }

    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec", datadog_formatter_enabled: false} }

      let(:test_discovery_enabled) { true }
      let(:test_discovery_output_path) { custom_output_path }
    end

    after do
      FileUtils.rm_rf(custom_output_path)
    end

    it "creates JSON file with tests" do
      rspec_session_run(with_failed_test: true)
      expect(test_spans).to all have_skip_status

      expect(File.exist?(custom_output_path)).to be true
    end
  end

  context "source location resolution with rswag detection" do
    let(:example_class) do
      Class.new do
        include Datadog::CI::Contrib::RSpec::Example

        attr_reader :metadata

        def initialize(metadata)
          @metadata = metadata
        end
      end
    end

    let(:root) { Datadog::CI::Git::LocalRepository.root }
    let(:rswag_path) { File.join(root, "tmp/rswag-specs-2.0/lib/rswag/specs/example_group_helpers.rb") }
    let(:spec_path) { File.join(root, "spec/datadog/ci/contrib/rspec/instrumentation_spec.rb") }
    let(:metadata) do
      {
        file_path: rswag_path,
        line_number: 111,
        example_group: {
          file_path: spec_path,
          line_number: 222,
          parent_example_group: nil
        }
      }
    end
    let(:example_instance) { example_class.new(metadata) }

    before do
      allow(Datadog::CI::Utils::Bundle).to receive(:rswag_present?).and_return(rswag_present)
    end

    context "when rswag-specs is present" do
      let(:rswag_present) { true }

      it "uses the top level example group's path" do
        expect(example_instance.datadog_source_file).to eq("spec/datadog/ci/contrib/rspec/instrumentation_spec.rb")
        expect(example_instance.datadog_source_start).to eq(222)
        expect(example_instance.datadog_source_location_from_parent?).to be(true)
      end
    end

    context "when rswag-specs is not present" do
      let(:rswag_present) { false }

      it "uses the example file path as-is" do
        expect(example_instance.datadog_source_file).to eq("tmp/rswag-specs-2.0/lib/rswag/specs/example_group_helpers.rb")
        expect(example_instance.datadog_source_start).to eq(111)
        expect(example_instance.datadog_source_location_from_parent?).to be(false)
      end
    end
  end

  context "with anonymous example names" do
    let(:spec_file) { "./spec/datadog/ci/contrib/rspec/instrumentation_spec.rb" }
    let(:suite_source_file) { "spec/datadog/ci/contrib/rspec/instrumentation_spec.rb" }

    def skip_unless_anonymous_example_names_supported!
      return if Datadog::CI::Contrib::RSpec::AnonymousExampleName.supported?

      skip "anonymous example names require Ruby #{Datadog::CI::Contrib::RSpec::AnonymousExampleName::MINIMUM_RUBY_VERSION}+"
    end

    context "when running individual tests" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:integration_options) { {service_name: "lspec"} }
      end

      before do
        Datadog.send(:components).test_tracing.start_test_session
      end

      it "falls back to a stable generic name for a bare anonymous example" do
        spec = with_new_rspec_environment do
          RSpec.describe "AnonymousExamples" do
            context "nested" do
              it {}
            end
          end.tap(&:run)
        end

        expected_name = "nested anonymous example"

        expect(first_test_span.name).to eq(expected_name)
        expect(first_test_span.resource).to eq(expected_name)
        expect(first_test_span).to have_test_tag(:name, expected_name)
        expect(first_test_span).to have_test_tag(:suite, "AnonymousExamples at #{spec.file_path}")
        expect(first_test_span).to have_test_tag(
          :parameters,
          "{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:1:1\"}}"
        )
      end

      it "uses a stable matcher name for an explicit blank example description" do
        skip_unless_anonymous_example_names_supported!

        spec = with_new_rspec_environment do
          RSpec.describe "BlankDescriptionExamples" do
            it "" do
              expect(true).to be(true)
            end
          end.tap(&:run)
        end

        expected_name = "is expected to be true"

        expect(spec.examples.first.metadata[:description_args]).to eq([""])
        expect(first_test_span.name).to eq(expected_name)
        expect(first_test_span.resource).to eq(expected_name)
        expect(first_test_span).to have_test_tag(:name, expected_name)
      end

      it "does not include matcher-generated object inspections in the emitted name" do
        skip_unless_anonymous_example_names_supported!

        stub_const(
          "AnonymousStableNameTest",
          Class.new do
            def self.active
              @active ||= Object.new
            end
          end
        )

        with_new_rspec_environment do
          RSpec.describe AnonymousStableNameTest do
            let(:context) { described_class.active }

            it { expect(described_class.active).to eq(context) }
          end.run
        end

        expected_name = "is expected to eq context"

        expect(first_test_span.name).to eq(expected_name)
        expect(first_test_span).to have_test_tag(:name, expected_name)
      end

      it "keeps using the stable matcher name even if RSpec has already generated a matcher description" do
        skip_unless_anonymous_example_names_supported!

        stub_const(
          "AnonymousLateNameTest",
          Class.new do
            def self.active
              @active ||= Object.new
            end
          end
        )

        spec = with_new_rspec_environment do
          RSpec.describe AnonymousLateNameTest do
            let(:context) { described_class.active }

            it { expect(described_class.active).to eq(context) }
          end.tap(&:run)
        end

        example = spec.examples.first
        example.remove_instance_variable(:@datadog_test_name)
        expected_name = "is expected to eq context"

        expect(example.metadata[:description]).to include("is expected to eq #<Object:")
        expect(example.datadog_test_name).to eq(expected_name)
      end

      it "keeps anonymous examples with different source bodies distinct" do
        skip_unless_anonymous_example_names_supported!

        with_new_rspec_environment do
          RSpec.describe "DuplicateAnonymousExamples" do
            context "nested" do
              subject { [] }

              it { is_expected.to be_empty }
              it { expect(subject).to eq([]) }
            end
          end.run
        end

        names = test_spans.map(&:name)

        expect(names).to eq([
          "nested is expected to be empty",
          "nested is expected to eq ARRAY"
        ])
      end

      it "keeps should-syntax anonymous examples stable and distinct" do
        skip_unless_anonymous_example_names_supported!

        with_new_rspec_environment do
          RSpec.describe "ShouldSyntaxAnonymousExamples" do
            context "nested" do
              subject { [] }

              it { should be_empty }
              it { should eq([]) }
            end
          end.run
        end

        names = test_spans.map(&:name)

        expect(names).to eq([
          "nested is expected to be empty",
          "nested is expected to eq ARRAY"
        ])
      end

      it "uses the same name for generated examples with identical source in the same scope" do
        skip_unless_anonymous_example_names_supported!

        with_new_rspec_environment do
          RSpec.describe "GeneratedAnonymousExamples" do
            context "nested" do
              2.times { it { expect(1).to eq(1) } }
            end
          end.run
        end

        names = test_spans.map(&:name)

        expect(names).to all(eq("nested is expected to eq 1"))
        expect(names.uniq.size).to eq(1)
      end

      it "keeps existing anonymous example names stable when a new anonymous sibling is inserted before them" do
        skip_unless_anonymous_example_names_supported!

        current_names = lambda do |insert_example_before|
          clear_traces!

          with_new_rspec_environment do
            RSpec.describe "AnonymousSiblingInsertionExamples" do
              context ".character_types" do
                it { expect("0").to match(/\d/) } if insert_example_before

                context "when digit" do
                  it { expect("1").to match(/\d/) }
                end

                context "when letter" do
                  it { expect("a").to match(/[a-z]/) }
                end

                context "when symbol" do
                  it { expect("@").to match(/\W/) }
                end
              end
            end.run
          end

          fetch_spans.filter { |span| span.type == "test" }.map(&:name)
        end

        original_names = current_names.call(false)
        names_after_insert = current_names.call(true)
        expected_original_names = [
          ".character_types when digit is expected to match /\\d/",
          ".character_types when letter is expected to match /[a-z]/",
          ".character_types when symbol is expected to match /\\W/"
        ]

        expect(original_names).to eq(expected_original_names)
        expect(names_after_insert).to include(*expected_original_names)
      end

      it "keeps existing anonymous example names stable when a new context is inserted before them" do
        skip_unless_anonymous_example_names_supported!

        current_names = lambda do |insert_context_before|
          clear_traces!

          with_new_rspec_environment do
            RSpec.describe "AnonymousContextInsertionExamples" do
              context "#get_auth_provider" do
                if insert_context_before
                  context "when warming the cache" do
                    it { expect(:cached).to eq(:cached) }
                  end
                end

                context "when an auth provider is found" do
                  it { expect(:found).to eq(:found) }
                end

                context "when an auth provider is not found" do
                  it { expect(nil).to be_nil }
                end
              end
            end.run
          end

          fetch_spans.filter { |span| span.type == "test" }.map(&:name)
        end

        original_names = current_names.call(false)
        names_after_insert = current_names.call(true)
        expected_original_names = [
          "#get_auth_provider when an auth provider is found is expected to eq :found",
          "#get_auth_provider when an auth provider is not found is expected to be nil"
        ]

        expect(original_names).to eq(expected_original_names)
        expect(names_after_insert).to include(*expected_original_names)
      end
    end

    context "with nested constructor matcher arguments" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:faulty_session_threshold) { 100 }
        let(:slow_test_retries_payload) { {"5s" => 3} }
      end

      let(:nested_constructor_names) do
        if Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("4.0")
          ["array anonymous example", "string anonymous example", "control"]
        else
          ["array is expected to eq Array.new(Array)", "string is expected to eq String.new(String)", "control"]
        end
      end
      let(:nested_constructor_suite) { "NestedConstructorExamples at #{spec_file}" }

      before { skip_unless_anonymous_example_names_supported! }

      def run_nested_constructor_examples(dry_run: false)
        with_new_rspec_environment do
          RSpec.describe "NestedConstructorExamples" do
            context "array" do
              subject { [] }
              it { should eq(Array.new(Array.new)) } # standard:disable Style/EmptyLiteral
            end
            context "string" do
              subject { "" }
              it { should eq(String.new(String.new)) } # standard:disable Style/EmptyLiteral, Performance/UnfreezeString
            end
            it("control") { expect(1).to eq(1) }
          end

          arguments = %w[--pattern none --format documentation]
          arguments << "--dry-run" if dry_run
          options = ::RSpec::Core::ConfigurationOptions.new(arguments)
          ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
        end
      end

      it "preserves the names of unsupported optimized constructors" do
        expect(run_nested_constructor_examples).to eq(0)
        expect(test_spans.map(&:name)).to match_array(nested_constructor_names)
        expect(test_spans).to all(have_pass_status)
      end

      context "with early flake detection" do
        let(:early_flake_detection_enabled) { true }
        let(:known_tests) { Set.new(nested_constructor_names.map { |name| "#{nested_constructor_suite}.#{name}." }) }

        it "runs every known example once" do
          expect(run_nested_constructor_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(nested_constructor_names)
          expect(test_spans).to all(have_pass_status)
          expect(test_spans).to all(have_test_tag(:is_new, nil))
          expect(test_spans).to all(have_test_tag(:is_retry, nil))
        end
      end

      context "with test impact analysis" do
        let(:itr_enabled) { true }
        let(:tests_skipping_enabled) { true }
        let(:itr_skippable_tests) do
          Set.new(nested_constructor_names.first(2).each_with_index.map do |name, index|
            "#{nested_constructor_suite}.#{name}.{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:#{index + 1}:1\"}}"
          end)
        end

        it "matches every selected example by name and parameters" do
          expect(run_nested_constructor_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(nested_constructor_names)
          selected_tests = test_spans.reject { |span| span.name == "control" }
          expect(selected_tests).to have(2).items
          expect(selected_tests).to all(have_skip_status)
          expect(selected_tests).to all(have_test_tag(:itr_skipped_by_itr, "true"))
          expect(test_spans.find { |span| span.name == "control" }).to have_pass_status
        end
      end

      context "with test discovery" do
        let(:test_discovery_enabled) { true }

        after { FileUtils.rm_rf(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH) }

        it "discovers the same names without executing examples" do
          run_nested_constructor_examples(dry_run: true)

          tests = File.readlines(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH).map { |line| JSON.parse(line) }
          expect(tests.map { |test| test.fetch("name") }).to match_array(nested_constructor_names)
          expect(test_spans).to be_empty
        end
      end
    end

    context "with keyword matcher arguments" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:faulty_session_threshold) { 100 }
        let(:slow_test_retries_payload) { {"5s" => 3} }
      end

      let(:keyword_matcher_names) { ["anonymous example", "control"] }
      let(:keyword_matcher_suite) { "KeywordMatcherExamples at #{spec_file}" }

      before { skip_unless_anonymous_example_names_supported! }

      def run_keyword_matcher_examples(dry_run: false)
        with_new_rspec_environment do
          RSpec.describe "KeywordMatcherExamples" do
            define_method(:keyword_value) do |value, option: nil|
              value
            end

            subject { {left: 0, right: 0} }
            it { should eq({left: 0, right: keyword_value(0, option: keyword_value(0, option: 0))}) }
            it("control") { expect(1).to eq(1) }
          end

          arguments = %w[--pattern none --format documentation]
          arguments << "--dry-run" if dry_run
          options = ::RSpec::Core::ConfigurationOptions.new(arguments)
          ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
        end
      end

      it "uses the fallback for unsupported keyword expressions" do
        expect(run_keyword_matcher_examples).to eq(0)
        expect(test_spans.map(&:name)).to match_array(keyword_matcher_names)
        expect(test_spans).to all(have_pass_status)
      end

      context "with early flake detection" do
        let(:early_flake_detection_enabled) { true }
        let(:known_tests) { Set.new(keyword_matcher_names.map { |name| "#{keyword_matcher_suite}.#{name}." }) }

        it "runs every known example once" do
          expect(run_keyword_matcher_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(keyword_matcher_names)
          expect(test_spans).to all(have_pass_status)
          expect(test_spans).to all(have_test_tag(:is_new, nil))
          expect(test_spans).to all(have_test_tag(:is_retry, nil))
        end
      end

      context "with test impact analysis" do
        let(:itr_enabled) { true }
        let(:tests_skipping_enabled) { true }
        let(:itr_skippable_tests) do
          Set.new(keyword_matcher_names.first(1).each_with_index.map do |name, index|
            "#{keyword_matcher_suite}.#{name}.{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:#{index + 1}\"}}"
          end)
        end

        it "matches every selected example by name and parameters" do
          expect(run_keyword_matcher_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(keyword_matcher_names)
          selected_tests = test_spans.reject { |span| span.name == "control" }
          expect(selected_tests).to have(1).items
          expect(selected_tests).to all(have_skip_status)
          expect(selected_tests).to all(have_test_tag(:itr_skipped_by_itr, "true"))
          expect(test_spans.find { |span| span.name == "control" }).to have_pass_status
        end
      end

      context "with test discovery" do
        let(:test_discovery_enabled) { true }

        after { FileUtils.rm_rf(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH) }

        it "discovers the same names without executing examples" do
          run_keyword_matcher_examples(dry_run: true)

          tests = File.readlines(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH).map { |line| JSON.parse(line) }
          expect(tests.map { |test| test.fetch("name") }).to match_array(keyword_matcher_names)
          expect(test_spans).to be_empty
        end
      end
    end

    context "with single element array matcher arguments" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:faulty_session_threshold) { 100 }
        let(:slow_test_retries_payload) { {"5s" => 3} }
      end

      let(:single_array_names) { ["is expected not to eq ARRAY", "control"] }
      let(:single_array_suite) { "SingleArrayExamples at #{spec_file}" }

      before { skip_unless_anonymous_example_names_supported! }

      def run_single_array_examples(dry_run: false)
        with_new_rspec_environment do
          RSpec.describe "SingleArrayExamples" do
            subject { [] }
            it { should_not eq([Object.new]) }
            it("control") { expect(1).to eq(1) }
          end

          arguments = %w[--pattern none --format documentation]
          arguments << "--dry-run" if dry_run
          options = ::RSpec::Core::ConfigurationOptions.new(arguments)
          ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
        end
      end

      it "preserves the normalized identity of constructor arrays" do
        expect(run_single_array_examples).to eq(0)
        expect(test_spans.map(&:name)).to match_array(single_array_names)
        expect(test_spans).to all(have_pass_status)
      end

      context "with early flake detection" do
        let(:early_flake_detection_enabled) { true }
        let(:known_tests) { Set.new(single_array_names.map { |name| "#{single_array_suite}.#{name}." }) }

        it "runs every known example once" do
          expect(run_single_array_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(single_array_names)
          expect(test_spans).to all(have_pass_status)
          expect(test_spans).to all(have_test_tag(:is_new, nil))
          expect(test_spans).to all(have_test_tag(:is_retry, nil))
        end
      end

      context "with test impact analysis" do
        let(:itr_enabled) { true }
        let(:tests_skipping_enabled) { true }
        let(:itr_skippable_tests) do
          Set.new(single_array_names.first(1).each_with_index.map do |name, index|
            "#{single_array_suite}.#{name}.{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:#{index + 1}\"}}"
          end)
        end

        it "matches every selected example by name and parameters" do
          expect(run_single_array_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(single_array_names)
          selected_tests = test_spans.reject { |span| span.name == "control" }
          expect(selected_tests).to have(1).items
          expect(selected_tests).to all(have_skip_status)
          expect(selected_tests).to all(have_test_tag(:itr_skipped_by_itr, "true"))
          expect(test_spans.find { |span| span.name == "control" }).to have_pass_status
        end
      end

      context "with test discovery" do
        let(:test_discovery_enabled) { true }

        after { FileUtils.rm_rf(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH) }

        it "discovers the same names without executing examples" do
          run_single_array_examples(dry_run: true)

          tests = File.readlines(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH).map { |line| JSON.parse(line) }
          expect(tests.map { |test| test.fetch("name") }).to match_array(single_array_names)
          expect(test_spans).to be_empty
        end
      end
    end

    context "with passed block matcher arguments" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:faulty_session_threshold) { 100 }
        let(:slow_test_retries_payload) { {"5s" => 3} }
      end

      let(:passed_block_names) { ["anonymous example", "control"] }
      let(:passed_block_suite) { "PassedBlockExamples at #{spec_file}" }

      before { skip_unless_anonymous_example_names_supported! }

      def run_passed_block_examples(dry_run: false)
        with_new_rspec_environment do
          RSpec.describe "PassedBlockExamples" do
            define_method(:call_value) do |value, &block|
              value
            end

            let(:forwarded_block) { -> { raise "block executed" } }
            subject { {left: 0, right: 0} }
            it { should eq({left: 0, right: call_value(call_value(0, &forwarded_block), &forwarded_block)}) }
            it("control") { expect(1).to eq(1) }
          end

          arguments = %w[--pattern none --format documentation]
          arguments << "--dry-run" if dry_run
          options = ::RSpec::Core::ConfigurationOptions.new(arguments)
          ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
        end
      end

      it "uses the fallback for unsupported passed block expressions" do
        expect(run_passed_block_examples).to eq(0)
        expect(test_spans.map(&:name)).to match_array(passed_block_names)
        expect(test_spans).to all(have_pass_status)
      end

      context "with early flake detection" do
        let(:early_flake_detection_enabled) { true }
        let(:known_tests) { Set.new(passed_block_names.map { |name| "#{passed_block_suite}.#{name}." }) }

        it "runs every known example once" do
          expect(run_passed_block_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(passed_block_names)
          expect(test_spans).to all(have_pass_status)
          expect(test_spans).to all(have_test_tag(:is_new, nil))
          expect(test_spans).to all(have_test_tag(:is_retry, nil))
        end
      end

      context "with test impact analysis" do
        let(:itr_enabled) { true }
        let(:tests_skipping_enabled) { true }
        let(:itr_skippable_tests) do
          Set.new(passed_block_names.first(1).each_with_index.map do |name, index|
            "#{passed_block_suite}.#{name}.{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:#{index + 1}\"}}"
          end)
        end

        it "matches every selected example by name and parameters" do
          expect(run_passed_block_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(passed_block_names)
          selected_tests = test_spans.reject { |span| span.name == "control" }
          expect(selected_tests).to have(1).items
          expect(selected_tests).to all(have_skip_status)
          expect(selected_tests).to all(have_test_tag(:itr_skipped_by_itr, "true"))
          expect(test_spans.find { |span| span.name == "control" }).to have_pass_status
        end
      end

      context "with test discovery" do
        let(:test_discovery_enabled) { true }

        after { FileUtils.rm_rf(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH) }

        it "discovers the same names without executing examples" do
          run_passed_block_examples(dry_run: true)

          tests = File.readlines(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH).map { |line| JSON.parse(line) }
          expect(tests.map { |test| test.fetch("name") }).to match_array(passed_block_names)
          expect(test_spans).to be_empty
        end
      end
    end

    context "with non-frozen string matcher arguments" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:faulty_session_threshold) { 100 }
        let(:slow_test_retries_payload) { {"5s" => 3} }
      end

      let(:string_example_names) do
        ["is expected to eq \"alpha\"", "is expected to eq \"beta\"", "is expected not to eq Object", "named control"]
      end
      let(:string_example_suite) { "AnonymousStringExamples at #{spec_file}" }

      before { skip_unless_anonymous_example_names_supported! }

      def run_anonymous_string_examples(dry_run: false)
        with_new_rspec_environment do
          RSpec.describe "AnonymousStringExamples" do
            it { expect("alpha").to eq("alpha") }
            it { expect("beta").to eq("beta") }
            it { expect(Object.new).not_to eq(Object.new) }
            it("named control") { expect(1).to eq(1) }
          end

          arguments = %w[--pattern none --format documentation]
          arguments << "--dry-run" if dry_run
          options = ::RSpec::Core::ConfigurationOptions.new(arguments)
          ::RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
        end
      end

      it "reports distinct names for different string literals" do
        expect(run_anonymous_string_examples).to eq(0)
        expect(test_spans.map(&:name)).to match_array(string_example_names)
        expect(test_spans).to all(have_pass_status)
      end

      context "with early flake detection" do
        let(:early_flake_detection_enabled) { true }
        let(:known_tests) { Set.new(string_example_names.map { |name| "#{string_example_suite}.#{name}." }) }

        it "runs every known anonymous example once" do
          expect(run_anonymous_string_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(string_example_names)
          expect(test_spans).to all(have_pass_status)
          expect(test_spans).to all(have_test_tag(:is_new, nil))
          expect(test_spans).to all(have_test_tag(:is_retry, nil))
        end
      end

      context "with test impact analysis" do
        let(:itr_enabled) { true }
        let(:tests_skipping_enabled) { true }
        let(:itr_skippable_tests) do
          Set.new(string_example_names.first(3).each_with_index.map do |name, index|
            "#{string_example_suite}.#{name}.{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:#{index + 1}\"}}"
          end)
        end

        it "matches every selected anonymous example by name and parameters" do
          expect(run_anonymous_string_examples).to eq(0)
          expect(test_spans.map(&:name)).to match_array(string_example_names)
          selected_tests = test_spans.reject { |span| span.name == "named control" }
          expect(selected_tests).to have(3).items
          expect(selected_tests).to all(have_skip_status)
          expect(selected_tests).to all(have_test_tag(:itr_skipped_by_itr, "true"))
          expect(test_spans.find { |span| span.name == "named control" }).to have_pass_status
        end
      end

      context "with test discovery" do
        let(:test_discovery_enabled) { true }

        after { FileUtils.rm_rf(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH) }

        it "discovers the same names without executing examples" do
          run_anonymous_string_examples(dry_run: true)

          tests = File.readlines(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH).map { |line| JSON.parse(line) }
          expect(tests.map { |test| test.fetch("name") }).to match_array(string_example_names)
          expect(test_spans).to be_empty
        end
      end
    end

    context "when test discovery is enabled" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:integration_options) { {service_name: "lspec", datadog_formatter_enabled: false} }

        let(:test_discovery_enabled) { true }
      end

      after do
        FileUtils.rm_rf(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH)
      end

      it "records stable names for anonymous examples without running matchers" do
        skip_unless_anonymous_example_names_supported!

        with_new_rspec_environment do
          RSpec.describe "AnonymousDiscoveryExamples" do
            context "nested" do
              it { expect(Object.new).to eq(Object.new) }
              it { expect(Time.now).to be_a(Time) }
            end
          end

          options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format documentation --dry-run])
          stdout = StringIO.new
          stderr = StringIO.new
          ::RSpec::Core::Runner.new(options).run(stderr, stdout)
        end

        tests_json =
          File.read(Datadog::CI::Ext::TestDiscovery::DEFAULT_OUTPUT_PATH)
            .split("\n")
            .map { |line| JSON.parse(line) }
            .sort_by { |test| test["name"] }

        expect(test_spans).to be_empty
        expect(tests_json).to eq(
          [
            {
              "name" => "nested is expected to eq Object",
              "suite" => "AnonymousDiscoveryExamples at #{spec_file}",
              "module" => "rspec",
              "parameters" => "{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:1:1\"}}",
              "suiteSourceFile" => suite_source_file
            },
            {
              "name" => "nested is expected to be a Time",
              "suite" => "AnonymousDiscoveryExamples at #{spec_file}",
              "module" => "rspec",
              "parameters" => "{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:1:2\"}}",
              "suiteSourceFile" => suite_source_file
            }
          ].sort_by { |test| test["name"] }
        )
      end
    end

    context "when skipping anonymous examples" do
      include_context "CI mode activated" do
        let(:integration_name) { :rspec }
        let(:integration_options) { {service_name: "lspec"} }

        let(:itr_enabled) { true }
        let(:tests_skipping_enabled) { true }

        let(:anonymous_skippable_name) do
          if Datadog::CI::Contrib::RSpec::AnonymousExampleName.supported?
            "nested is expected to eq Object"
          else
            "nested anonymous example"
          end
        end

        let(:itr_skippable_tests) do
          Set.new([
            "AnonymousSkippableExamples at #{spec_file}.#{anonymous_skippable_name}.{\"arguments\":{},\"metadata\":{\"scoped_id\":\"1:1:1\"}}"
          ])
        end
      end

      it "matches skippable tests with the stable anonymous name" do
        with_new_rspec_environment do
          RSpec.describe "AnonymousSkippableExamples" do
            context "nested" do
              it { expect(Object.new).to eq(Object.new) }
              it "named control" do
                expect(1).to eq(1)
              end
            end
          end

          options = ::RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format documentation])
          stdout = StringIO.new
          stderr = StringIO.new
          ::RSpec::Core::Runner.new(options).run(stderr, stdout)
        end

        skipped_test = test_spans.find { |span| span.name == anonymous_skippable_name }
        control_test = test_spans.find { |span| span.name == "nested named control" }

        expect(skipped_test).to have_skip_status
        expect(skipped_test).to have_test_tag(:itr_skipped_by_itr, "true")
        expect(control_test).to have_pass_status
      end
    end
  end

  context "with ActiveRecord inspect-derived names" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:integration_options) { {service_name: "lspec"} }
    end

    before do
      Datadog.send(:components).test_tracing.start_test_session
    end

    it "normalizes loaded schema inspections in runtime example names" do
      active_record_model = Class.new
      allow(active_record_model).to receive(:inspect).and_return(
        "Article(id: integer, any_comments_hidden: boolean, ... tag_list: )"
      )

      with_new_rspec_environment do
        RSpec.describe "ActiveRecordInspectExamples" do
          it "record=#{active_record_model.inspect}" do
            expect(true).to be(true)
          end
        end.run
      end

      expect(first_test_span.name).to eq("record=Article")
      expect(first_test_span.resource).to eq("record=Article")
      expect(first_test_span).to have_test_tag(:name, "record=Article")
    end
  end

  context "with only-failures selection" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
    end

    def run_only_failures(persisted_status: "passed", fail_if_no_examples: false, failing_example: false, skipped_example: false)
      require "tmpdir"

      Dir.mktmpdir("rspec-only-failures") do |directory|
        spec_file = File.join(directory, "rerun_spec.rb")
        status_file = File.join(directory, "example_status.txt")
        File.write(spec_file, <<~RUBY)
          RSpec.describe "PreviouslyRunExamples" do
            it "reruns only when previously failed", skip: #{skipped_example} do
              expect(#{failing_example}).to be(false)
            end
          end
        RUBY
        File.write(status_file, <<~STATUS)
          example_id | status | run_time |
          ---------- | ------ | -------- |
          #{spec_file}[1:1] | #{persisted_status} | 0.001 seconds |
        STATUS

        with_new_rspec_environment do
          RSpec.configuration.example_status_persistence_file_path = status_file
          RSpec.configuration.fail_if_no_examples = fail_if_no_examples
          options = RSpec::Core::ConfigurationOptions.new([spec_file, "--only-failures", "--format", "documentation"])
          stdout = StringIO.new
          stderr = StringIO.new
          exit_code = RSpec::Core::Runner.new(options).run(stderr, stdout)
          OpenStruct.new(exit_code: exit_code, stdout: stdout.string, stderr: stderr.string)
        end
      end
    end

    it "reports a skipped empty session when there are no previously failed examples" do
      result = run_only_failures

      expect(result.exit_code).to eq(0)
      expect(result.stdout).to include("0 examples, 0 failures")
      expect(test_spans).to be_empty
      expect(test_suite_spans).to be_empty
      [test_session_span, test_module_span].each do |span|
        expect(span).to have_skip_status
        expect(span).to have_test_tag(:skip_reason, "No tests were executed")
        expect(span).to have_test_tag("test.session.empty_reason", "zero_tests")
      end
    end

    it "does not report a session containing only skipped tests as empty" do
      result = run_only_failures(persisted_status: "failed", skipped_example: true)

      expect(result.exit_code).to eq(0)
      expect(test_spans).to have(1).item
      expect(first_test_span).to have_skip_status
      [test_session_span, test_module_span].each do |span|
        expect(span).to have_pass_status
        expect(span).not_to have_test_tag("test.session.empty_reason")
      end
    end

    it "preserves an empty run failure requested by the framework" do
      result = run_only_failures(fail_if_no_examples: true)

      expect(result.exit_code).to eq(1)
      expect(test_spans).to be_empty
      [test_session_span, test_module_span].each do |span|
        expect(span).to have_fail_status
        expect(span).not_to have_test_tag(:skip_reason)
        expect(span).not_to have_test_tag("test.session.empty_reason")
      end
    end

    [false, true].each do |failing_example|
      it "preserves #{failing_example ? "failed" : "passed"} reruns of previously failed examples" do
        result = run_only_failures(persisted_status: "failed", failing_example: failing_example)

        expect(result.exit_code).to eq(failing_example ? 1 : 0)
        expect(test_spans).to have(1).item
        [test_session_span, test_module_span, first_test_span].each do |span|
          expect(span).to have_test_tag(:status, failing_example ? "fail" : "pass")
          expect(span).not_to have_test_tag(:skip_reason)
          expect(span).not_to have_test_tag("test.session.empty_reason")
        end
      end
    end
  end

  context "when the test session disappears with retries enabled" do
    include_context "CI mode activated" do
      let(:integration_name) { :rspec }
      let(:flaky_test_retries_enabled) { true }
      let(:retry_failed_tests_max_attempts) { 2 }
    end

    [false, true].each do |finish_session|
      it(finish_session ? "does not retry after the session finishes" : "retries while the session remains active") do
        executions = 0
        sessions_before = []
        sessions_after = []
        failure = StandardError.new("original test failure")
        example = nil

        exit_code = with_new_rspec_environment do
          spec = RSpec.describe "Session lifetime" do
            it "fails" do
              executions += 1
              sessions_before << Datadog::CI.active_test_session
              Datadog::CI.active_test_session&.finish if finish_session
              sessions_after << Datadog::CI.active_test_session
              raise failure
            end
          end
          example = spec.examples.first

          options = RSpec::Core::ConfigurationOptions.new(%w[--pattern none --format progress])
          RSpec::Core::Runner.new(options).run(StringIO.new, StringIO.new)
        end

        expect(sessions_before.first).not_to be_nil
        expect(executions).to eq(finish_session ? 1 : retry_failed_tests_max_attempts + 1)
        expect(sessions_after).to all(be_nil) if finish_session
        expect(exit_code).to eq(1)
        expect(example.execution_result.exception).to equal(failure)
      end
    end
  end
end
