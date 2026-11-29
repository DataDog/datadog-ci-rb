# frozen_string_literal: true

require "drb"

require "datadog/core/environment/platform"

require_relative "ext/test"
require_relative "ext/app_types"
require_relative "utils/error_stack"
require_relative "utils/test_run"
require_relative "utils/protected_tags"
require_relative "ext/git"
require_relative "ext/metadata"

module Datadog
  module CI
    # Represents a single part of a test run.
    # Could be a session, suite, test, or any custom span.
    #
    # @public_api
    class Span
      include DRb::DRbUndumped

      ENVIRONMENT_RUNTIME_TAGS = {
        Ext::Test::TAG_OS_ARCHITECTURE => ::RbConfig::CONFIG["host_cpu"],
        Ext::Test::TAG_OS_PLATFORM => ::RbConfig::CONFIG["host_os"],
        Ext::Test::TAG_OS_VERSION => Core::Environment::Platform.kernel_release,
        Ext::Test::TAG_RUNTIME_NAME => Core::Environment::Ext::LANG_ENGINE,
        Ext::Test::TAG_RUNTIME_VERSION => Core::Environment::Ext::ENGINE_VERSION
      }.freeze

      EMPTY_TAGS = {}.freeze

      attr_reader :tracer_span

      def initialize(tracer_span)
        @tracer_span = tracer_span
      end

      # @return [Integer] the ID of the span.
      def id
        tracer_span.id
      end

      # @return [Integer] the trace ID of the trace this span belongs to
      def trace_id
        tracer_span.trace_id
      end

      # @return [String] the name of the span.
      def name
        tracer_span.name
      end

      # @return [String] the service name of the span.
      def service
        tracer_span.service
      end

      # @return [String] the type of the span (for example "test" or type that was provided to [Datadog::CI.trace]).
      def type
        tracer_span.type
      end

      # Checks whether span status is not set yet.
      # @return [bool] true if span does not have status
      def undefined?
        tracer_span.get_tag(Ext::Test::TAG_STATUS).nil?
      end

      # Checks whether span status is PASS.
      # @return [bool] true if span status is PASS
      def passed?
        tracer_span.get_tag(Ext::Test::TAG_STATUS) == Ext::Test::Status::PASS
      end

      # Checks whether span status is FAIL.
      # @return [bool] true if span status is FAIL
      def failed?
        tracer_span.get_tag(Ext::Test::TAG_STATUS) == Ext::Test::Status::FAIL
      end

      # Checks whether span status is SKIP.
      # @return [bool] true if span status is SKIP
      def skipped?
        tracer_span.get_tag(Ext::Test::TAG_STATUS) == Ext::Test::Status::SKIP
      end

      # Returns the current status of the span.
      # @return [String, nil] the status of the span ("pass", "fail", "skip"), or nil if not set
      def status
        tracer_span.get_tag(Ext::Test::TAG_STATUS)
      end

      # Sets the status of the span to "pass".
      # @return [void]
      def passed!
        tracer_span.set_tag(Ext::Test::TAG_STATUS, Ext::Test::Status::PASS)
      end

      # Sets the status of the span to "fail".
      # @param [Exception] exception the exception that caused the test to fail.
      # @return [void]
      def failed!(exception: nil)
        tracer_span.status = 1
        tracer_span.set_tag(Ext::Test::TAG_STATUS, Ext::Test::Status::FAIL)
        set_error(exception) unless exception.nil?
      end

      # Sets the status of the span to "skip".
      # @param [Exception] exception the exception that caused the test to fail.
      # @param [String] reason the reason why the test was skipped.
      # @return [void]
      def skipped!(exception: nil, reason: nil)
        tracer_span.set_tag(Ext::Test::TAG_STATUS, Ext::Test::Status::SKIP)
        set_error(exception) unless exception.nil?
        tracer_span.set_tag(Ext::Test::TAG_SKIP_REASON, reason) unless reason.nil?
      end

      # Gets tag value by key.
      # @param [String] key the key of the tag.
      # @return [String] the value of the tag.
      def get_tag(key)
        # Only these keys can be shared, and the shared tags are slower to reach than the span's own.
        return tracer_span.get_tag(key) unless Ext::Metadata::SHARED_TAGS.include?(key)

        shared_tags[key] || tracer_span.get_tag(key)
      end

      # Sets a custom tag. SDK-owned fields are read-only through this method.
      # @param [String] key the key of the tag.
      # @param [String] value the value of the tag.
      # @return [void]
      def set_tag(key, value)
        return if Utils::ProtectedTags.reject?(key, :set_tag)

        set_internal_tag(key, value)
      end

      # @internal_api
      def set_internal_tag(key, value)
        tracer_span.set_tag(key, value)
      end

      # Removes a custom tag. SDK-owned fields are read-only through this method.
      # @param [String] key the key of the tag.
      # @return [void]
      def clear_tag(key)
        return if Utils::ProtectedTags.reject?(key, :clear_tag)

        clear_internal_tag(key)
      end

      # @internal_api
      def clear_internal_tag(key)
        tracer_span.clear_tag(key)
      end

      # Gets metric value by key.
      # @param [String] key the key of the metric.
      # @return [Numeric] value the value of the metric.
      def get_metric(key)
        shared_tags[key] || tracer_span.get_metric(key)
      end

      # Sets a custom metric. SDK-owned fields are read-only through this method.
      # @param [String] key the key of the metric.
      # @param [Numeric] value the value of the metric.
      # @return [void]
      def set_metric(key, value)
        return if Utils::ProtectedTags.reject?(key, :set_metric)

        set_internal_metric(key, value)
      end

      # @internal_api
      def set_internal_metric(key, value)
        tracer_span.set_metric(key, value)
      end

      # Finishes the span.
      # @return [void]
      def finish
        tracer_span.finish
      end

      # Sets multiple tags at once.
      # @param [Hash[String, String]] tags the tags to set.
      # @return [void]
      def set_tags(tags)
        tags.each { |key, value| set_tag(key, value) }
      end

      # @internal_api
      def set_internal_tags(tags)
        tracer_span.set_tags(tags)
      end

      # Returns the git repository URL extracted from the environment.
      # @return [String] the repository URL.
      def git_repository_url
        get_tag(Ext::Git::TAG_REPOSITORY_URL)
      end

      # Returns the latest commit SHA extracted from the environment.
      # @return [String] the commit SHA of the last commit.
      def git_commit_sha
        get_tag(Ext::Git::TAG_COMMIT_SHA)
      end

      # Returns the git commit message extracted from the environment.
      # @return [String] the commit message.
      def git_commit_message
        get_tag(Ext::Git::TAG_COMMIT_MESSAGE)
      end

      # Returns the original last git commit SHA extracted from the environment.
      # Original here means that it is the last commit that was pushed by the user,
      # not the artifical merge commit created by CI provider
      #
      # @return [String] the commit SHA of the last commit.
      def original_git_commit_sha
        get_tag(Ext::Git::TAG_COMMIT_HEAD_SHA) || git_commit_sha
      end

      # Returns the original last git commit message extracted from the environment.
      # Original here means that it is the last commit that was pushed by the user,
      # not the artifical merge commit created by CI provider
      #
      # @return [String] the commit message of the last commit.
      def original_git_commit_message
        get_tag(Ext::Git::TAG_COMMIT_HEAD_MESSAGE) || git_commit_message
      end

      # Returns the git branch name extracted from the environment.
      # @return [String] the branch.
      def git_branch
        get_tag(Ext::Git::TAG_BRANCH)
      end

      # Returns the git tag extracted from the environment.
      # @return [String, nil] the tag or nil if not set.
      def git_tag
        get_tag(Ext::Git::TAG_TAG)
      end

      # Returns the base commit SHA for the pull request, if available.
      # @return [String, nil] the base commit SHA or nil if not set.
      def base_commit_sha
        get_tag(Ext::Git::TAG_PULL_REQUEST_BASE_BRANCH_SHA)
      end

      # Returns the OS architecture extracted from the environment.
      # @return [String] OS arch.
      def os_architecture
        tracer_span.get_tag(Ext::Test::TAG_OS_ARCHITECTURE)
      end

      # Returns the OS platform extracted from the environment.
      # @return [String] OS platform.
      def os_platform
        tracer_span.get_tag(Ext::Test::TAG_OS_PLATFORM)
      end

      # Returns the OS version extracted from the environment.
      # @return [String] OS version.
      def os_version
        tracer_span.get_tag(Ext::Test::TAG_OS_VERSION)
      end

      # Returns the runtime name extracted from the environment.
      # @return [String] runtime name.
      def runtime_name
        tracer_span.get_tag(Ext::Test::TAG_RUNTIME_NAME)
      end

      # Returns the runtime version extracted from the environment.
      # @return [String] runtime version.
      def runtime_version
        tracer_span.get_tag(Ext::Test::TAG_RUNTIME_VERSION)
      end

      # Source file path where the test or test suite defined (relative to git repository root).
      # @return [String] the source file path of the test
      # @return [nil] if the source file path is not found
      def source_file
        get_tag(Ext::Test::TAG_SOURCE_FILE)
      end

      def set_environment_runtime_tags
        tracer_span.set_tags(ENVIRONMENT_RUNTIME_TAGS)
        tracer_span.set_tag(Ext::Test::TAG_COMMAND, Utils::TestRun.command)
      end

      def set_default_tags
        tracer_span.set_tag(Ext::Test::TAG_SPAN_KIND, Ext::Test::SPAN_KIND_TEST)
      end

      def to_s
        "#{self.class}(name:#{name},tracer_span:#{@tracer_span})"
      end

      private

      def set_error(exception)
        unless exception.is_a?(Exception)
          tracer_span.set_error(exception)
          return
        end

        tracer_span.set_error([exception.class, exception.message, Utils::ErrorStack.full_message(exception)])
      rescue => e
        Datadog.logger.warn("Failed to format the stack of #{exception.class}: #{e.class}: #{e.message}")
        tracer_span.set_error(exception)
      end

      def shared_tags
        return EMPTY_TAGS unless Ext::AppTypes::CI_SPAN_TYPES.include?(type)

        test_tracing.shared_tags
      end

      # provides access to the test tracing component for CI models to deactivate themselves
      def test_tracing
        Datadog.send(:components).test_tracing
      end
    end
  end
end
