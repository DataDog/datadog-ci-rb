lib = File.expand_path("../lib", __FILE__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)

module DisableBundleCheck
  def check_command
    %w[bundle exec false]
  end
end

if %w[true y yes 1].include?(ENV["APPRAISAL_SKIP_BUNDLE_CHECK"])
  ::Appraisal::Appraisal.prepend(DisableBundleCheck)
end

alias original_appraise appraise

require "bundler"

definition = Bundler.definition
GEMS_TO_REMOVE = Hash.new { |hash, key| hash[key] = definition.dependencies_for([key]).map(&:name) }

[:development, :check].each { |g| GEMS_TO_REMOVE[g] }

RUBY_VERSION = Gem::Version.new(RUBY_ENGINE_VERSION)

def appraise(group, &block)
  # Specify the environment variable APPRAISAL_GROUP to load only a specific appraisal group.
  if ENV["APPRAISAL_GROUP"].nil? || ENV["APPRAISAL_GROUP"] == group
    original_appraise(group) do
      instance_exec(&block)

      GEMS_TO_REMOVE.each do |group_name, gems|
        group(group_name) do
          gems.each do |gem_name|
            remove_gem gem_name
          end
        end
      end
    end
  end
end

def self.with_rspec_gem(versions: 3)
  Array(versions).each do |v|
    appraise "rspec-#{v}" do
      gem "rspec", "~> #{v}"
    end
  end
end

def self.with_simplecov_gem(versions: 0..1)
  Array(versions).each do |v|
    next if v >= 1 && Gem::Version.new("3.2") > RUBY_VERSION

    appraise "simplecov-#{v}" do
      gem "simplecov", "~> #{v}"
    end
  end
end

def self.with_cucumber_gem(versions:)
  Array(versions).each do |v|
    next if v < 9 && Gem::Version.new("3.4") <= RUBY_VERSION
    next if v < 10 && Gem::Version.new("4.0") <= RUBY_VERSION
    next if v == 10 && Gem::Version.new("3.1") > RUBY_VERSION
    next if v == 11 && Gem::Version.new("3.2") > RUBY_VERSION
    next if v == 12 && Gem::Version.new("3.3") > RUBY_VERSION

    appraise "cucumber-#{v}" do
      gem "cucumber", "~> #{v}"
      # cucumber versions 4-6 are not compatible with activesupport 7.1
      if (4..6).cover?(v)
        gem "activesupport", "< 7.1"
      end

      # ruby 3.4 extracts more parts of stdlib into gems
      if Gem::Version.new("3.4") <= RUBY_VERSION && !RUBY_ENGINE.include?("jruby") && (4..6).cover?(v)
        gem "base64"
        gem "mutex_m"
      end
    end
  end
end

def self.with_minitest_gem(versions: 5)
  Array(versions).each do |v|
    next if v > 5 && Gem::Version.new("3.2") > RUBY_VERSION

    appraise "minitest-#{v}" do
      gem "minitest", "~> #{v}"
    end
  end
end

def self.with_minitest_maxitest_gem(version_pairs: {5 => 6, 6 => 7})
  return if Gem::Version.new("3.2") > RUBY_VERSION

  version_pairs.each do |minitest_v, maxitest_versions|
    Array(maxitest_versions).each do |maxitest_v|
      appraise "minitest-#{minitest_v}-maxitest-#{maxitest_v}" do
        gem "minitest", "~> #{minitest_v}"
        gem "maxitest", "~> #{maxitest_v}"
        gem "mutex_m" if Gem::Version.new("3.4") <= RUBY_VERSION
      end
    end
  end
end

def self.with_ci_queue_minitest_gem(minitest_versions: 5, ci_queue_versions: 0)
  Array(minitest_versions).each do |minitest_v|
    Array(ci_queue_versions).each do |ci_queue_v|
      appraise "ci-queue-#{ci_queue_v}-minitest-#{minitest_v}" do
        gem "minitest", "~> #{minitest_v}"
        gem "ci-queue", "~> #{ci_queue_v}"
        gem "minitest-reporters", "~> 1"
        gem "concurrent-ruby"
        gem "base64"
      end
    end
  end
end

def self.with_ci_queue_rspec_gem(rspec_versions: 3, ci_queue_versions: 0)
  Array(rspec_versions).each do |rspec_v|
    Array(ci_queue_versions).each do |ci_queue_v|
      appraise "ci-queue-#{ci_queue_v}-rspec-#{rspec_v}" do
        gem "concurrent-ruby"
        gem "rspec", "~> #{rspec_v}"
        gem "ci-queue", "~> #{ci_queue_v}"
        gem "base64"
      end
    end
  end
end

def self.with_minitest_shoulda_context_gem(minitest_versions: 5, shoulda_context_versions: 2, shoulda_matchers_versions: 6..8)
  Array(minitest_versions).each do |minitest_v|
    Array(shoulda_context_versions).each do |shoulda_context_v|
      Array(shoulda_matchers_versions).each do |shoulda_matchers_v|
        next if shoulda_matchers_v >= 7 && Gem::Version.new("3.2") > RUBY_VERSION
        next if shoulda_matchers_v >= 8 && Gem::Version.new("3.3") > RUBY_VERSION

        appraise "minitest-#{minitest_v}-shoulda-context-#{shoulda_context_v}-shoulda-matchers-#{shoulda_matchers_v}" do
          gem "minitest", "~> #{minitest_v}"
          gem "shoulda-context", "~> #{shoulda_context_v}"
          gem "shoulda-matchers", "~> #{shoulda_matchers_v}"
        end
      end
    end
  end
end

def self.with_rails_gem(versions: 7)
  Array(versions).each do |rails_v|
    appraise "rails-#{rails_v}" do
      gem "rails", "~> #{rails_v}"

      # Rails 5 and 6 pass options that JSON 3 removed.
      gem "json", "< 3" if rails_v <= 6 && Gem::Version.new("4.1") <= RUBY_VERSION

      # Rails 7.2.4 caps both dependencies; newer majors make Bundler prefer older Rails.
      if rails_v == 7 && Gem::Version.new("3.2") <= RUBY_VERSION
        gem "connection_pool", "< 3"
        gem "minitest", "< 6"
      end

      # ruby 3.4 extracts more parts of stdlib into gems
      if Gem::Version.new("3.4") <= RUBY_VERSION && !RUBY_ENGINE.include?("jruby") && (4..6).cover?(rails_v)
        gem "base64"
        gem "mutex_m"
        gem "drb"
      end
    end
  end
end

def self.with_knapsack_pro_rspec_gem(knapsack_pro_versions: 7, rspec_versions: 3)
  Array(knapsack_pro_versions).each do |knapsack_pro_v|
    next if knapsack_pro_v >= 9 && Gem::Version.new("3.0") > RUBY_VERSION

    Array(rspec_versions).each do |rspec_v|
      appraise "knapsack_pro-#{knapsack_pro_v}-rspec-#{rspec_v}" do
        gem "knapsack_pro", "~> #{knapsack_pro_v}"
        gem "rspec", "~> #{rspec_v}"
      end
    end
  end
end

def self.with_selenium_gem(selenium_versions: 4, capybara_versions: 3)
  Array(selenium_versions).each do |selenium_v|
    Array(capybara_versions).each do |capybara_v|
      appraise "selenium-#{selenium_v}-capybara-#{capybara_v}" do
        gem "capybara", "~> #{capybara_v}"
        gem "selenium-webdriver", "~> #{selenium_v}"

        gem "cucumber", "~> 10"
      end
    end
  end
end

def self.with_timecop_gem(timecop_versions: 0)
  Array(timecop_versions).each do |timecop_v|
    appraise "timecop-#{timecop_v}" do
      gem "timecop", "~> #{timecop_v}"

      gem "minitest", "~> 5"
    end
  end
end

def self.with_cuprite_gem(cuprite_versions: 0..1, capybara_versions: 3)
  Array(cuprite_versions).each do |cuprite_v|
    next if cuprite_v >= 1 && Gem::Version.new("3.3") > RUBY_VERSION

    Array(capybara_versions).each do |capybara_v|
      appraise "cuprite-#{cuprite_v}-capybara-#{capybara_v}" do
        gem "capybara", "~> #{capybara_v}"
        gem "cuprite", "~> #{cuprite_v}"

        gem "cucumber", "~> 10"
      end
    end
  end
end

def self.with_parallel_tests_gem(parallel_tests_versions: 5, rspec_versions: 3)
  Array(parallel_tests_versions).each do |parallel_tests_v|
    Array(rspec_versions).each do |rspec_v|
      appraise "parallel_tests-#{parallel_tests_v}-rspec-#{rspec_v}" do
        gem "parallel_tests", "~> #{parallel_tests_v}"
        gem "rspec", "~> #{rspec_v}"
      end
    end
  end
end

def self.with_lograge_gem(rails_versions: 8, lograge_versions: 0)
  Array(rails_versions).each do |rails_v|
    Array(lograge_versions).each do |lograge_v|
      appraise "lograge-#{lograge_v}-rails-#{rails_v}" do
        gem "lograge", "~> #{lograge_v}"
        gem "rails", "~> #{rails_v}"
        gem "minitest", "~> 5"
      end
    end
  end
end

def self.with_semantic_logger_gem(rails_versions: 8, semantic_logger_versions: 4..5)
  Array(rails_versions).each do |rails_v|
    Array(semantic_logger_versions).each do |semantic_logger_v|
      appraise "semantic_logger-#{semantic_logger_v}-rails-#{rails_v}" do
        gem "rails", "~> #{rails_v}"
        gem "rails_semantic_logger", "~> #{semantic_logger_v}"
        gem "minitest", "~> 5"
      end
    end
  end
end

def self.with_rswag_gem(rswag_versions: 2, rspec_rails_versions: 7..8, rails_versions: 7)
  Array(rswag_versions).each do |rswag_v|
    Array(rspec_rails_versions).each do |rspec_rails_v|
      next if rspec_rails_v >= 8 && Gem::Version.new("3.1") > RUBY_VERSION

      Array(rails_versions).each do |rails_v|
        appraisal_name = if rspec_rails_v == 7
          "rswag-#{rswag_v}-rails-#{rails_v}"
        else
          "rswag-#{rswag_v}-rspec-rails-#{rspec_rails_v}-rails-#{rails_v}"
        end

        appraise appraisal_name do
          gem "rspec", "~> 3"
          gem "rspec-rails", "~> #{rspec_rails_v}"
          gem "rswag-specs", "~> #{rswag_v}"
          gem "rails", "~> #{rails_v}"
          # Rails 7.2.4 caps both dependencies; newer majors make Bundler prefer older Rails.
          if rails_v == 7 && Gem::Version.new("3.2") <= RUBY_VERSION
            gem "connection_pool", "< 3"
            gem "minitest", "< 6"
          end
        end
      end
    end
  end
end

major, minor, = RUBY_VERSION.segments

with_minitest_gem(versions: 5..6)
with_minitest_maxitest_gem
with_rspec_gem
if Gem::Version.new("3.3") <= RUBY_VERSION && Gem::Version.new("3.4") > RUBY_VERSION
  %w[3.0.0 3.0.4 3.1.0 3.1.7 3.2.0 3.2.3 3.3.0].each do |version|
    appraise "rspec-#{version}" do
      gem "rspec", "~> #{version.split(".").first(2).join(".")}.0"
      gem "rspec-core", "= #{version}"
      # Old RSpec needs ERB's legacy positional arguments.
      gem "erb", "< 4"
    end
  end
end
with_simplecov_gem
with_cucumber_gem(versions: 3..12)
with_ci_queue_minitest_gem if Gem::Version.new("3.1") <= RUBY_VERSION
with_ci_queue_rspec_gem if Gem::Version.new("3.1") <= RUBY_VERSION
with_parallel_tests_gem(parallel_tests_versions: 4..5) if Gem::Version.new("3.2") <= RUBY_VERSION
with_minitest_shoulda_context_gem if Gem::Version.new("3.1") <= RUBY_VERSION
with_rails_gem(versions: 5..7)
with_rails_gem(versions: 8) if Gem::Version.new("3.2") <= RUBY_VERSION
with_knapsack_pro_rspec_gem(knapsack_pro_versions: 7..11)
with_selenium_gem if Gem::Version.new("3.1") <= RUBY_VERSION
with_timecop_gem
with_cuprite_gem if Gem::Version.new("3.1") <= RUBY_VERSION
with_lograge_gem if Gem::Version.new("3.2") <= RUBY_VERSION
with_semantic_logger_gem if Gem::Version.new("3.2") <= RUBY_VERSION
with_rswag_gem

ruby_runtime = "#{RUBY_ENGINE}-#{major}.#{minor}"

appraisals.each do |appraisal|
  appraisal.name.prepend("#{ruby_runtime}-")
end
