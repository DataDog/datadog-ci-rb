# frozen_string_literal: true

require_relative "../../../../lib/datadog/ci/utils/test_name"

RSpec.describe Datadog::CI::Utils::TestName do
  describe ".normalize" do
    subject(:normalize) { described_class.normalize(name) }

    context "when name is nil" do
      let(:name) { nil }

      it { is_expected.to be_nil }
    end

    context "when name is not a string" do
      let(:name) { :minitest }

      it { is_expected.to eq(:minitest) }
    end

    context "when name does not contain generated Ruby values" do
      let(:name) { "User logs in with a valid password" }

      it { is_expected.to eq(name) }
    end

    it "normalizes Ruby object inspections" do
      expect(described_class.normalize("is expected to eq #<User:0x000000010 @id=1>"))
        .to eq("is expected to eq OBJECT:User")
      expect(described_class.normalize("is expected to eq #<Admin::User:0x000000010 @id=1>"))
        .to eq("is expected to eq OBJECT:Admin::User")
    end

    it "normalizes date values" do
      expect(described_class.normalize("is expected to eq #<Date: 2026-07-09 ((2461231j,0s,0n),+0s,2299161j)>"))
        .to eq("is expected to eq DATE")
      expect(described_class.normalize("expires on 2026-07-09"))
        .to eq("expires on DATE")
      expect(described_class.normalize("expires on Thu, 09 Jul 2026"))
        .to eq("expires on DATE")
    end

    it "normalizes time values" do
      expect(described_class.normalize("created at 2026-07-09 10:11:12 +0200"))
        .to eq("created at TIME")
      expect(described_class.normalize("created at 2026-07-09T10:11:12Z"))
        .to eq("created at TIME")
      expect(described_class.normalize("created at Thu, 09 Jul 2026 10:11:12 CEST"))
        .to eq("created at TIME")
    end

    it "does not normalize plain class names" do
      expect(described_class.normalize("is expected to eq User"))
        .to eq("is expected to eq User")
      expect(described_class.normalize("is expected to be a Time"))
        .to eq("is expected to be a Time")
      expect(described_class.normalize("is expected to be_kind_of Admin::User"))
        .to eq("is expected to be_kind_of Admin::User")
    end

    it "normalizes inspected class objects" do
      expect(described_class.normalize("is expected to eq #<Class:User>"))
        .to eq("is expected to eq CLASS:User")
      expect(described_class.normalize("is expected to eq #<Class:0x000000010>"))
        .to eq("is expected to eq CLASS")
    end

    it "normalizes ActiveRecord class inspections" do
      expect(described_class.normalize("record=Article (call 'Article.connection' to establish a connection)"))
        .to eq("record=Article")
      expect(described_class.normalize("record=Admin::Article (call 'Admin::Article.connection' to establish a connection)"))
        .to eq("record=Admin::Article")
      expect(described_class.normalize("record=Article(id: integer)"))
        .to eq("record=Article")
      expect(described_class.normalize("record=Article(id: integer, any_comments_hidden: boolean, ... tag_list: )"))
        .to eq("record=Article")
      expect(described_class.normalize("record=Admin::Article(id: integer, title: string, published: boolean)"))
        .to eq("record=Admin::Article")
    end

    it "normalizes range values" do
      expect(described_class.normalize("is expected to eq 1..10"))
        .to eq("is expected to eq RANGE")
      expect(described_class.normalize("is expected to eq :a...:z"))
        .to eq("is expected to eq RANGE")
      expect(described_class.normalize("is expected to eq 2026-07-09..2026-07-10"))
        .to eq("is expected to eq RANGE")
    end

    it "preserves the boundary consumed by a preceding range" do
      expect(described_class.normalize('"a".."z":a...:z')).to eq("RANGE:a...:z")
      expect(described_class.normalize('"a".."z""a".."z"')).to eq('RANGE"a".."z"')
      expect(described_class.normalize('"a".."z" :a...:z')).to eq("RANGE RANGE")
    end

    it "normalizes array values" do
      expect(described_class.normalize("is expected to eq [1, 2, 3]"))
        .to eq("is expected to eq ARRAY")
      expect(described_class.normalize("is expected to eq []"))
        .to eq("is expected to eq ARRAY")
    end

    it "normalizes hash values" do
      expect(described_class.normalize("is expected to eq {:a=>1, :b=>2}"))
        .to eq("is expected to eq HASH")
      expect(described_class.normalize("is expected to eq {user_id: 1}"))
        .to eq("is expected to eq HASH")
    end

    it "uses String#strip whitespace rules for collection literals" do
      strips_leading_nul = "\0a".strip == "a"
      array = "[ \0true\0 ]"
      hash = "{ \0a: 1\0 }"
      quoted_hash = "{ \0\"a\": 1\0 }"

      expect(described_class.normalize("[\0]")).to eq("ARRAY")
      expect(described_class.normalize("{\0}")).to eq("HASH")
      expect(described_class.normalize(array)).to eq(strips_leading_nul ? "ARRAY" : array)
      expect(described_class.normalize(hash)).to eq(strips_leading_nul ? "HASH" : hash)
      expect(described_class.normalize(quoted_hash)).to eq(strips_leading_nul ? "HASH" : quoted_hash)
    end

    it "preserves NUL bytes inside human labels" do
      expect(described_class.normalize("[\0beta\0]")).to eq("[\0beta\0]")
      expect(described_class.normalize("{foo,\0bar: 1}")).to eq("{foo,\0bar: 1}")
      expect(described_class.normalize("{a\0: 1}")).to eq("{a\0: 1}")
    end

    it "normalizes collection literals with 300 characters between delimiters" do
      expect(described_class.normalize("[1#{" " * 299}]"))
        .to eq("ARRAY")
      expect(described_class.normalize("{a:#{" " * 298}}"))
        .to eq("HASH")
    end

    it "preserves collection literals with more than 300 characters between delimiters" do
      array = "[1#{" " * 300}]"
      hash = "{a:#{" " * 299}}"

      expect(described_class.normalize(array)).to eq(array)
      expect(described_class.normalize(hash)).to eq(hash)
    end

    it "normalizes inner collections when the outer collection exceeds the limit" do
      expect(described_class.normalize("[#{" " * 301}[1]]"))
        .to eq("[#{" " * 301}ARRAY]")
      expect(described_class.normalize("{#{" " * 301}{a: 1}}"))
        .to eq("{#{" " * 301}HASH}")
    end

    it "does not normalize human labels that only look a little like Ruby literals" do
      expect(described_class.normalize("feature flag [beta] is enabled"))
        .to eq("feature flag [beta] is enabled")
      expect(described_class.normalize("renders {template}"))
        .to eq("renders {template}")
      expect(described_class.normalize("User logs in"))
        .to eq("User logs in")
      expect(described_class.normalize("record=:Article"))
        .to eq("record=:Article")
    end

    it "returns plain names unchanged without copying" do
      plain = +"renders the dashboard for an active user"
      expect(described_class.normalize(plain)).to equal(plain)
    end

    it "normalizes combined inspect, time, date, range, and collection values" do
      input = "handles #<Order:0x001 @id=1> with #<Date: 2026-07-09 ((2461231j,0s,0n),+0s,2299161j)> " \
        "at 2026-07-09 10:11:12 +0200 and 2026-07-10 for 1..5 with {:a=>1}"
      expect(described_class.normalize(input))
        .to eq("handles OBJECT:Order with DATE at TIME and DATE for RANGE with HASH")
    end

    it "normalizes object inspections containing nested Date, Time, DateTime, and Class inspections" do
      expect(described_class.normalize("is expected to eq #<User:0x123 @birthday=#<Date: 2026-07-09>, @id=123>"))
        .to eq("is expected to eq OBJECT:User")
      expect(described_class.normalize("is expected to eq #<User:0x123 @created_at=#<Time: 2026-07-09>, @id=123>"))
        .to eq("is expected to eq OBJECT:User")
      expect(described_class.normalize("is expected to eq #<User:0x123 @updated_at=#<DateTime: 2026-07-09>, @id=123>"))
        .to eq("is expected to eq OBJECT:User")
      expect(described_class.normalize("is expected to eq #<User:0x123 @klass=#<Class:0x000000010>, @id=123>"))
        .to eq("is expected to eq OBJECT:User")
      expect(described_class.normalize("is expected to eq #<User:0x123 @klass=#<Class:Admin::User>, @id=123>"))
        .to eq("is expected to eq OBJECT:User")
      expect(described_class.normalize("is expected to eq #<0x000000010>"))
        .to eq("is expected to eq OBJECT")
    end
  end
end
