# frozen_string_literal: true

require "socket"
require "openssl"

module PushNotifications
  # One HTTP/2 POST over TLS: Apple's notification servers speak nothing else (CYRA-1137, risk R-4).
  # Net::HTTP has no HTTP/2 and no gem in the bundle does, so this is the smallest client for one
  # request per connection: literal headers out, status and body back. Not a general HTTP/2 client.
  class Http2Post
    Response = Data.define(:status, :body)
    class Error < StandardError; end

    PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".b
    DATA = 0x0
    HEADERS = 0x1
    RST_STREAM = 0x3
    SETTINGS = 0x4
    PING = 0x6
    GOAWAY = 0x7
    END_STREAM = 0x1
    ACK = 0x1
    END_HEADERS = 0x4
    PADDED = 0x8
    PRIORITY = 0x20
    STREAM_ID = 1
    MAX_FRAME = 1 << 20
    # :status values the HPACK static table indexes directly (RFC 7541, appendix A).
    STATIC_STATUS = { 8 => 200, 9 => 204, 10 => 206, 11 => 304, 12 => 400, 13 => 404, 14 => 500 }.freeze
    # Huffman codes of the ten digits (RFC 7541, appendix B): any other status is three of them.
    DIGIT_CODES = { "00000" => "0", "00001" => "1", "00010" => "2", "011001" => "3", "011010" => "4",
                    "011011" => "5", "011100" => "6", "011101" => "7", "011110" => "8", "011111" => "9" }.freeze

    def self.call(...) = new(...).call

    def initialize(host:, path:, headers:, body:, timeout: 5)
      @host = host
      @path = path
      @headers = headers
      @body = body.to_s.b
      @timeout = timeout
    end

    def call
      @deadline = monotonic + @timeout
      socket = connect
      socket.write(PREFACE + frame(SETTINGS, 0, 0, "".b) +
                   frame(HEADERS, END_HEADERS, STREAM_ID, header_block) + frame(DATA, END_STREAM, STREAM_ID, @body))
      read_response(socket)
    ensure
      socket&.close
    end

    private

    def connect
      tcp = Socket.tcp(@host, 443, connect_timeout: @timeout)
      context = OpenSSL::SSL::SSLContext.new
      context.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER)
      context.alpn_protocols = [ "h2" ]
      ssl = OpenSSL::SSL::SSLSocket.new(tcp, context)
      ssl.sync_close = true
      ssl.hostname = @host
      handshake(ssl)
      raise Error, "server refused HTTP/2" unless ssl.alpn_protocol == "h2"

      ssl
    rescue StandardError
      (ssl || tcp)&.close
      raise
    end

    def handshake(ssl)
      loop do
        case ssl.connect_nonblock(exception: false)
        when :wait_readable then wait(ssl, read: true)
        when :wait_writable then wait(ssl, read: false)
        else return
        end
      end
    end

    def read_response(socket)
      status = nil
      body = "".b
      loop do
        type, flags, stream, payload = read_frame(socket)
        case type
        when SETTINGS then socket.write(frame(SETTINGS, ACK, 0, "".b)) if flags.nobits?(ACK)
        when PING then socket.write(frame(PING, ACK, 0, payload)) if flags.nobits?(ACK)
        when GOAWAY then raise Error, "connection closed by the server"
        when RST_STREAM then raise Error, "request reset by the server" if stream == STREAM_ID
        when HEADERS, DATA
          next unless stream == STREAM_ID

          if type == HEADERS
            status ||= status_from(unpadded(payload, flags, headers: true))
          else
            body << unpadded(payload, flags)
          end
          return Response.new(status: status, body: body) if flags.anybits?(END_STREAM)
        end
      end
    end

    def read_frame(socket)
      header = read_exactly(socket, 9)
      length = (header.getbyte(0) << 16) | (header.getbyte(1) << 8) | header.getbyte(2)
      raise Error, "frame too large" if length > MAX_FRAME

      stream = header.byteslice(5, 4).unpack1("N") & 0x7fff_ffff
      [ header.getbyte(3), header.getbyte(4), stream, read_exactly(socket, length) ]
    end

    def read_exactly(socket, size)
      buffer = "".b
      while buffer.bytesize < size
        chunk = socket.read_nonblock(size - buffer.bytesize, exception: false)
        case chunk
        when :wait_readable then wait(socket, read: true)
        when :wait_writable then wait(socket, read: false)
        when nil then raise Error, "connection closed"
        else buffer << chunk
        end
      end
      buffer
    end

    def wait(socket, read:)
      remaining = @deadline - monotonic
      ready = remaining.positive? && (read ? IO.select([ socket.to_io ], nil, nil, remaining) : IO.select(nil, [ socket.to_io ], nil, remaining))
      raise Error, "timeout" unless ready
    end

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def frame(type, flags, stream, payload)
      [ payload.bytesize >> 16, payload.bytesize & 0xffff, type, flags, stream ].pack("CnCCN") + payload
    end

    # Pseudo-headers first (RFC 9113, 8.3), every field a literal without indexing and without Huffman.
    def header_block
      fields = { ":method" => "POST", ":scheme" => "https", ":path" => @path, ":authority" => @host }.merge(@headers)
      fields.map { |name, value| "\x00".b + hpack_string(name.to_s.downcase) + hpack_string(value.to_s) }.join.b
    end

    def hpack_string(text)
      bytes = text.b
      hpack_integer(bytes.bytesize, 7) + bytes
    end

    def hpack_integer(value, prefix_bits)
      max = (1 << prefix_bits) - 1
      return [ value ].pack("C") if value < max

      out = [ max ].pack("C")
      value -= max
      while value >= 128
        out << [ (value % 128) + 128 ].pack("C")
        value /= 128
      end
      out << [ value ].pack("C")
    end

    def unpadded(payload, flags, headers: false)
      offset = flags.anybits?(PADDED) ? 1 : 0
      padding = flags.anybits?(PADDED) ? payload.getbyte(0).to_i : 0
      offset += 5 if headers && flags.anybits?(PRIORITY)
      payload.byteslice(offset, payload.bytesize - offset - padding).to_s
    end

    # Servers send :status as the first field. A form this decoder does not know leaves the status
    # nil, and the caller decides on the body instead.
    def status_from(block)
      position = 0
      position = skip_integer(block, position, 5) while (block.getbyte(position).to_i & 0xe0) == 0x20
      byte = block.getbyte(position)
      return if byte.nil?
      return STATIC_STATUS[byte & 0x7f] if byte.anybits?(0x80)
      return unless (byte.anybits?(0x40) ? byte & 0x3f : byte & 0x0f) == 8

      length = block.getbyte(position + 1).to_i
      raw = block.byteslice(position + 2, length & 0x7f).to_s
      Integer(length.anybits?(0x80) ? huffman_digits(raw) : raw, exception: false)
    end

    def skip_integer(block, position, prefix_bits)
      max = (1 << prefix_bits) - 1
      position += 1
      return position unless (block.getbyte(position - 1) & max) == max

      position += 1 while block.getbyte(position).to_i >= 128
      position + 1
    end

    def huffman_digits(raw)
      bits = raw.unpack1("B*")
      text = +""
      until bits.empty? || (bits.size < 8 && !bits.include?("0"))
        code = [ 5, 6 ].map { |size| bits[0, size] }.find { |prefix| DIGIT_CODES.key?(prefix) }
        return "" if code.nil?

        text << DIGIT_CODES[code]
        bits = bits[code.size..]
      end
      text
    end
  end
end
