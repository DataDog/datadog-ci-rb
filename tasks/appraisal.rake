# frozen_string_literal: true

namespace :appraisal do # rubocop:disable Metrics/BlockLength
  def ruby_versions(versions)
    return RUBY_VERSIONS if versions.empty?

    RUBY_VERSIONS & versions
  end

  def bundler_version(ruby_version)
    FORCE_BUNDLER_VERSION[ruby_version]
  end

  def force_bundler_version(ruby_version)
    force_gem_version(bundler_version(ruby_version))
  end

  def force_gem_version(version)
    # format first bin script arg to force a gem version
    #
    # see https://github.com/rubygems/rubygems/blob/7a144f3374f6a400cc9832f072dc1fc0bca8c724/lib/rubygems/installer.rb#L764-L771

    return if version.nil?

    "_#{version}_"
  end

  def bundle(ruby_version)
    ["bundle", force_bundler_version(ruby_version)].compact
  end

  def docker(ruby_version, cmd)
    [
      "docker", "compose", "run",
      "--no-deps",                                   # don't start services
      "-e", "APPRAISAL_GROUP",                       # pass appraisal group if defined
      "-e", "APPRAISAL_SKIP_BUNDLE_CHECK",           # pass appraisal check skip if defined
      "--rm",                                        # clean up container
      "datadog-ci-#{ruby_version}",                  # use specific ruby engine and version
      "/bin/bash", "-c", "'#{cmd.join(" ")}'"        # call command in bash
    ]
  end

  def lockfile_prefix(ruby_version)
    return "ruby_#{ruby_version}" if /^\d/.match?(ruby_version)

    ruby_version.tr("-", "_")
  end

  desc "Generate Appraisal gemfiles. Takes a version list as argument, defaults to all"
  task :generate do |_task, args|
    ruby_versions(args.to_a).each do |ruby_version|
      cmd = []
      cmd << ["gem", "install", "bundler", "-v", bundler_version(ruby_version)] if bundler_version(ruby_version)
      cmd << [*bundle(ruby_version), "config", "without", (ruby_version == "4.1") ? "check:development" : "check"]
      cmd << [*bundle(ruby_version), "install"]
      cmd << ["bundle", "exec", "appraisal", "generate"]

      cmd = cmd.map { |c| c << "&&" }.flatten.tap(&:pop)

      p cmd
      p docker(ruby_version, cmd)
      sh docker(ruby_version, cmd).join(" ")
    end
  end

  desc "Install Appraisal gemfiles. Takes a version list as argument, defaults to all"
  task :install do |_task, args|
    ENV["APPRAISAL_SKIP_BUNDLE_CHECK"] = "y"

    ruby_versions(args.to_a).each do |ruby_version|
      cmd = []
      cmd << ["gem", "install", "bundler", "-v", bundler_version(ruby_version)] if bundler_version(ruby_version)
      cmd << [*bundle(ruby_version), "config", "without", (ruby_version == "4.1") ? "check:development" : "check"]
      cmd << [*bundle(ruby_version), "install"]
      cmd << ["bundle", "exec", "appraisal", "generate"]
      cmd << ["bundle", "exec", "appraisal", "install"]

      cmd = cmd.map { |c| c << "&&" }.flatten.tap(&:pop)

      p cmd
      p docker(ruby_version, cmd)
      sh docker(ruby_version, cmd).join(" ")
    end

    ENV.delete("APPRAISAL_SKIP_BUNDLE_CHECK")
  end

  desc "Update Appraisal gemfiles. Takes a version list as argument, defaults to all"
  task :update do |_task, args|
    ruby_versions(args.to_a).each do |ruby_version|
      cmd = []
      cmd << ["gem", "install", "bundler", "-v", bundler_version(ruby_version)] if bundler_version(ruby_version)
      cmd << [*bundle(ruby_version), "config", "without", (ruby_version == "4.1") ? "check:development" : "check"]
      cmd << [*bundle(ruby_version), "install"]
      cmd << ["bundle", "exec", "appraisal", "generate"]
      cmd << [*bundle(ruby_version), "exec", "ruby", "tasks/appraisal_platforms.rb", "add", "gemfiles/#{lockfile_prefix(ruby_version)}_*.gemfile"]
      cmd << ["bundle", "exec", "appraisal", "update"]
      cmd << [*bundle(ruby_version), "exec", "ruby", "tasks/appraisal_platforms.rb", "check", "gemfiles/#{lockfile_prefix(ruby_version)}_*.gemfile"]

      cmd = cmd.map { |c| c << "&&" }.flatten.tap(&:pop)

      p cmd
      p docker(ruby_version, cmd)
      sh docker(ruby_version, cmd).join(" ")
    end
  end

  desc "Add all platforms to Appraisal gemfiles. Takes a version list as argument, defaults to all"
  task :platform do |_task, args|
    ruby_versions(args.to_a).each do |ruby_version|
      cmd = []
      cmd << ["gem", "install", "bundler", "-v", bundler_version(ruby_version)] if bundler_version(ruby_version)
      cmd << [*bundle(ruby_version), "config", "without", (ruby_version == "4.1") ? "check:development" : "check"]
      cmd << [*bundle(ruby_version), "install"]
      cmd << [*bundle(ruby_version), "exec", "ruby", "tasks/appraisal_platforms.rb", "add", "gemfiles/#{lockfile_prefix(ruby_version)}_*.gemfile"]
      cmd << [*bundle(ruby_version), "exec", "ruby", "tasks/appraisal_platforms.rb", "check", "gemfiles/#{lockfile_prefix(ruby_version)}_*.gemfile"]

      cmd = cmd.map { |c| c << "&&" }.flatten.tap(&:pop)

      p cmd
      p docker(ruby_version, cmd)
      sh docker(ruby_version, cmd).join(" ")
    end
  end
end

RUBY_VERSIONS = [
  "2.7",
  "3.0",
  "3.1",
  "3.2",
  "3.3",
  "3.4",
  "4.0",
  "4.1" # ADD NEW RUBIES HERE
].freeze

FORCE_BUNDLER_VERSION = {
  "2.7" => "2.3.26",
  "3.0" => "2.3.26",
  "3.1" => "2.3.26",
  "3.2" => "2.3.26",
  "3.3" => "2.4.19",
  "3.4" => "2.5.17",
  "4.0" => "4.0.0",
  "4.1" => "4.0.19" # ADD NEW RUBIES HERE
}.freeze
