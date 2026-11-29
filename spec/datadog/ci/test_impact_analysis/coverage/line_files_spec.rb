# frozen_string_literal: true

require "msgpack"
require "stringio"

require_relative "../../../../../lib/datadog/ci/test_impact_analysis/coverage/line_files"

RSpec.describe Datadog::CI::TestImpactAnalysis::Coverage::LineFiles do
  subject(:files) { described_class.from_bitmaps(bitmaps, files_without_lines) }

  # Lines 1 and 9 of lib/a.rb, line 3 of lib/b.rb.
  let(:bitmaps) do
    {
      "lib/a.rb" => [0b0000_0010, 0b0000_0010].pack("C*"),
      "lib/b.rb" => [0b0000_1000].pack("C*")
    }
  end
  let(:files_without_lines) { [] }

  def unpacked
    packer = MessagePack::Packer.new
    files.write_to(packer)
    MessagePack.unpack(packer.to_s)
  end

  it "writes a filename and a binary bitmap for each file with lines" do
    expect(unpacked).to eq(
      [
        {"filename" => "lib/a.rb", "bitmap" => bitmaps["lib/a.rb"]},
        {"filename" => "lib/b.rb", "bitmap" => bitmaps["lib/b.rb"]}
      ]
    )
    expect(unpacked.first.fetch("bitmap").encoding).to eq(Encoding::BINARY)
    expect(files.size).to eq(2)
  end

  context "with custom impacted files" do
    let(:root) { Datadog::CI::Git::LocalRepository.root }
    let(:files_without_lines) { ["docs/a.md", File.join(root, "docs/b.md"), "lib/a.rb", ""] }

    it "adds them without lines, repository-relative, once per file" do
      expect(unpacked.drop(2)).to eq([{"filename" => "docs/a.md"}, {"filename" => "docs/b.md"}])
      expect(files.size).to eq(4)
      expect(files.to_enum(:each).to_a).to eq(["lib/a.rb", "lib/b.rb", "docs/a.md", "docs/b.md"])
    end
  end

  context "when the caller gives the paths of the files with lines" do
    let(:files_without_lines) { ["docs/a.md", "lib/a.rb"] }

    it "leaves out the files without lines that are among them, as when it unpacks the bitmaps" do
      count, packed = described_class.pack(bitmaps)
      with_paths = described_class.new(count, packed, files_without_lines, bitmaps.keys)
      unpacking = described_class.new(count, packed, files_without_lines)

      expect(with_paths.to_enum(:each).to_a).to eq(["lib/a.rb", "lib/b.rb", "docs/a.md"])
      expect(with_paths.to_enum(:each).to_a).to eq(unpacking.to_enum(:each).to_a)
      expect(with_paths.size).to eq(3)
    end
  end

  context "when a file without lines comes more than once" do
    let(:root) { Datadog::CI::Git::LocalRepository.root }
    # A test's source file that the test also opened, once with its absolute path, and a file it opened twice
    let(:files_without_lines) { ["features/a.feature", File.join(root, "features/a.feature"), "docs/a.md", "docs/a.md"] }

    it "names it once" do
      expect(unpacked.drop(2)).to eq([{"filename" => "features/a.feature"}, {"filename" => "docs/a.md"}])
      expect(files.size).to eq(4)
    end
  end

  context "when a file without lines has a binary name" do
    let(:files_without_lines) { ["test/builder/line.ru".b, "test/\xFF.bin".b] }

    it "writes a name with UTF-8 bytes as a string, and other names as binary" do
      names = unpacked.drop(2).map { |entry| entry.fetch("filename") }

      expect(names).to eq(["test/builder/line.ru", "test/\xFF.bin".b])
      expect(names.map(&:encoding)).to eq([Encoding::UTF_8, Encoding::BINARY])
    end
  end

  context "when a test replaced File, as FakeFS does" do
    let(:root) { Datadog::CI::Git::LocalRepository.root }
    let(:files_without_lines) { ["#{root}/docs/b.md"] }

    before do
      files_without_lines
      stub_const("File", Class.new(StringIO))
    end

    it "still makes custom impacted files repository-relative" do
      expect(unpacked.drop(2)).to eq([{"filename" => "docs/b.md"}])
    end
  end

  describe "#inspect_coverage" do
    let(:files_without_lines) { ["docs/a.md"] }

    it "decodes the line numbers" do
      expect(files.inspect_coverage).to eq("lib/a.rb" => [1, 9], "lib/b.rb" => [3], "docs/a.md" => true)
    end
  end

  describe "bitmap helpers" do
    it "packs and unpacks bitmaps by path" do
      count, packed = described_class.pack(bitmaps)

      expect(count).to eq(2)
      expect(described_class.unpack(packed)).to eq(bitmaps)
    end

    it "unites bitmaps of different lengths" do
      union = described_class.union([0b0000_0010].pack("C*"), [0b0000_1000, 0b0000_0001].pack("C*"))

      expect(described_class.lines(union)).to eq([1, 3, 8])
      expect(union.encoding).to eq(Encoding::BINARY)
    end

    it "adds the lines of more bitmaps by path" do
      more = {"lib/a.rb" => [0b0000_0100].pack("C*"), "lib/c.rb" => [0b0000_0001].pack("C*")}

      added = described_class.add_bitmaps(bitmaps.dup, more)

      expect(added.transform_values { |bitmap| described_class.lines(bitmap) })
        .to eq("lib/a.rb" => [1, 2, 9], "lib/b.rb" => [3], "lib/c.rb" => [0])
    end
  end
end
