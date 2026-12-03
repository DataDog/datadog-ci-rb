# frozen_string_literal: true

module Datadog
  module CI
    module Contrib
      module RSpec
        # RSpec 3.0 and 3.1 have no NullReporter. RSpec 3.2 requires an instance.
        # Share these callbacks across attempts without storing results or allocating reporters.
        module NullReporter
          def self.example_passed(example)
          end

          def self.example_failed(example)
          end

          def self.example_pending(example)
          end

          def self.example_finished(example)
          end
        end
      end
    end
  end
end
