# frozen_string_literal: true

module Datadog
  module CI
    module Contrib
      module Cuprite
        class ScriptExecutor
          def initialize(target)
            @target = target
          end

          def execute_script(script)
            @target.evaluate("(function() {\n#{script}\n})()")
          end
        end
      end
    end
  end
end
