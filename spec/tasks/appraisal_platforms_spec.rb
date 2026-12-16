# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require "open3"
require_relative "../../tasks/appraisal_platforms"

RSpec.describe AppraisalPlatforms do
  describe ".add" do
    it "adds every supported target in one Bundler command per Gemfile" do
      commands = []
      runner = lambda do |*command|
        commands << command
        true
      end

      expect(described_class.add(["first.gemfile", "second.gemfile"], runner: runner)).to be true
      expect(commands).to eq(
        %w[first.gemfile second.gemfile].map do |gemfile|
          ["bundle", "_#{Bundler::VERSION}_", "lock", "--gemfile", gemfile, "--add-platform",
            "x86_64-linux", "aarch64-linux", "x86_64-darwin", "arm64-darwin"]
        end
      )
    end

    it "stops when Bundler fails" do
      commands = []
      runner = lambda do |*command|
        commands << command
        false
      end

      expect(described_class.add(["first.gemfile", "second.gemfile"], runner: runner)).to be false
      expect(commands.length).to eq(1)
    end

    it "fails when Bundler cannot start" do
      expect(described_class.add(["first.gemfile"], runner: ->(*) {})).to be false
    end

    it "rejects an empty selection" do
      expect(described_class.add([])).to be false
    end
  end

  describe ".violations" do
    let(:directory) { Dir.mktmpdir("appraisal-platforms") }
    let(:gemfile) { File.join(directory, "example.gemfile") }

    after do
      FileUtils.remove_entry(directory)
    end

    def write_lockfile(gemfile, platforms)
      File.write("#{gemfile}.lock", <<~LOCK)
        GEM
          remote: https://rubygems.org/
          specs:

        PLATFORMS
        #{platforms.map { |platform| "  #{platform}" }.join("\n")}

        DEPENDENCIES

        BUNDLED WITH
          4.0.19
      LOCK
    end

    it "accepts lockfiles with all supported platforms" do
      write_lockfile(gemfile, %w[aarch64-linux arm64-darwin ruby x86_64-darwin x86_64-linux])

      expect(described_class.violations([gemfile])).to be_empty
    end

    it "accepts equivalent GNU and versioned Darwin platforms" do
      write_lockfile(gemfile, %w[aarch64-linux-gnu arm64-darwin-24 x86_64-darwin-23 x86_64-linux-gnu])

      expect(described_class.violations([gemfile])).to be_empty
    end

    it "rejects a musl-only lockfile for the GNU Linux targets" do
      write_lockfile(gemfile, %w[aarch64-linux-musl arm64-darwin x86_64-darwin x86_64-linux-musl])

      expect(described_class.violations([gemfile])).to eq(
        ["#{gemfile}.lock: missing platforms x86_64-linux, aarch64-linux"]
      )
    end

    it "does not treat generic Ruby as coverage for missing native targets" do
      write_lockfile(gemfile, %w[aarch64-linux arm64-darwin ruby])

      expect(described_class.violations([gemfile])).to eq(
        ["#{gemfile}.lock: missing platforms x86_64-linux, x86_64-darwin"]
      )
    end

    it "reports a missing lockfile" do
      expect(described_class.violations([gemfile])).to eq(["#{gemfile}.lock: lockfile is missing"])
    end

    it "checks every selected Gemfile" do
      write_lockfile(gemfile, %w[aarch64-linux arm64-darwin ruby x86_64-darwin x86_64-linux])
      missing = File.join(directory, "missing.gemfile")

      expect(described_class.violations([gemfile, missing])).to eq(["#{missing}.lock: lockfile is missing"])
    end

    it "rejects an empty selection" do
      expect(described_class.violations([])).to eq(["No appraisal Gemfiles were selected"])
    end

    it "returns a failing command status for incomplete platforms" do
      write_lockfile(gemfile, %w[aarch64-linux ruby])
      script = File.expand_path("../../tasks/appraisal_platforms.rb", __dir__)
      _, _, status = Open3.capture3(Gem.ruby, script, "check", gemfile)

      expect(status.exitstatus).to eq(1)
    end

    it "returns a successful command status for complete platforms" do
      write_lockfile(gemfile, %w[aarch64-linux arm64-darwin x86_64-darwin x86_64-linux])
      script = File.expand_path("../../tasks/appraisal_platforms.rb", __dir__)
      _, _, status = Open3.capture3(Gem.ruby, script, "check", gemfile)

      expect(status.exitstatus).to eq(0)
    end

    it "adds platforms to the selected Gemfile under a different parent bundle" do
      parent = File.join(directory, "parent.gemfile")
      File.write(parent, "")
      File.write(gemfile, "")
      script = File.expand_path("../../tasks/appraisal_platforms.rb", __dir__)

      status = Bundler.with_unbundled_env do
        _, _, result = Open3.capture3(
          {"BUNDLE_GEMFILE" => parent}, "bundle", "_#{Bundler::VERSION}_", "exec", Gem.ruby,
          script, "add", gemfile, chdir: directory
        )
        result
      end

      expect(status.exitstatus).to eq(0)
      expect(File.file?("#{gemfile}.lock")).to be true
      expect(described_class.violations([gemfile])).to be_empty
    end
  end
end
