require "socket"

require_relative "../../../../lib/datadog/ci/transport/http"

RSpec.describe Datadog::CI::Transport::HTTP do
  subject(:transport) { described_class.new(host: host, port: port, **options) }

  let(:host) { "datadog-host" }
  let(:port) { 8132 }
  let(:timeout) { 10 }
  let(:ssl) { true }
  let(:options) { {} }

  shared_context "HTTP adapter stub" do
    let(:adapter) { instance_double(::Datadog::CI::Transport::Adapters::Net) }

    before do
      allow(::Datadog::CI::Transport::Adapters::Net).to receive(:new)
        .with(
          hostname: transport.host,
          port: transport.port,
          timeout_seconds: transport.timeout,
          ssl: transport.ssl,
          uds_path: transport.uds_path
        ).and_return(adapter)
    end
  end

  describe "#initialize" do
    context "given no options" do
      let(:options) { {} }

      it do
        is_expected.to have_attributes(
          host: host,
          port: port,
          timeout: Datadog::CI::Transport::HTTP::DEFAULT_TIMEOUT,
          ssl: true,
          uds_path: nil
        )
      end
    end

    context "given a :uds_path option" do
      let(:options) { {uds_path: "/var/run/datadog/apm.socket"} }

      it { is_expected.to have_attributes(uds_path: "/var/run/datadog/apm.socket") }
    end

    context "given a :port option" do
      let(:options) { {timeout: port} }

      it { is_expected.to have_attributes(timeout: port) }
    end

    context "given a :timeout option" do
      let(:options) { {timeout: timeout} }

      it { is_expected.to have_attributes(timeout: timeout) }
    end

    context "given a :ssl option" do
      let(:options) { {ssl: ssl} }

      context "with nil" do
        let(:ssl) { nil }

        it { is_expected.to have_attributes(ssl: true) }
      end

      context "with false" do
        let(:ssl) { false }

        it { is_expected.to have_attributes(ssl: false) }
      end
    end

    context "given a :compress option" do
      let(:options) { {compress: compress} }

      context "with nil" do
        let(:compress) { nil }

        it { is_expected.to have_attributes(compress: false) }
      end

      context "with false" do
        let(:compress) { true }

        it { is_expected.to have_attributes(compress: true) }
      end
    end

    context "given no :compression_level option" do
      it { is_expected.to have_attributes(compression_level: Zlib::DEFAULT_COMPRESSION) }
    end

    context "given a :compression_level option" do
      let(:options) { {compression_level: Zlib::BEST_SPEED} }

      it { is_expected.to have_attributes(compression_level: Zlib::BEST_SPEED) }
    end
  end

  describe "#request" do
    include_context "HTTP adapter stub"

    let(:path) { "/api/v1/intake" }
    let(:payload) { '{ "key": "value" }' }
    let(:headers) { {"Content-Type" => "application/json"} }
    let(:expected_headers) { headers }
    let(:request_options) { {accept_compressed_response: false} }

    let(:response_payload) { "sample payload" }
    let(:net_http_response) { double("Net::HTTP::Response", code: 200, body: response_payload, "[]": nil) }
    let(:http_response) { Datadog::CI::Transport::Adapters::Net::Response.new(net_http_response) }

    subject(:response) { transport.request(path: path, payload: payload, headers: headers, **request_options) }

    context "when request is successful" do
      let(:expected_payload) { payload }
      let(:expected_path) { path }
      let(:expected_headers) { headers }
      let(:expected_verb) { "post" }

      before do
        expect(adapter).to receive(:call).with(
          payload: expected_payload,
          path: expected_path,
          headers: expected_headers,
          verb: expected_verb
        ).and_return(http_response)
      end

      it "produces a response" do
        is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response)

        expect(response.code).to eq(200)
        expect(response.payload).to eq("sample payload")
        expect(response.request_compressed).to eq(false)
        expect(response.request_size).to eq(payload.bytesize)
        expect(response.response_size).to eq(response_payload.bytesize)
        expect(response.duration_ms).to be > 0
        expect(response.telemetry_error_type).to be_nil
        expect(response.system_error?).to be false
      end

      context "when accepting gzipped response" do
        let(:expected_headers) { {"Content-Type" => "application/json", "Accept-Encoding" => "gzip"} }
        let(:request_options) { {accept_compressed_response: true} }

        it { is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response) }
      end
    end

    context "when compressing payload" do
      let(:headers) { {"Content-Type" => "application/json"} }
      let(:expected_headers) { {"Content-Type" => "application/json", "Content-Encoding" => "gzip"} }
      let(:options) { {compress: true} }
      let(:post_request) { double(:post_request) }

      let(:expected_payload) { Datadog::CI::Transport::Gzip.compress(payload) }
      let(:expected_path) { path }
      let(:expected_headers) { headers }
      let(:expected_verb) { "post" }

      before do
        expect(adapter).to receive(:call).with(
          payload: expected_payload,
          path: expected_path,
          headers: expected_headers,
          verb: expected_verb
        ).and_return(http_response)
      end

      it "produces a response" do
        is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response)

        expect(response.code).to eq(200)
        expect(response.request_compressed).to eq(true)
        expect(response.request_size).to eq(expected_payload.bytesize)
      end

      context "at the fastest level" do
        let(:options) { {compress: true, compression_level: Zlib::BEST_SPEED} }
        let(:expected_payload) { Datadog::CI::Transport::Gzip.compress(payload, Zlib::BEST_SPEED) }

        it "compresses the payload at that level" do
          expect(response.request_compressed).to eq(true)
          expect(response.request_size).to eq(expected_payload.bytesize)
        end
      end
    end

    context "when request fails" do
      let(:request_options) { {backoff: 0} }

      context "when server returns 400" do
        let(:net_http_response) { double("Net::HTTP::Response", code: 400, body: "error", "[]": nil) }

        before do
          expect(adapter).to receive(:call).and_return(http_response)
        end

        it "produces a response" do
          expect(response).not_to be_ok
          expect(response.code).to eq(400)
          expect(response.system_error?).to be false
          expect(response.telemetry_error_type).to eq(Datadog::CI::Ext::Telemetry::ErrorType::STATUS_CODE)
        end
      end

      context "when server returns 429" do
        let(:no_backoff) { "0" }
        let(:response_429_no_backoff) do
          Datadog::CI::Transport::Adapters::Net::Response.new(
            double("Net::HTTP::Response", code: 429, body: "error", "[]": no_backoff)
          )
        end

        context "when backoff increases" do
          let(:high_backoff) { "31" }
          let(:response_429_high_backoff) do
            Datadog::CI::Transport::Adapters::Net::Response.new(
              double("Net::HTTP::Response", code: 429, body: "error", "[]": high_backoff)
            )
          end

          before do
            expect(adapter).to receive(:call).and_return(response_429_no_backoff).once
            expect(adapter).to receive(:call).and_return(response_429_high_backoff).once
          end

          it "retries until backoff is over 30, afterwards returns failed response" do
            is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response)

            expect(response.code).to eq(429)
          end
        end

        context "when the call eventually succeeds" do
          before do
            expect(adapter).to(
              receive(:call).and_return(response_429_no_backoff).exactly(described_class::MAX_RETRIES).times
            )
            expect(adapter).to receive(:call).and_return(http_response).once
          end

          it "produces a response" do
            is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response)

            expect(response.code).to eq(200)
          end
        end
      end

      context "when server returns 503" do
        let(:response_503) do
          Datadog::CI::Transport::Adapters::Net::Response.new(
            double("Net::HTTP::Response", code: 503, body: "error", "[]": nil)
          )
        end

        context "when succeeds after retries" do
          before do
            expect(Datadog.logger).not_to receive(:warn)
            expect(adapter).to receive(:call).and_return(response_503).exactly(described_class::MAX_RETRIES).times
            expect(adapter).to receive(:call).and_return(http_response)
          end

          it "produces a response" do
            is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response)

            expect(response.code).to eq(200)
          end
        end

        context "when retries are exhausted" do
          before do
            expect(adapter).to receive(:call).and_return(response_503).exactly(described_class::MAX_RETRIES + 1).times
          end

          it "returns failed response" do
            expect(Datadog.logger).to receive(:warn).with("Failed to send request to #{path} with server error 503").once

            is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response)

            expect(response.code).to eq(503)
            expect(response.system_error?).to be true
          end
        end

        context "when the retry time limit is exceeded" do
          before do
            allow(Datadog::Core::Utils::Time).to receive(:get_time).and_return(0, 0, 51)
            expect(adapter).to receive(:call).and_return(response_503).once
          end

          it "logs the final server error once" do
            expect(Datadog.logger).to receive(:warn).with("Failed to send request to #{path} with server error 503").once

            expect(response).to eq(response_503)
          end
        end
      end

      context "when network connection fails" do
        context "when succeeds after retries" do
          before do
            expect(adapter).to receive(:call).and_raise(Errno::ECONNRESET).exactly(described_class::MAX_RETRIES).times
            expect(adapter).to receive(:call).and_return(http_response)
          end

          it "produces a response" do
            is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response)

            expect(response.code).to eq(200)
          end
        end

        context "when retries are exhausted" do
          before do
            expect(adapter).to receive(:call).and_raise(Errno::ECONNRESET).exactly(described_class::MAX_RETRIES + 1).times
          end

          it "returns ErrorRsponse" do
            expect(response.error).to be_kind_of(Errno::ECONNRESET)
            expect(response.telemetry_error_type).to eq(Datadog::CI::Ext::Telemetry::ErrorType::NETWORK)
          end
        end
      end

      context "when non-retriable errors occur" do
        shared_examples "non-retriable error behavior" do |error_class|
          it "fails immediately without retries" do
            expect(adapter).to receive(:call).and_raise(error_class).once

            expect(response).to be_a(described_class::ErrorResponse)
            expect(response.error).to be_kind_of(error_class)
            expect(response.unexpected_error?).to be false
            expect(response.system_error?).to be false
          end
        end

        context "with Timeout::Error" do
          include_examples "non-retriable error behavior", Timeout::Error
        end

        context "with Errno::EINVAL" do
          include_examples "non-retriable error behavior", Errno::EINVAL
        end

        context "with Net::HTTPBadResponse" do
          include_examples "non-retriable error behavior", Net::HTTPBadResponse
        end
      end

      context "when unexpected errors occur" do
        shared_examples "unexpected error behavior" do |error_class|
          it "returns ErrorResponse without retries instead of raising" do
            expect(adapter).to receive(:call).and_raise(error_class).once
            expect(Datadog.logger).to receive(:warn).with(/unexpected error #{error_class}/)

            expect(response).to be_a(described_class::ErrorResponse)
            expect(response.error).to be_kind_of(error_class)
            expect(response.unexpected_error?).to be true
            expect(response.system_error?).to be true
            expect(response.telemetry_error_type).to eq(Datadog::CI::Ext::Telemetry::ErrorType::NETWORK)
          end
        end

        context "with Errno::ECONNREFUSED" do
          include_examples "unexpected error behavior", Errno::ECONNREFUSED
        end

        context "with Errno::ENOENT" do
          include_examples "unexpected error behavior", Errno::ENOENT
        end

        context "with IOError" do
          include_examples "unexpected error behavior", IOError
        end
      end

      context "when retriable errors occur" do
        shared_examples "retriable error behavior" do |error_class|
          context "when succeeds after retries" do
            before do
              expect(adapter).to receive(:call).and_raise(error_class).exactly(described_class::MAX_RETRIES).times
              expect(adapter).to receive(:call).and_return(http_response)
            end

            it "retries and eventually succeeds" do
              is_expected.to be_a_kind_of(Datadog::CI::Transport::Adapters::Net::Response)
              expect(response.code).to eq(200)
            end
          end

          context "when retries are exhausted" do
            before do
              expect(adapter).to receive(:call).and_raise(error_class).exactly(described_class::MAX_RETRIES + 1).times
            end

            it "returns ErrorResponse after all retries" do
              expect(response).to be_a(described_class::ErrorResponse)
              expect(response.error).to be_kind_of(error_class)
              expect(response.unexpected_error?).to be false
              expect(response.system_error?).to be false
            end
          end
        end

        context "with Errno::ECONNRESET" do
          include_examples "retriable error behavior", Errno::ECONNRESET
        end

        context "with EOFError" do
          include_examples "retriable error behavior", EOFError
        end

        context "with SocketError" do
          include_examples "retriable error behavior", SocketError
        end
      end

      context "when retry time limit is exceeded" do
        let(:request_options) { {backoff: 0} }

        before do
          # Mock time to simulate long retry duration - start time and check time
          allow(Datadog::Core::Utils::Time).to receive(:get_time).and_return(0, 0, 51) # start=0s, first call=0s, check=51s

          expect(adapter).to receive(:call).and_raise(Errno::ECONNRESET).once
        end

        it "stops retrying after MAX_RETRY_TIME and returns error response" do
          expect(response).to be_a(described_class::ErrorResponse)
          expect(response.error).to be_kind_of(Errno::ECONNRESET)
        end
      end
    end
  end

  describe "#request to a port nobody listens on" do
    let(:host) { "127.0.0.1" }
    # A socket bound to the port and not listening holds it, so connections to it are refused.
    let(:reserved) { Socket.new(:INET, :STREAM).tap { |socket| socket.bind(Addrinfo.tcp(host, 0)) } }
    let(:port) { reserved.local_address.ip_port }
    let(:options) { {ssl: false, timeout: 1} }

    after { reserved.close }

    it "returns ErrorResponse with the refused connection instead of raising" do
      allow(Datadog.logger).to receive(:warn)

      response = transport.request(path: "/api/v2/citestcycle", payload: "{}", headers: {})

      expect(response).to be_a(described_class::ErrorResponse)
      expect(response.error).to be_kind_of(Errno::ECONNREFUSED)
      expect(response.unexpected_error?).to be true
      expect(Datadog.logger).to have_received(:warn).with(/unexpected error Errno::ECONNREFUSED/)
    end
  end
end
