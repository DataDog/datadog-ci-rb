# frozen_string_literal: true

require "zlib"
require "stringio"

module Datadog
  module CI
    module Transport
      module Gzip
        # Coverage payloads are the largest the library sends: the fastest level halves the time to compress them, for
        # 25-50% more bytes.
        COVERAGE_COMPRESSION_LEVEL = Zlib::BEST_SPEED

        module_function

        def compress(input, level = Zlib::DEFAULT_COMPRESSION)
          sio = StringIO.new
          gzip_writer = Zlib::GzipWriter.new(sio, level, Zlib::DEFAULT_STRATEGY)
          gzip_writer << input
          gzip_writer.close
          sio.string
        end

        def decompress(input)
          sio = StringIO.new(input)
          gzip_reader = Zlib::GzipReader.new(
            sio,
            external_encoding: Encoding::UTF_8,
            internal_encoding: Encoding::UTF_8
          )
          gzip_reader.read || ""
        ensure
          gzip_reader&.close
        end
      end
    end
  end
end
