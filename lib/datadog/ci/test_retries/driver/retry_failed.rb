# frozen_string_literal: true

require_relative "base"

require_relative "../../ext/test"

module Datadog
  module CI
    module TestRetries
      module Driver
        class RetryFailed < Base
          attr_reader :max_attempts

          def initialize(max_attempts:)
            @max_attempts = max_attempts

            @attempts = 0
            @retryable = true
          end

          def should_retry?
            @attempts < @max_attempts && @retryable
          end

          def record_retry(test_span)
            super

            @attempts += 1
            @retryable = !!test_span&.failed?

            Datadog.logger.debug { "Retry Attempts [#{@attempts} / #{@max_attempts}], Retryable: [#{@retryable}]" }
          end

          def retry_reason
            Ext::Test::RetryReason::RETRY_FAILED
          end
        end
      end
    end
  end
end
