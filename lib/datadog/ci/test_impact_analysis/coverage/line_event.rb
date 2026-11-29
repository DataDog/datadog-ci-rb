# frozen_string_literal: true

require "msgpack"

require_relative "line_files"

module Datadog
  module CI
    module TestImpactAnalysis
      module Coverage
        # A test's line coverage event, already packed by the line collector: the bytes that
        # Event#to_msgpack packs for the same ids and LineFiles of the same files.
        #
        # @internal
        class LineEvent
          FILES = "files"

          # @return [String] the event packed as msgpack
          attr_reader :encoded

          # @param test_id [Object] the test's span id; to_s gives the reported id
          # @param test_suite_id [Object] the test suite's span id; to_s gives the reported id
          # @param test_session_id [Object] the test session's span id; to_s gives the reported id
          # @param encoded [String] the event packed as msgpack
          def initialize(test_id:, test_suite_id:, test_session_id:, encoded:)
            @test_id = test_id
            @test_suite_id = test_suite_id
            @test_session_id = test_session_id
            @encoded = encoded
          end

          def test_id
            @test_id.to_s
          end

          def test_suite_id
            @test_suite_id.to_s
          end

          def test_session_id
            @test_session_id.to_s
          end

          # The collector packs every key, so the event is always complete.
          def valid?
            true
          end

          def to_msgpack(packer = nil)
            packer ||= MessagePack::Packer.new
            packer.buffer << @encoded
            packer
          end

          # Executed line numbers by file; true for a file without lines.
          def inspect_coverage
            coverage = {}
            MessagePack::Unpacker.new.feed_each(@encoded) do |event|
              event.fetch(FILES).each do |file|
                bitmap = file[LineFiles::BITMAP]
                coverage[file.fetch(LineFiles::FILENAME)] = bitmap.nil? || LineFiles.lines(bitmap)
              end
            end
            coverage
          end

          def to_s
            "Coverage::LineEvent[test_id=#{test_id}, test_suite_id=#{test_suite_id}, " \
              "test_session_id=#{test_session_id}, coverage=#{inspect_coverage}]"
          end

          # Return a human readable version of the event
          def pretty_print(q)
            q.group 0 do
              q.breakable
              q.text "Test ID: #{test_id}\n"
              q.text "Test Suite ID: #{test_suite_id}\n"
              q.text "Test Session ID: #{test_session_id}\n"
              q.group(2, "Files: [", "]\n") do
                q.seplist inspect_coverage.keys do |filename|
                  q.text filename
                end
              end
            end
          end
        end
      end
    end
  end
end
