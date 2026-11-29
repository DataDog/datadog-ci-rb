# frozen_string_literal: true

require "fileutils"
require "json"
require "msgpack"
require "open3"
require "rbconfig"
require "tmpdir"

require_relative "../../../../../lib/datadog/ci/test_impact_analysis/coverage/event"
require_relative "../../../../../lib/datadog/ci/test_impact_analysis/coverage/line_coverage"

RSpec.describe Datadog::CI::TestImpactAnalysis::Coverage::LineCoverage do
  # Executed lines by file name, for the files in directory.
  def lines_in(directory, packed)
    prefix = File.join(directory.delete_prefix(File.join(root, "")), "")
    lines = {}
    MessagePack::Unpacker.new.feed_each(packed) do |map|
      file = map.fetch("filename")
      next unless file.start_with?(prefix)

      lines[file.delete_prefix(prefix)] = Datadog::CI::TestImpactAnalysis::Coverage::LineFiles.lines(map.fetch("bitmap"))
    end
    lines
  end

  describe ".ignored_paths" do
    it "ignores the bundle location when it is a directory" do
      Dir.mktmpdir do |bundle_location|
        expect(described_class.ignored_paths(bundle_location)).to eq([File.join(File.realpath(bundle_location), "")])
      end
    end

    it "ignores nothing more without a bundle location, or when the location does not exist" do
      expect(described_class.ignored_paths(nil)).to eq([])
      expect(described_class.ignored_paths(File.join(Dir.tmpdir, "no-such-bundle-location"))).to eq([])
    end
  end

  describe ".start" do
    # Every spec starts the collector for the repository root: it never runs again for another root.
    let(:root) { File.realpath(Datadog::CI::Git::LocalRepository.root) }
    let(:collector) { Datadog::CI::TestImpactAnalysis::Coverage::LineCollector }

    before do
      require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"
      skip "per-test line coverage is not supported on this Ruby" unless described_class.supported?

      described_class.stop_collector
    end

    after do
      described_class.stop_collector
    end

    it "takes over a running collector with the same root and ignored paths" do
      expect(described_class.start(root: root, ignored_paths: [])).to be_a(described_class)
      expect(collector).to receive(:start).with(root, []).and_call_original

      expect(described_class.start(root: root, ignored_paths: [])).to be_a(described_class)
    end

    it "stops a running collector and falls back when the ignored paths differ" do
      described_class.start(root: root, ignored_paths: [])
      expect(Datadog.logger).to receive(:warn).with(/is running with repository root #{Regexp.escape(root)} and ignored paths \[\]/)

      expect(described_class.start(root: root, ignored_paths: [File.join(root, "vendor", "")])).to be_nil
      expect(collector.stop).to be(false)
    end

    it "stops a running collector and falls back when the root differs" do
      described_class.start(root: root, ignored_paths: [])
      expect(Datadog.logger).to receive(:warn).with(/is running with repository root #{Regexp.escape(root)}/)

      expect(described_class.start(root: File.join(root, "spec"), ignored_paths: [])).to be_nil
      expect(collector.stop).to be(false)
    end

    it "restarts a stopped collector for the same root with other ignored paths" do
      described_class.start(root: root, ignored_paths: [File.join(root, "vendor", "")])
      described_class.stop_collector

      expect(described_class.start(root: root, ignored_paths: [])).to be_a(described_class)
      expect(collector.stop).to be(true)
    end

    it "does not restart a stopped collector for another root" do
      described_class.start(root: root, ignored_paths: [])
      described_class.stop_collector
      expect(Datadog.logger).to receive(:warn).with(/first ran with repository root #{Regexp.escape(root)}, not #{Regexp.escape(File.join(root, "spec"))}/)
      expect(collector).not_to receive(:start)

      expect(described_class.start(root: File.join(root, "spec"), ignored_paths: [])).to be_nil
    end
  end

  describe "#finish_test" do
    let(:root) { File.realpath(Datadog::CI::Git::LocalRepository.root) }
    let(:collector) { Datadog::CI::TestImpactAnalysis::Coverage::LineCollector }

    before do
      require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"
      skip "per-test line coverage is not supported on this Ruby" unless described_class.supported?

      described_class.stop_collector
      stub_const("LineCoverageSpecFiles", Module.new)
    end

    after do
      described_class.stop_collector
    end

    # msgpack takes a longer header for a path of 32 bytes or more and again of 256 or
    # more, and for a bitmap of 256 bytes or more.
    it "packs each file as msgpack-ruby packs its path and its binary bitmap" do
      nested_directories = Array.new(3, "d" * 90)
      Dir.mktmpdir("lc", root) do |directory|
        short_path = File.join(directory, "a.rb")
        long_path = File.join(directory, *nested_directories, "b.rb")
        FileUtils.mkdir_p(File.dirname(long_path))
        File.write(short_path, "def LineCoverageSpecFiles.short\n  1\nend\n")
        File.write(long_path, "def LineCoverageSpecFiles.long\n#{"\n" * 2100}  2\nend\n")

        line_coverage = described_class.start(root: root, ignored_paths: [])
        load short_path
        load long_path
        line_coverage.start_test(1)
        LineCoverageSpecFiles.short
        LineCoverageSpecFiles.long
        count, packed, paths = line_coverage.finish_test(1, [])

        maps = []
        MessagePack::Unpacker.new.feed_each(packed) { |map| maps << map }
        repacked = MessagePack::Packer.new
        maps.each { |map| repacked.write(map) }

        expect(packed).to eq(repacked.to_s)
        expect(count).to eq(maps.size)
        relative_directory = directory.delete_prefix(File.join(root, ""))
        bitmaps = maps.to_h { |map| [map.fetch("filename"), map.fetch("bitmap")] }
        expect(bitmaps.keys).to include(
          File.join(relative_directory, "a.rb"),
          File.join(relative_directory, *nested_directories, "b.rb"),
          "spec/datadog/ci/test_impact_analysis/coverage/line_coverage_spec.rb"
        )
        expect(bitmaps.keys.map(&:bytesize)).to include(be < 32, be >= 256)
        expect(bitmaps.values.map(&:bytesize)).to include(be < 256, be >= 256)
        expect(paths).to eq(bitmaps.keys)
        expect(paths).to all(be_frozen)
      end
    end

    it "gives a script without code no site and no line" do
      Dir.mktmpdir("lc", root) do |directory|
        empty_path = File.join(directory, "empty.rb")
        code_path = File.join(directory, "code.rb")
        File.write(empty_path, "")
        File.write(code_path, "def LineCoverageSpecFiles.code\n  1\nend\n")

        line_coverage = described_class.start(root: root, ignored_paths: [])
        load code_path
        line_coverage.start_test(1)
        sites = collector.stats.fetch(:sites)
        load empty_path
        Object.new.instance_eval(File.read(empty_path), empty_path, 1)
        expect(collector.stats.fetch(:sites)).to eq(sites)
        LineCoverageSpecFiles.code
        _count, packed = line_coverage.finish_test(1, [])

        lines = lines_in(directory, packed)
        expect(lines).not_to have_key("empty.rb")
        expect(lines.fetch("code.rb")).to include(2)
      end
    end

    # A file's last line is the one after its last newline, if text follows it. The string
    # evaluated before the start is armed from the heap, the other one when it compiles.
    it "records no line of eval code past the end of the repository file that it names" do
      Dir.mktmpdir("lc", root) do |directory|
        without_newline = File.join(directory, "without_newline.rb")
        with_newline = File.join(directory, "with_newline.rb")
        File.write(without_newline, "# 1\n# 2\n# 3")
        File.write(with_newline, "# 1\n# 2\n")
        source = ->(name) { "def self.#{name}\n  a = 2\n  b = 3\n  c = 4\n  [a, b, c]\nend\n" }

        LineCoverageSpecFiles.module_eval(source.call("without_newline"), without_newline, 1)
        line_coverage = described_class.start(root: root, ignored_paths: [])
        LineCoverageSpecFiles.module_eval(source.call("with_newline"), with_newline, 1)
        line_coverage.start_test(1)
        LineCoverageSpecFiles.without_newline
        LineCoverageSpecFiles.with_newline
        _count, packed = line_coverage.finish_test(1, [])

        lines = lines_in(directory, packed)
        expect(lines.fetch("without_newline.rb")).to eq([2, 3])
        expect(lines.fetch("with_newline.rb")).to eq([2])
      end
    end

    # Before Ruby 3.3, a rescue clause compiles to an iseq without events.
    it "counts the line of an empty rescue clause that runs" do
      Dir.mktmpdir("lc", root) do |directory|
        path = File.join(directory, "rescued.rb")
        File.write(path, "def LineCoverageSpecFiles.rescued\n  Integer(\"x\")\nrescue ArgumentError\nend\n")

        line_coverage = described_class.start(root: root, ignored_paths: [])
        load path
        line_coverage.start_test(1)
        LineCoverageSpecFiles.rescued
        _count, packed = line_coverage.finish_test(1, [])

        expect(lines_in(directory, packed).fetch("rescued.rb")).to include(2, 3)
      end
    end

    # From Ruby 3.4, an ensure clause compiles to an iseq with a line but without events.
    it "counts the line of an empty ensure clause that runs" do
      skip "an ensure clause has no line of its own before Ruby 3.4" if RUBY_VERSION < "3.4"

      Dir.mktmpdir("lc", root) do |directory|
        path = File.join(directory, "ensured.rb")
        File.write(path, "def LineCoverageSpecFiles.ensured\n  raise ArgumentError\nensure\nend\n")

        line_coverage = described_class.start(root: root, ignored_paths: [])
        load path
        line_coverage.start_test(1)
        expect { LineCoverageSpecFiles.ensured }.to raise_error(ArgumentError)
        _count, packed = line_coverage.finish_test(1, [])

        expect(lines_in(directory, packed).fetch("ensured.rb")).to include(2, 3)
      end
    end
  end

  describe "#finish_test_event" do
    let(:root) { File.realpath(Datadog::CI::Git::LocalRepository.root) }
    let(:collector) { Datadog::CI::TestImpactAnalysis::Coverage::LineCollector }
    let(:line_files) { Datadog::CI::TestImpactAnalysis::Coverage::LineFiles }

    before do
      require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"
      skip "per-test line coverage is not supported on this Ruby" unless described_class.supported?

      described_class.stop_collector
      stub_const("LineCoverageSpecFiles", Module.new)
    end

    after do
      described_class.stop_collector
    end

    # What the component writes from Ruby for the same test: Event#to_msgpack for these ids,
    # with LineFiles of the event's files with lines and of these files without lines.
    def reference_event(event, span_id, test_suite_id, test_session_id, files_without_lines)
      bitmaps = {}
      MessagePack.unpack(event).fetch("files").each do |file|
        bitmaps[file.fetch("filename")] = file.fetch("bitmap") if file.key?("bitmap")
      end
      count, packed = line_files.pack(bitmaps)
      Datadog::CI::TestImpactAnalysis::Coverage::Event.new(
        test_id: span_id.to_s,
        test_suite_id: test_suite_id.to_s,
        test_session_id: test_session_id.to_s,
        files: line_files.new(count, packed, files_without_lines, bitmaps.keys)
      ).to_msgpack.to_s
    end

    def finish_test_event(line_coverage, test_id, fixture_ids, test_session_id, test_suite_id, files_without_lines, source_file)
      line_coverage.finish_test_event(
        test_id, fixture_ids, test_session_id, test_suite_id,
        files_without_lines.map { |file| line_files.repository_path(file) },
        source_file && line_files.repository_path(source_file)
      )
    end

    def event_lines_in(directory, event)
      prefix = File.join(directory.delete_prefix(File.join(root, "")), "")
      MessagePack.unpack(event).fetch("files").each_with_object({}) do |file, lines|
        name = file.fetch("filename")
        next unless file.key?("bitmap") && name.start_with?(prefix)

        lines[name.delete_prefix(prefix)] = line_files.lines(file.fetch("bitmap"))
      end
    end

    it "packs the event as Event#to_msgpack packs the same ids and LineFiles of the same files" do
      nested_directories = Array.new(3, "d" * 90)
      Dir.mktmpdir("lc", root) do |directory|
        relative_directory = directory.delete_prefix(File.join(root, ""))
        short_path = File.join(directory, "a.rb")
        long_path = File.join(directory, *nested_directories, "b.rb")
        FileUtils.mkdir_p(File.dirname(long_path))
        File.write(short_path, "def LineCoverageSpecFiles.short\n  1\nend\n")
        File.write(long_path, "def LineCoverageSpecFiles.long\n#{"\n" * 2100}  2\nend\n")
        opened = File.join(relative_directory, "opened.rb")
        long_custom = File.join(relative_directory, "c" * 300, "custom.rb")
        # Absolute and relative names of one file, an empty name, a file with lines and a long name.
        files_without_lines = [File.join(root, opened), opened, "", short_path, long_custom, "Gemfile"]
        source_file = File.join(relative_directory, "source_spec.rb")

        line_coverage = described_class.start(root: root, ignored_paths: [])
        load short_path
        load long_path
        line_coverage.start_test(7)
        LineCoverageSpecFiles.short
        LineCoverageSpecFiles.long
        file_count, event = finish_test_event(line_coverage, 7, [], 2**64 - 1, "1234567", files_without_lines, source_file)

        expect(event).to eq(reference_event(event, 7, "1234567", 2**64 - 1, files_without_lines + [source_file]))
        unpacked = MessagePack.unpack(event)
        expect(unpacked.keys).to eq(%w[test_session_id test_suite_id span_id files])
        expect(unpacked.values_at("test_session_id", "test_suite_id", "span_id")).to eq([2**64 - 1, 1234567, 7])
        names = unpacked.fetch("files").map { |file| file.fetch("filename") }
        expect(file_count).to eq(names.size)
        expect(names).to include(
          File.join(relative_directory, "a.rb"), File.join(relative_directory, *nested_directories, "b.rb"),
          opened, long_custom, "Gemfile", source_file
        )
        expect(names.tally.values).to all(eq(1))
        expect(Fiber[collector::CONTEXT_KEY]).to be_nil
      end
    end

    it "packs each id as Event#to_msgpack packs its to_s.to_i" do
      line_coverage = described_class.start(root: root, ignored_paths: [])
      ids = [
        nil, 0, 127, 128, 255, 256, 65_535, 65_536, 2**32 - 1, 2**32, 2**62, 2**63, 2**64 - 1,
        -1, -32, -33, -128, -129, -32_768, -32_769, -2**31, -2**31 - 1, -2**62 - 1, -2**63,
        "", "42", "4294967296", "18446744073709551615", "-5", "12abc", "not a number", :"99"
      ]
      ids.each do |id|
        # A test that never started records no line: the file without lines makes the event.
        _count, event = finish_test_event(line_coverage, id, [], id, id, ["Gemfile"], nil)

        expect(event).to eq(reference_event(event, id, id, id, ["Gemfile"])), "id #{id.inspect}"
      end
    end

    it "logs and returns nil for an id that does not fit in 64 bits, after closing the test" do
      line_coverage = described_class.start(root: root, ignored_paths: [])
      line_coverage.start_test(1)
      expect(Datadog.logger).to receive(:warn).with(/Line coverage failed to finish a test: RangeError/)

      expect(finish_test_event(line_coverage, 1, [], 2**64, 3, ["Gemfile"], nil)).to be_nil
      expect(line_coverage.finish_test(1, [])).to eq(described_class::EMPTY_COVERAGE)
      expect(Fiber[collector::CONTEXT_KEY]).to be_nil
    end

    it "packs names in other encodings as msgpack-ruby packs them" do
      line_coverage = described_class.start(root: root, ignored_paths: [])
      files_without_lines = [
        "d/\u00e9.rb".b, # UTF-8 bytes in a binary String: packed as UTF-8
        "d/\xFF.rb".b, # not UTF-8: packed as bin
        (+"d/\xE9.rb").force_encoding(Encoding::ISO_8859_1), # transcoded to UTF-8
        (+"d/\xA4\xA2.rb").force_encoding(Encoding::EUC_JP), # transcoded to UTF-8
        "d/plain.rb".encode(Encoding::ISO_8859_1), # 7-bit
        "d/ascii.rb".encode(Encoding::US_ASCII),
        "d/\u00e9.rb", # the same name as the first one
        "d/\xFF.rb" # invalid UTF-8, packed as it is
      ]
      file_count, event = finish_test_event(line_coverage, 1, [], 2, 3, files_without_lines, nil)

      expect(event).to eq(reference_event(event, 1, 3, 2, files_without_lines))
      expect(file_count).to eq(7)
    end

    it "logs and returns nil when a name cannot be transcoded to UTF-8, after closing the test" do
      line_coverage = described_class.start(root: root, ignored_paths: [])
      line_coverage.start_test(1)
      expect(Datadog.logger).to receive(:warn).with(/Line coverage failed to finish a test: Encoding::InvalidByteSequenceError/)

      expect(finish_test_event(line_coverage, 1, [], 2, 3, [(+"d/\xFF.rb").force_encoding(Encoding::EUC_JP)], nil)).to be_nil
      expect(line_coverage.finish_test(1, [])).to eq(described_class::EMPTY_COVERAGE)
    end

    it "drops the repeated names among many files without lines as LineFiles does" do
      line_coverage = described_class.start(root: root, ignored_paths: [])
      files_without_lines = Array.new(40) { |index| "d/#{index % 25}.rb" } + ["", "d/3.rb".b, "d/\u00e9.rb", "d/\u00e9.rb".b]
      file_count, event = finish_test_event(line_coverage, 1, [], 2, 3, files_without_lines, "d/7.rb")

      expect(event).to eq(reference_event(event, 1, 3, 2, files_without_lines + ["d/7.rb"]))
      expect(file_count).to eq(26)
    end

    it "makes no event from the source file alone, as the component does from Ruby" do
      line_coverage = described_class.start(root: root, ignored_paths: [])

      expect(finish_test_event(line_coverage, 1, [], 2, 3, [], "spec/a_spec.rb")).to be_nil
      expect(finish_test_event(line_coverage, 1, [], 2, 3, [""], "spec/a_spec.rb")).to eq(
        [1, reference_event(MessagePack.pack({"files" => []}), 1, 3, 2, ["", "spec/a_spec.rb"])]
      )
    end

    it "adds the lines of the fixtures that the test depends on, as finish_test does" do
      Dir.mktmpdir("lc", root) do |directory|
        fixture_path = File.join(directory, "fixture.rb")
        test_path = File.join(directory, "test.rb")
        File.write(fixture_path, "def LineCoverageSpecFiles.fixture\n  1\nend\n")
        File.write(test_path, "def LineCoverageSpecFiles.test\n  2\nend\n")

        line_coverage = described_class.start(root: root, ignored_paths: [])
        load fixture_path
        load test_path
        line_coverage.start_fixture("fixture")
        LineCoverageSpecFiles.fixture
        line_coverage.start_test(1)
        LineCoverageSpecFiles.test
        _count, event = finish_test_event(line_coverage, 1, ["fixture"], 2, 3, [], nil)
        line_coverage.start_test(4)
        LineCoverageSpecFiles.test
        _count, packed = line_coverage.finish_test(4, ["fixture"])

        expect(event_lines_in(directory, event).keys).to contain_exactly("fixture.rb", "test.rb")
        expect(event_lines_in(directory, event)).to eq(lines_in(directory, packed))
      end
    end

    it "returns false and leaves the test open once the process has started child processes" do
      child_processes = double("child processes", spawned_any?: true, records: [])
      allow(Datadog::CI::TestImpactAnalysis::Coverage::ChildProcesses).to receive(:current).and_return(child_processes)
      line_coverage = described_class.start(root: root, ignored_paths: [])
      line_coverage.start_test(1)

      expect(finish_test_event(line_coverage, 1, [], 2, 3, ["Gemfile"], nil)).to be(false)
      count, _packed, paths = line_coverage.finish_test(1, [])
      expect(count).to be > 0
      expect(paths).to include("spec/datadog/ci/test_impact_analysis/coverage/line_coverage_spec.rb")
    end
  end

  # Bundler loads files of the repository while it reads its gemspec, which can be before
  # the collector starts.
  describe "the initialiser lines of files that loaded before the start" do
    let(:root) { File.realpath(Datadog::CI::Git::LocalRepository.root) }
    let(:collector) { Datadog::CI::TestImpactAnalysis::Coverage::LineCollector }

    before do
      require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"
      skip "per-test line coverage is not supported on this Ruby" unless described_class.supported?

      described_class.stop_collector
      stub_const("LineCoverageSpecFiles", Module.new)
    end

    after do
      described_class.stop_collector
    end

    def straight_source(name)
      <<~RUBY
        module LineCoverageSpecFiles
          #{name.upcase} = 1
          class #{name}
            NAME = "#{name}"
            def self.name_of
              NAME
            end
          end
        end
      RUBY
    end

    # The branch is in the module body, which holds the class body.
    def branched_source(name)
      <<~RUBY
        module LineCoverageSpecFiles
          #{name.upcase} = defined?(::LineCoverageSpecNoSuchConstant) ? 1 : 2
          class #{name}
            NAME = "#{name}"
          end
          def self.#{name.downcase}
            #{name.upcase}
          end
        end
      RUBY
    end

    def left_out_lines(path)
      bitmap = collector.stats.fetch(:loaded_lines_left_by_file).fetch(path.delete_prefix(File.join(root, "")))
      Datadog::CI::TestImpactAnalysis::Coverage::LineFiles.lines(bitmap)
    end

    it "credits the lines that the collector records when it sees the file load, if no branch can skip them" do
      Dir.mktmpdir("lc", root) do |directory|
        File.write(File.join(directory, "before.rb"), straight_source("Before"))
        File.write(File.join(directory, "after.rb"), straight_source("After"))
        require File.join(directory, "before.rb")

        line_coverage = described_class.start(root: root, ignored_paths: [])
        require File.join(directory, "after.rb")
        line_coverage.start_test(1)
        LineCoverageSpecFiles::Before.name_of
        LineCoverageSpecFiles::After.name_of
        _count, packed = line_coverage.finish_test(1, [])

        lines = lines_in(directory, packed)
        expect(lines.fetch("before.rb")).to eq([1, 2, 3, 4, 5, 6, 7, 8, 9])
        expect(lines.fetch("after.rb")).to eq(lines.fetch("before.rb"))
      end
    end

    it "leaves out and reports the lines of initialiser code that a branch may have skipped" do
      Dir.mktmpdir("lc", root) do |directory|
        before_path = File.join(directory, "before.rb")
        File.write(before_path, branched_source("Before"))
        File.write(File.join(directory, "after.rb"), branched_source("After"))
        require before_path

        line_coverage = described_class.start(root: root, ignored_paths: [])
        require File.join(directory, "after.rb")
        line_coverage.start_test(1)
        LineCoverageSpecFiles.before
        LineCoverageSpecFiles.after
        _count, packed = line_coverage.finish_test(1, [])

        lines = lines_in(directory, packed)
        # The top level and the method.
        expect(lines.fetch("before.rb")).to eq([1, 7, 8])
        expect(left_out_lines(before_path)).to eq([2, 3, 4, 5, 6, 9])
        expect((lines.fetch("before.rb") + left_out_lines(before_path)).sort).to eq(lines.fetch("after.rb"))
      end
    end

    it "compiles a file that loaded before a start once, and none that loaded while the collector ran" do
      Dir.mktmpdir("lc", root) do |directory|
        paths = %w[first second third].map { |name| File.join(directory, "#{name}.rb") }
        paths.zip(%w[First Second Third]).each { |path, name| File.write(path, straight_source(name)) }
        # Every repository file loaded so far is then known.
        described_class.start(root: root, ignored_paths: [])
        described_class.stop_collector
        compiled = collector.stats.fetch(:loaded_files)

        require paths[0]
        described_class.start(root: root, ignored_paths: [])
        expect(collector.stats.fetch(:loaded_files)).to eq(compiled + 1)
        require paths[1]
        described_class.stop_collector
        require paths[2]
        described_class.start(root: root, ignored_paths: [])

        expect(collector.stats.fetch(:loaded_files)).to eq(compiled + 2)
      end
    end

    it "credits a file that loaded through a symlink from outside the root while its code is live" do
      Dir.mktmpdir("lc", root) do |directory|
        path = File.join(directory, "linked.rb")
        File.write(path, straight_source("Linked"))
        Dir.mktmpdir do |outside|
          link = File.join(outside, "linked.rb")
          File.symlink(path, link)
          require link

          line_coverage = described_class.start(root: root, ignored_paths: [])
          line_coverage.start_test(1)
          LineCoverageSpecFiles::Linked.name_of
          _count, packed = line_coverage.finish_test(1, [])

          expect(lines_in(directory, packed).fetch("linked.rb")).to eq([1, 2, 3, 4, 5, 6, 7, 8, 9])
        end
      end
    end

    it "credits no initialiser line of a file that no longer compiles, and keeps $!" do
      Dir.mktmpdir("lc", root) do |directory|
        path = File.join(directory, "changed.rb")
        File.write(path, straight_source("Changed"))
        require path
        File.write(path, "module LineCoverageSpecFiles\n  def (\nend\n")
        failures = collector.stats.fetch(:loaded_file_failures)

        line_coverage = nil
        begin
          raise ArgumentError, "raised before the start"
        rescue ArgumentError => error
          line_coverage = described_class.start(root: root, ignored_paths: [])
          expect($!).to be(error)
        end
        line_coverage.start_test(1)
        LineCoverageSpecFiles::Changed.name_of
        _count, packed = line_coverage.finish_test(1, [])

        expect(collector.stats.fetch(:loaded_file_failures)).to eq(failures + 1)
        expect(lines_in(directory, packed).fetch("changed.rb")).to eq([6, 7])
      end
    end

    it "gives the copy that it compiles no absolute path, so that a search of the heap for the file's code skips it" do
      Dir.mktmpdir("lc", root) do |directory|
        path = File.join(directory, "copied.rb")
        File.write(path, straight_source("Copied"))
        require path

        copies = nil
        gc_was_disabled = GC.disable
        begin
          described_class.start(root: root, ignored_paths: [])
          copies = ObjectSpace.each_object(RubyVM::InstructionSequence).select { |iseq| iseq.path == path }
        ensure
          GC.enable unless gc_was_disabled
        end

        expect(copies.map(&:absolute_path)).to include("")
        expect(copies.select { |iseq| iseq.absolute_path == path }.map(&:label)).not_to include("<compiled>")
      end
    end

    # In a child process, so that this process does not run Ruby's Coverage.
    it "leaves Ruby's Coverage results alone, and shows a file's warnings only once" do
      script = File.join(__dir__, "fixtures", "line_coverage", "coverage_before_start.rb")
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", File.join(root, "lib"), script, root)

      expect(status).to be_success, stderr
      expect(stdout).to eq("[true, true, true]")
      expect(stderr.scan("assigned but unused variable").size).to eq(1)
    end
  end

  # Before Ruby 4, the GC that frees a Ractor turns off the VM's event flags, and with them
  # every line trap.
  describe "after the GC frees a finished Ractor" do
    let(:root) { File.realpath(Datadog::CI::Git::LocalRepository.root) }
    let(:script) { File.join(__dir__, "fixtures", "line_coverage", "ractor_gc.rb") }

    before do
      require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"
      skip "per-test line coverage is not supported on this Ruby" unless described_class.supported?

      # So that the child does not load the bootstrap of child processes.
      described_class.stop_collector
    end

    # In a child process, so that this process starts no Ractor.
    it "records the lines that run after that GC, between two tests and during a test" do
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", File.join(root, "lib"), script, root)

      expect(status).to be_success, stderr
      ractor_seen, second, third = stdout.lines.map(&:chomp)
      source = File.readlines(script).map(&:strip)
      expect(second.split(",").map(&:to_i)).to include(source.index(":after_collection") + 1)
      expect(third.split(",").map(&:to_i)).to include(source.index(":after_collection_in_test") + 1)
      # Ruby 4 does not need the collector to watch for Ractors.
      expect(ractor_seen).to eq((RUBY_VERSION < "4").to_s)
    end
  end

  # While it arms new code, the collector stops the GC from starting a collection, but does not
  # finish the one in progress, which may compact.
  describe "when code compiles during a compacting GC" do
    let(:root) { File.realpath(Datadog::CI::Git::LocalRepository.root) }
    let(:script) { File.join(__dir__, "fixtures", "line_coverage", "gc_during_arming.rb") }

    before do
      require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"
      skip "per-test line coverage is not supported on this Ruby" unless described_class.supported?

      # So that the child does not load the bootstrap of child processes.
      described_class.stop_collector
    end

    # In a child process, so that GC.stress and GC.auto_compact stay out of this process. The
    # public-line start allocates its TracePoint once the file is armed, with the GC on. Depending
    # on the Ruby version and the heap, that allocation may finish the marking, as the file's own
    # first allocation would just after.
    %w[full public-line-fallback].each do |mode|
      it "records every nested line, with and without GC.stress, and leaves arming to the collection (#{mode})" do
        marking = (mode == "full") ? 5 : anything
        Dir.mktmpdir("lc", root) do |directory|
          stdout, stderr, status = Open3.capture3(
            {"DIAG_LINE_COVERAGE_START" => mode},
            RbConfig.ruby, "-I", File.join(root, "lib"), script, root, directory
          )

          expect(status).to be_success, stderr
          expect(JSON.parse(stdout)).to match(
            "run" => {"complete" => 10, "marking after the second load" => marking},
            "stress" => {"complete" => 10, "marking after the second load" => marking},
            "gc_disable_no_rest" => true
          )
        end
      end
    end
  end

  # Finding the code that loaded before a start walks the whole heap, so the collector walks it
  # at the start only when the start runs inside repository code, later when a repository file
  # loaded before the start, and never when neither.
  describe "when the collector starts outside repository code" do
    let(:root) { File.realpath(Datadog::CI::Git::LocalRepository.root) }

    before do
      require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"
      skip "per-test line coverage is not supported on this Ruby" unless described_class.supported?

      # So that the child does not load the bootstrap of child processes.
      described_class.stop_collector
    end

    def write_files(directory)
      File.write(File.join(directory, "loaded.rb"), <<~RUBY)
        module DiscoveryLoaded
          ANSWER = 6 * 7

          def self.run
            ANSWER + 1
          end
        end
      RUBY
      File.write(File.join(directory, "later.rb"), <<~RUBY)
        module DiscoveryLater
          def self.run
            :later
          end
        end
      RUBY
      File.write(File.join(directory, "starts.rb"), <<~RUBY)
        Datadog::CI::TestImpactAnalysis::Coverage::LineCollector.start(ARGV[0], [])
        module DiscoveryStarts
          AFTER_START = 6 * 7
        end
      RUBY
    end

    # Runs the steps in a child process started from a copy of the driver outside the root,
    # without Bundler, whose setup evaluates the gemspec, which requires a repository file.
    def run_steps(directory, *steps, env: {})
      Dir.mktmpdir do |outside|
        driver = File.join(outside, "discovery_driver.rb")
        FileUtils.cp(File.join(__dir__, "fixtures", "line_coverage", "discovery_driver.rb"), driver)
        stdout, stderr, status = Open3.capture3(
          {"RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLER_SETUP" => nil}.merge(env),
          RbConfig.ruby, "-I", File.join(root, "lib"), driver, root, directory, File.join(outside, "record"), *steps
        )
        expect(status).to be_success, stderr
        JSON.parse(stdout)
      end
    end

    def shared_lines(output, part, directory)
      prefix = File.join(directory.delete_prefix(File.join(root, "")), "")
      output.fetch("shared").fetch(part).each_with_object({}) do |(file, bitmap), lines|
        next unless file.start_with?(prefix)

        lines[file.delete_prefix(prefix)] =
          Datadog::CI::TestImpactAnalysis::Coverage::LineFiles.lines(bitmap.unpack1("m0"))
      end
    end

    it "prepares nothing before its first start, and walks no heap when no repository code loaded before it" do
      Dir.mktmpdir("lc", root) do |directory|
        write_files(directory)
        output = run_steps(directory, "idle", "start", "require_later", "open", "run_later", "coverage")

        expect(output.fetch("states")).to eq(
          [
            ["idle", nil, nil],
            ["start", "start", "none"],
            ["require_later", "start", "none"],
            ["open", "start", "none"],
            ["run_later", "start", "none"],
            ["coverage", "start", "none"]
          ]
        )
        expect(lines_in(directory, output.fetch("coverage").unpack1("m0"))).to eq("later.rb" => [1, 2, 3, 4, 5])
      end
    end

    %w[full public-line-fallback].each do |mode|
      it "arms the code of a file that loaded before it at the first repository compile (#{mode})" do
        Dir.mktmpdir("lc", root) do |directory|
          write_files(directory)
          output = run_steps(
            directory, "require_loaded", "start", "require_later", "open", "run_loaded", "coverage",
            env: {"DIAG_LINE_COVERAGE_START" => mode}
          )

          expect(output.fetch("states").first(3)).to eq(
            [["require_loaded", nil, nil], ["start", "start", "pending"], ["require_later", "start", "compile"]]
          )
          # The initialisers it credits, and the method.
          expect(lines_in(directory, output.fetch("coverage").unpack1("m0"))).to eq("loaded.rb" => [1, 2, 4, 5, 6, 7])
        end
      end
    end

    # In child processes, because a process reads its start mode once.
    it "takes the public-line route with its fallback unless DIAG_LINE_COVERAGE_START names another start" do
      script = <<~RUBY
        require "datadog_ci_native.\#{RUBY_VERSION}_\#{RUBY_PLATFORM}"
        stats = Datadog::CI::TestImpactAnalysis::Coverage::LineCollector.stats
        print stats.values_at(:start_mode, :public_line_fallback, :fallback_reason).inspect
      RUBY
      modes = [nil, "", "full", "public-line-fallback"].map do |mode|
        stdout, stderr, status = Open3.capture3(
          {"RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLER_SETUP" => nil, "DIAG_LINE_COVERAGE_START" => mode},
          RbConfig.ruby, "-I", File.join(root, "lib"), "-e", script
        )
        expect(status).to be_success, stderr
        stdout
      end

      expect(modes).to eq(
        [
          '["public-line", true, nil]', '["public-line", true, nil]',
          '["full", false, nil]', '["public-line", true, nil]'
        ]
      )
    end

    it "arms that code at the first context, record or read of the lines outside tests, if no repository file compiles first" do
      Dir.mktmpdir("lc", root) do |directory|
        write_files(directory)

        output = run_steps(directory, "require_loaded", "start", "open", "run_loaded", "coverage")
        expect(output.fetch("states")[2]).to eq(["open", "start", "context"])
        expect(lines_in(directory, output.fetch("coverage").unpack1("m0"))).to eq("loaded.rb" => [1, 2, 4, 5, 6, 7])

        output = run_steps(directory, "require_loaded", "start", "record")
        expect(output.fetch("states")[2]).to eq(["record", "start", "record"])

        output = run_steps(directory, "require_loaded", "start", "shared")
        expect(output.fetch("states")[2]).to eq(["shared", "start", "shared"])
        expect(shared_lines(output, "init", directory)).to eq("loaded.rb" => [1, 2, 4, 7])
      end
    end

    it "drops a waiting discovery when it stops" do
      Dir.mktmpdir("lc", root) do |directory|
        write_files(directory)
        output = run_steps(directory, "require_loaded", "start", "stop")

        expect(output.fetch("states").last).to eq(["stop", "start", "stopped"])
      end
    end

    it "arms the code live at the start when the start runs inside a repository file that loads" do
      Dir.mktmpdir("lc", root) do |directory|
        write_files(directory)
        output = run_steps(directory, "require_starts", "shared")

        expect(output.fetch("states").first).to eq(["require_starts", "start", "start"])
        # The lines of the file that run after the start.
        expect(shared_lines(output, "init", directory).fetch("starts.rb")).to include(2, 3)
      end
    end

    it "arms the code live at every start with DIAG_LINE_COVERAGE_DISCOVERY=start" do
      Dir.mktmpdir("lc", root) do |directory|
        write_files(directory)
        output = run_steps(directory, "start", env: {"DIAG_LINE_COVERAGE_DISCOVERY" => "start"})

        expect(output.fetch("states")).to eq([["start", "start", "start"]])
      end
    end

    it "prepares its state for a record registered before any start" do
      Dir.mktmpdir("lc", root) do |directory|
        write_files(directory)
        output = run_steps(directory, "record", "gc", "start", "require_later", "open", "run_later", "coverage")

        expect(output.fetch("states").first(3)).to eq(
          [["record", "record", nil], ["gc", "record", nil], ["start", "record", "none"]]
        )
        expect(lines_in(directory, output.fetch("coverage").unpack1("m0"))).to eq("later.rb" => [1, 2, 3, 4, 5])
      end
    end
  end

  # Enabling a TracePoint for a target makes YJIT throw away all the code it compiled, so under
  # YJIT the public-line route moves to the global trap hook instead of enabling one.
  describe "under YJIT" do
    let(:root) { File.realpath(Datadog::CI::Git::LocalRepository.root) }
    let(:script) { File.join(__dir__, "fixtures", "line_coverage", "yjit_route.rb") }

    before do
      require "datadog_ci_native.#{RUBY_VERSION}_#{RUBY_PLATFORM}"
      skip "per-test line coverage is not supported on this Ruby" unless described_class.supported?
      skip "this Ruby has no YJIT" unless defined?(RubyVM::YJIT)

      # So that the child does not load the bootstrap of child processes.
      described_class.stop_collector
    end

    # In a child process, so that YJIT stays off in this process.
    def run_script(directory, yjit, *ruby_options)
      stdout, stderr, status = Open3.capture3(
        {"RUBY_YJIT_ENABLE" => nil, "DIAG_LINE_COVERAGE_START" => nil},
        RbConfig.ruby, *ruby_options, "-I", File.join(root, "lib"), script, root, directory, yjit
      )
      expect(status).to be_success, stderr
      JSON.parse(stdout)
    end

    def expect_method_lines(tests, directory, file_counts)
      prefix = File.join(directory.delete_prefix(File.join(root, "")), "")
      tests.zip(file_counts).each do |lines, file_count|
        file_count.times do |index|
          expect(lines.fetch("#{prefix}route_#{index}.rb")).to include(3, 4, 5)
        end
      end
    end

    it "keeps the public-line route while YJIT stays off" do
      Dir.mktmpdir("lc", root) do |directory|
        output = run_script(directory, "off")

        expect(output.fetch("route before")).to eq(["public-line", nil])
        expect(output.fetch("route after")).to eq(["public-line", nil])
        expect(output.fetch("TracePoints during the loads")).to eq(10)
        expect_method_lines(output.fetch("tests"), directory, [1, 11])
      end
    end

    it "moves to the global trap hook at the first tree it arms once YJIT is on, with the same lines" do
      skip "Ruby turns YJIT on at runtime from 3.3 on" unless RubyVM::YJIT.respond_to?(:enable)

      Dir.mktmpdir("lc", root) do |directory|
        off = run_script(directory, "off")
        enabled = run_script(directory, "enable", "--yjit-disable")

        expect(enabled.fetch("route before")).to eq(["public-line", nil])
        expect(enabled.fetch("route after")).to eq(["full", "YJIT on at a new tree"])
        expect(enabled.fetch("TracePoints before the loads")).to be >= 1
        expect(enabled.fetch("TracePoints during the loads")).to eq(0)
        expect(enabled.fetch("tests")).to eq(off.fetch("tests"))
        expect_method_lines(enabled.fetch("tests"), directory, [1, 11])
        invalidations = enabled.fetch("full invalidations during the loads")
        # Ruby 3.3 and 3.4 do not count them. One TracePoint per loaded file would make ten.
        expect(invalidations).to be <= 2 unless invalidations.nil?
      end
    end

    it "starts on the global trap hook when YJIT is on at the start, with the same lines" do
      Dir.mktmpdir("lc", root) do |directory|
        off = run_script(directory, "off")
        started = run_script(directory, "start", "--yjit")

        expect(started.fetch("route before")).to eq(["full", "YJIT on at the start"])
        expect(started.fetch("route after")).to eq(["full", "YJIT on at the start"])
        expect(started.values_at("TracePoints before the loads", "TracePoints during the loads")).to eq([0, 0])
        expect(started.fetch("tests")).to eq(off.fetch("tests"))
        expect_method_lines(started.fetch("tests"), directory, [1, 11])
      end
    end
  end
end
