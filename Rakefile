# frozen_string_literal: true

require_relative "lib/datadog/ci/version"

require "bundler/gem_tasks"
require "rspec/core/rake_task"
require "yard"
require "rake/extensiontask"

if Gem.loaded_specs.key? "ruby_memcheck"
  require "ruby_memcheck"
  require "ruby_memcheck/rspec/rake_task"

  RubyMemcheck.config(
    # If there's an error, print the suppression for that error, to allow us to easily skip such an error if it's
    # a false-positive / something in the VM we can't fix.
    valgrind_generate_suppressions: true,
    # This feature provides better quality data -- I couldn't get good output out of ruby_memcheck without it.
    use_only_ruby_free_at_exit: true
  )
end

# ADD NEW RUBIES HERE
TEST_METADATA = {
  "main" => {
    "" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "ddcov" => {
    "" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "file_access" => {
    "" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "git" => {
    "" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "cucumber" => {
    "cucumber-3" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ❌ 3.4 / ❌ 4.0 / ❌ 4.1",
    "cucumber-4" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ❌ 3.4 / ❌ 4.0 / ❌ 4.1",
    "cucumber-5" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ❌ 3.4 / ❌ 4.0 / ❌ 4.1",
    "cucumber-6" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ❌ 3.4 / ❌ 4.0 / ❌ 4.1",
    "cucumber-7" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ❌ 3.4 / ❌ 4.0 / ❌ 4.1",
    "cucumber-8" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ❌ 3.4 / ❌ 4.0 / ❌ 4.1",
    "cucumber-9" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ❌ 4.0 / ❌ 4.1",
    "cucumber-10" => "❌ 2.7 / ❌ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "cucumber-11" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "cucumber-12" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ❌ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "rspec" => {
    "rspec-3" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "rspec_compatibility" => {
    "rspec-3" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "minitest" => {
    "minitest-5" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "minitest-6" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "minitest_auto_instrument" => {
    "minitest-5" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "minitest-6" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "minitest_maxitest" => {
    "minitest-5-maxitest-6" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "minitest-6-maxitest-7" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "rails" => {
    "rails-5" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "rails-6" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "rails-7" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "rails-8" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "ci_queue_minitest" => {
    "ci-queue-0-minitest-5" => "❌ 2.7 / ❌ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "ci_queue_rspec" => {
    "ci-queue-0-rspec-3" => "❌ 2.7 / ❌ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "minitest_shoulda_context" => {
    "minitest-5-shoulda-context-2-shoulda-matchers-6" => "❌ 2.7 / ❌ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "minitest-5-shoulda-context-2-shoulda-matchers-7" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "minitest-5-shoulda-context-2-shoulda-matchers-8" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ❌ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "knapsack_rspec" => {
    "knapsack_pro-7-rspec-3" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "knapsack_pro-8-rspec-3" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "knapsack_pro-9-rspec-3" => "❌ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "knapsack_pro-10-rspec-3" => "❌ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "knapsack_pro-11-rspec-3" => "❌ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "knapsack_auto_instrument" => {
    "knapsack_pro-7-rspec-3" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "knapsack_pro-8-rspec-3" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "knapsack_pro-9-rspec-3" => "❌ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "knapsack_pro-10-rspec-3" => "❌ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "knapsack_pro-11-rspec-3" => "❌ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "selenium" => {
    "selenium-4-capybara-3" => "❌ 2.7 / ❌ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "cuprite" => {
    "cuprite-0-capybara-3" => "❌ 2.7 / ❌ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "cuprite-1-capybara-3" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ❌ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "timecop" => {
    "timecop-0" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "parallel_tests" => {
    "parallel_tests-4-rspec-3" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "parallel_tests-5-rspec-3" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "lograge" => {
    "lograge-0-rails-8" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "semantic_logger" => {
    "semantic_logger-4-rails-8" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "semantic_logger-5-rails-8" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "semantic_logger-6-rails-8" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "rswag_rspec" => {
    "rswag-2-rails-7" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "rswag-2-rspec-rails-8-rails-7" => "❌ 2.7 / ❌ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  },
  "simplecov" => {
    "simplecov-0" => "✅ 2.7 / ✅ 3.0 / ✅ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1",
    "simplecov-1" => "❌ 2.7 / ❌ 3.0 / ❌ 3.1 / ✅ 3.2 / ✅ 3.3 / ✅ 3.4 / ✅ 4.0 / ✅ 4.1"
  }
}

RSpec::Core::RakeTask.new(:spec)

Dir.glob("tasks/*.rake").each { |r| import r }

YARD::Rake::YardocTask.new(:docs) do |t|
  # Options defined in `.yardopts` are read first, then merged with
  # options defined here.
  #
  # It's recommended to define options in `.yardopts` instead of here,
  # as `.yardopts` can be read by external YARD tools, like the
  # hot-reload YARD server `yard server --reload`.

  t.options += ["--title", "datadog-ci #{Datadog::CI::VERSION} documentation"]
end

namespace :test do
  task all: TEST_METADATA.map { |k, _| "test:#{k}" }

  ruby_version = RUBY_VERSION[0..2]
  major, minor, = Gem::Version.new(RUBY_ENGINE_VERSION).segments

  ruby_runtime = "#{RUBY_ENGINE}-#{major}.#{minor}"

  TEST_METADATA.each do |key, spec_metadata|
    spec_task = "spec:#{key}"

    desc "Run #{spec_task} tests"
    task key, [:task_args] do |_, args|
      spec_arguments = args.task_args

      appraisals = spec_metadata.select do |_, rubies|
        rubies.include?("✅ #{ruby_version}")
      end

      appraisals.each do |appraisal_group, _|
        command = if appraisal_group.empty?
          "bundle exec rake #{spec_task}"
        else
          "bundle exec appraisal #{ruby_runtime}-#{appraisal_group} rake #{spec_task}"
        end

        command = "#{command} '[#{spec_arguments}]'" if spec_arguments
        sh(command)
      end
    end
  end
end

namespace :spec do
  desc ""
  RSpec::Core::RakeTask.new(:rspec_compatibility) do |t, args|
    t.pattern = "spec/compatibility/rspec_spec.rb"
    t.rspec_opts = "--options #{File::NULL} #{args.to_a.join(" ")}"
  end

  desc "" # "Explicitly hiding from `rake -T`"
  RSpec::Core::RakeTask.new(:main) do |t, args|
    t.pattern = "spec/datadog/**/*_spec.rb"
    t.exclude_pattern = "spec/datadog/**/contrib/**/*_spec.rb,spec/datadog/**/git/**/*_spec.rb"
    t.rspec_opts = args.to_a.join(" ")
  end

  # Run GC stress on a fresh heap, separate from the main suite.
  desc ""
  RSpec::Core::RakeTask.new(:ddcov) do |t, args|
    t.pattern = "spec/ddcov/**/*_spec.rb"
    t.rspec_opts = args.to_a.join(" ")
  end

  # Datadog CI integrations
  %i[
    file_access
    cucumber
    rspec
    minitest
    minitest_shoulda_context
    minitest_maxitest
    minitest_auto_instrument
    rails
    ci_queue_minitest
    ci_queue_rspec
    knapsack_rspec
    knapsack_auto_instrument
    selenium
    timecop
    cuprite
    parallel_tests
    lograge
    semantic_logger
    rswag_rspec
    simplecov
  ].each do |contrib|
    desc "" # "Explicitly hiding from `rake -T`"
    RSpec::Core::RakeTask.new(contrib) do |t, args|
      t.pattern = "spec/datadog/ci/contrib/#{contrib}/**/*_spec.rb"
      t.rspec_opts = args.to_a.join(" ")
    end
  end

  # slow git tests
  desc ""
  RSpec::Core::RakeTask.new(:git) do |t, args|
    t.pattern = "spec/datadog/ci/git/**/*_spec.rb"
    t.rspec_opts = args.to_a.join(" ")
  end

  # ddcov test impact analysis tool with memcheck
  desc ""
  if Gem.loaded_specs.key?("ruby_memcheck")
    require "libdatadog"

    # Temporary workaround to unblock moving to libdatadog v30. If you see this code here and we've moved past v30
    # already, we forgot to clean it up -- please do!
    if Libdatadog::VERSION.start_with?("30.")
      task :ddcov_memcheck do
        warn "Skipping ddcov memcheck for libdatadog v30 because of https://github.com/bytecodealliance/rustix/issues/1559" \
          " (libdatadog v30 causes a crash when running inside valgrind)." \
          " Libdatadog 31? 32? should include https://github.com/DataDog/libdatadog/pull/1859 and fix this issue."
      end
    else
      RubyMemcheck::RSpec::RakeTask.new(:ddcov_memcheck) do |t, args|
        t.pattern = [
          "spec/ddcov/**/*_spec.rb",
          "spec/datadog/ci/source_code/**/*_spec.rb",
          "spec/datadog/ci/test_impact_analysis/coverage/file_dependencies_spec.rb",
          "spec/datadog/ci/test_impact_analysis/coverage/opened_files_collector_spec.rb",
          "spec/datadog/ci/contrib/file_access/**/*_spec.rb",
          "spec/datadog/ci/contrib/rspec/file_dependencies_spec.rb"
        ]
        t.rspec_opts = args.to_a.join(" ")
      end
    end
  else
    task :ddcov_memcheck do
      raise "Memcheck requires the ruby_memcheck gem to be installed"
    end
  end
end

desc "CI task; it runs all tests for current version of Ruby"
task ci: "test:all"

# native extensions
Rake::ExtensionTask.new("datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}") do |ext|
  ext.ext_dir = "ext/datadog_ci_native"
end

task :compile_ext do
  if RUBY_ENGINE == "ruby"
    Rake::Task[:clean].invoke
    Rake::Task[:compile].invoke
  end
end

# run compile before any tests are run
Rake::Task["test:all"].prerequisite_tasks.each { |t| t.enhance([:compile_ext]) }
