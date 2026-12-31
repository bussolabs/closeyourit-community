# frozen_string_literal: true

module Coworkers
  module Rooms
    class Uploads
      COUNT = 6
      TOTAL = 20.megabytes
      Invalid = Class.new(StandardError)
      TYPES = {
        "image/png" => %w[png], "image/jpeg" => %w[jpg jpeg], "image/gif" => %w[gif], "image/webp" => %w[webp],
        "application/pdf" => %w[pdf], "text/plain" => %w[txt log], "text/markdown" => %w[md markdown],
        "video/mp4" => %w[mp4 m4v], "video/quicktime" => %w[mov], "video/webm" => %w[webm],
        "video/x-matroska" => %w[mkv], "video/x-msvideo" => %w[avi]
      }.freeze
      ACTIVE = %r{<\s*(?:!doctype|html|head|body|script|svg|iframe|object|embed|\?xml)\b|javascript\s*:|<[^>\n]{1,512}\son\w+\s*=}in
      PDF_ACTION = %r{/(?:JavaScript|JS|Launch|OpenAction|EmbeddedFile|RichMedia|AA)\b}in

      def initialize(files:, count:)
        @files = files || []
        @count = count || 0
      end

      def attributes
        raise Invalid unless @files.is_a?(Array) && @files.length <= COUNT && @files.length.to_s == @count.to_s
        raise Invalid unless @files.all? { |file| file.is_a?(ActionDispatch::Http::UploadedFile) && file.size.positive? }
        raise Invalid if @files.sum(&:size) > TOTAL

        @files.each_with_index.map { |file, index| inspect_file(file, index) }
      rescue IOError, EOFError, EncodingError, ArgumentError
        raise Invalid
      end

      private

      def inspect_file(file, position)
        name = file.original_filename.to_s.unicode_normalize(:nfc)
        raise Invalid unless name.valid_encoding? && name.bytesize.between?(1, 200) && !name.match?(%r{[\\/<>]|\p{Cc}|\p{Cf}})
        raise Invalid unless name == name.strip && !name.start_with?(".")

        extension = File.extname(name).delete_prefix(".").downcase
        type = TYPES.find { |_type, extensions| extensions.include?(extension) }&.first
        raise Invalid unless Attachable.allowed?(content_type: type, byte_size: file.size)

        file.rewind
        bytes = file.read(file.size + 1)&.b
        raise Invalid unless bytes && bytes.bytesize == file.size && !bytes.match?(ACTIVE)

        verify_type(bytes, type)
        { filename: name, content_type: type, position:, byte_size: bytes.bytesize, payload: bytes,
          digest: Digest::SHA256.hexdigest(bytes) }
      end

      # Neither a client Content-Type nor a filename is proof of a binary file's type.
      def verify_type(bytes, type)
        sniffed = Marcel::MimeType.for(StringIO.new(bytes))
        if type.start_with?("text/")
          raise Invalid unless %w[application/octet-stream text/plain text/markdown].include?(sniffed)
          raise Invalid if bytes.include?("\0") || !bytes.dup.force_encoding("UTF-8").valid_encoding?
        else
          raise Invalid unless sniffed == type
          raise Invalid if type == "application/pdf" && bytes.match?(PDF_ACTION)
          verify_raster(bytes, type) if type.start_with?("image/")
        end
      end

      def verify_raster(bytes, type)
        valid = case type
        when "image/png" then bytes.end_with?("IEND\xAE\x42\x60\x82".b)
        when "image/jpeg" then bytes.end_with?("\xFF\xD9".b)
        when "image/gif" then bytes.end_with?(";")
        when "image/webp" then bytes.bytesize >= 12 && bytes.unpack1("@4V") == bytes.bytesize - 8
        end
        raise Invalid unless valid
      end
    end
  end
end
