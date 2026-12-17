# frozen_string_literal: true

require "rails_helper"

RSpec.describe PushNotifications::Http2Post do
  subject(:client) do
    described_class.new(host: "api.push.apple.com", path: "/3/device/abc", headers: { "apns-topic" => "it.app" }, body: "{}")
  end

  # Serves pre-built frames one read at a time and records what the client writes back.
  let(:socket_class) do
    Class.new do
      attr_reader :written

      def initialize(bytes)
        @bytes = bytes.b
        @written = "".b
      end

      def read_nonblock(size, exception: true)
        return nil if @bytes.empty?

        chunk = @bytes.byteslice(0, size)
        @bytes = @bytes.byteslice(size..).to_s
        chunk
      end

      def write(data) = @written << data
    end
  end

  def frame(type, flags, stream, payload)
    [ payload.bytesize >> 16, payload.bytesize & 0xffff, type, flags, stream ].pack("CnCCN") + payload.b
  end

  before { client.instance_variable_set(:@deadline, Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5) }

  describe "header encoding (RFC 7541)" do
    it "encodes integers with a prefix like the RFC example" do
      expect(client.send(:hpack_integer, 10, 5).bytes).to eq([ 10 ])
      expect(client.send(:hpack_integer, 1337, 5).bytes).to eq([ 0x1f, 0x9a, 0x0a ])
    end

    it "sends pseudo-headers first, as literals without indexing" do
      block = client.send(:header_block)

      expect(block.byteslice(0, 9).bytes).to eq([ 0x00, 7, *":method".bytes ])
      expect(block).to include(":path".b, "/3/device/abc".b, "apns-topic".b, "it.app".b)
    end
  end

  describe "status decoding" do
    it "reads an indexed status" do
      expect(client.send(:status_from, "\x88".b)).to eq(200)
      expect(client.send(:status_from, "\x8c".b)).to eq(400)
    end

    it "reads a literal status, plain or Huffman-encoded" do
      expect(client.send(:status_from, "\x08\x03403".b)).to eq(403)
      expect(client.send(:status_from, "\x48\x82\x68\x20".b)).to eq(410)
    end

    it "skips a dynamic table size update before the status" do
      expect(client.send(:status_from, "\x3f\xe1\x1f\x88".b)).to eq(200)
    end
  end

  it "reads the response of its stream and acknowledges the server settings" do
    bytes = frame(0x4, 0, 0, "") + frame(0x1, 0x4, 1, "\x88") + frame(0x0, 0x1, 1, '{"reason":"x"}')
    socket = socket_class.new(bytes)

    response = client.send(:read_response, socket)

    expect(response).to have_attributes(status: 200, body: '{"reason":"x"}')
    expect(socket.written).to eq(frame(0x4, 0x1, 0, ""))
  end

  it "stops when the server resets the request" do
    socket = socket_class.new(frame(0x3, 0, 1, "\x00\x00\x00\x02"))

    expect { client.send(:read_response, socket) }.to raise_error(described_class::Error)
  end

  describe "a local stream with real nonblocking reads" do
    around do |example|
      @reader, @writer = UNIXSocket.pair
      example.run
    ensure
      @reader.close
      @writer.close
    end

    it "acknowledges only new settings and pings and ignores unrelated streams" do
      ping = "12345678"
      @writer.write(frame(4, 1, 0, "") + frame(6, 0, 0, ping) + frame(6, 1, 0, ping))
      @writer.write(frame(3, 0, 3, "\0" * 4) + frame(1, 5, 3, "\x8e") + frame(8, 0, 0, "\0\0\0\1"))
      @writer.write(frame(1, 0x2c, 1, "\x02" + "\0" * 5 + "\x88" + "xx") + frame(0, 9, 1, "\x01okx"))
      expect(client.send(:read_response, @reader)).to have_attributes(status: 200, body: "ok")
      expect(@writer.read_nonblock(128)).to eq(frame(6, 1, 0, ping))
    end

    it "fails immediately on a connection shutdown" do
      @writer.write(frame(7, 0, 0, "\0" * 8))
      expect { client.send(:read_response, @reader) }.to raise_error(described_class::Error, /closed by the server/)
    end

    it "rejects oversized frames before reading the payload" do
      @writer.write([ 16, 1, 0, 1, 1 ].pack("CnCCN"))
      expect { client.send(:read_response, @reader) }.to raise_error(described_class::Error, "frame too large")
    end

    it "rejects a truncated frame" do
      @writer.write(frame(0, 1, 1, "abc").chop)
      @writer.close_write
      expect { client.send(:read_response, @reader) }.to raise_error(described_class::Error, "connection closed")
    end

    it "waits for writable and readable sockets within the same deadline" do
      client.send(:wait, @reader, read: false)
      @writer.write("a")
      client.send(:wait, @reader, read: true)
      expect(@reader.read_nonblock(1)).to eq("a")
    end

    it "stops waiting when the stream is silent" do
      client.instance_variable_set(:@deadline, Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.02)
      expect { client.send(:read_response, @reader) }.to raise_error(described_class::Error, "timeout")
      expect { client.send(:wait, @reader, read: false) }.to raise_error(described_class::Error, "timeout")
    end
  end

  it "distinguishes short table updates, unknown names and invalid Huffman literals" do
    expect(client.send(:status_from, "\x20\x89".b)).to eq(204)
    expect(client.send(:status_from, "".b)).to be_nil
    expect(client.send(:status_from, "\x01\x03410".b)).to be_nil
    expect(client.send(:status_from, "\x08\x81\xff".b)).to be_nil
  end
end
