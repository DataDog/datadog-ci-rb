# frozen_string_literal: true

require "bundler"

module AppraisalPlatforms
  REQUIRED = %w[x86_64-linux aarch64-linux x86_64-darwin arm64-darwin].freeze

  def self.add(gemfiles, runner: Kernel.method(:system))
    return false if gemfiles.empty?

    Bundler.with_unbundled_env do
      gemfiles.all? do |gemfile|
        runner.call("bundle", "_#{Bundler::VERSION}_", "lock", "--gemfile", gemfile, "--add-platform", *REQUIRED)
      end
    end
  end

  def self.violations(gemfiles)
    return ["No appraisal Gemfiles were selected"] if gemfiles.empty?

    gemfiles.filter_map do |gemfile|
      lockfile = "#{gemfile}.lock"
      if File.file?(lockfile)
        platforms = Bundler::LockfileParser.new(File.read(lockfile)).platforms
        missing = REQUIRED.reject do |required|
          target = Gem::Platform.new(required)
          platforms.any? do |platform|
            platform.is_a?(Gem::Platform) && platform === target &&
              (!required.end_with?("-linux") || [nil, "gnu"].include?(platform.version))
          end
        end
        "#{lockfile}: missing platforms #{missing.join(", ")}" unless missing.empty?
      else
        "#{lockfile}: lockfile is missing"
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  action, *gemfiles = ARGV
  abort "Usage: ruby tasks/appraisal_platforms.rb <add|check> <gemfile>..." unless %w[add check].include?(action) && !gemfiles.empty?

  if action == "add"
    exit(AppraisalPlatforms.add(gemfiles) ? 0 : 1)
  end

  errors = AppraisalPlatforms.violations(gemfiles)
  warn errors.join("\n") unless errors.empty?
  exit(errors.empty? ? 0 : 1)
end
