# frozen_string_literal: true

module Ai
  # The most a request can cost, measured before it reaches the model (CYRA-1125): text by its bytes,
  # images by the model server's pixel ceiling, audio by its duration. The CloseYourIt AI keys and the organizations
  # reserve this much under their monthly caps, then count what the model really used.
  #
  # Content whose cost cannot be bounded beforehand — video, audio inside a chat, an unknown part, a
  # recording without a readable WAV header — is refused, close to the cap or not: a cap that lets
  # it through is no cap. Only sizes are read here; no text is kept or logged.
  module TokenEstimate
    # The message is written for whoever calls the API: it names the rule, never the content.
    class Unestimable < StandardError; end

    UNKNOWN_PART = "Only text and image parts can be sent: video, audio and other parts cannot be measured " \
                   "before they reach the model. Send audio to /v1/audio/transcriptions."
    UNREADABLE_AUDIO = "The audio must be a WAV file with a readable header: its length cannot be measured otherwise."
    INVALID_LIMIT = "max_tokens and max_completion_tokens must be whole numbers above zero."
    # WAV encodings whose length follows from the header alone: PCM, IEEE float, A-law and mu-law,
    # also inside the extensible header (0xFFFE) that names them in its sub-format.
    WAV_FORMATS = [ 1, 3, 6, 7 ].freeze
    WAV_EXTENSIBLE = 0xFFFE
    WAV_BITS = [ 8, 16, 24, 32, 64 ].freeze
    WAV_MAX_CHANNELS = 8
    WAV_SAMPLE_RATES = (1_000..384_000)
    # Chunks walked in a WAV header before giving up: real files carry two to four.
    WAV_MAX_CHUNKS = 64
    TEMPLATE_JSON = { space: " ", object_nl: " ", array_nl: " " }.freeze

    module_function

    # A chat completion: every message (text, images, tool calls), whatever else of the body reaches
    # the prompt (tools, schema), and the longest answer allowed, once per answer asked (`n`).
    def chat(payload, default_output:)
      payload = payload.deep_stringify_keys
      messages = payload["messages"]
      raise Unestimable, "messages must be a list." unless messages.is_a?(Array)

      output = output_limit(payload) || default_output
      text(payload.except("messages")) + template_tokens(payload, messages) +
        messages.sum { |message| message_tokens(message) } + (output * [ payload["n"].to_i, 1 ].max)
    end

    # What the chat template writes beyond the messages: the answer prompt, the tools preamble, and
    # the wrapping of every tool call and every tool answer.
    def template_tokens(payload, messages)
      hashes = messages.grep(Hash)
      calls = hashes.sum { |message| message["tool_calls"].is_a?(Array) ? message["tool_calls"].size : 0 }
      answers = hashes.count { |message| message["role"] == "tool" }
      Llm::Constants::PROMPT_TEMPLATE_TOKENS + (payload["tools"].present? ? Llm::Constants::TOOLS_TEMPLATE_TOKENS : 0) +
        (calls * Llm::Constants::TOOL_CALL_TEMPLATE_TOKENS) + (answers * Llm::Constants::TOOL_RESPONSE_TEMPLATE_TOKENS)
    end

    # The answer limit the request names, or nil when it names none. A limit that is not a whole
    # number above zero is refused: a negative one would shrink the reservation, and with it the room
    # every other request is checked against.
    def output_limit(payload)
      limits = payload.stringify_keys.values_at("max_tokens", "max_completion_tokens").compact
      raise Unestimable, INVALID_LIMIT unless limits.all? { |limit| limit.is_a?(Integer) && limit.positive? }

      limits.max
    end

    # Embeddings: each input is text, or a list of token ids that are already tokens.
    def embeddings(payload)
      input = payload["input"]
      items = input.is_a?(Array) && !input.all?(Integer) ? input : [ input ]
      items.sum do |item|
        case item
        when String then Llm::Constants::PER_MESSAGE_TOKENS + text(item)
        when Array
          raise Unestimable, "input must be text or lists of token ids." unless item.all?(Integer)

          Llm::Constants::PER_MESSAGE_TOKENS + item.size
        else raise Unestimable, "input must be text or lists of token ids."
        end
      end
    end

    # Rerank reads the query once beside every document.
    def rerank(payload)
      documents = payload["documents"]
      raise Unestimable, "documents must be a list." unless documents.is_a?(Array)

      query = text(payload["query"])
      documents.sum { |document| Llm::Constants::PER_MESSAGE_TOKENS + query + text(document) }
    end

    # A recording, by the seconds its WAV header declares, rounded up to the next whole second.
    def audio(io)
      [ audio_seconds(io).ceil, 1 ].max * Llm::Constants::AUDIO_TOKENS_PER_SECOND
    end

    # What the model reported, as input and output tokens, or nil when it reported nothing usable.
    # Whisper may report the seconds it heard instead of tokens: they count at the same rate.
    def reported(usage)
      return nil unless usage.is_a?(Hash)
      if usage["type"] == "duration" && usage["seconds"]
        return { tokens_input: usage["seconds"].to_f.ceil * Llm::Constants::AUDIO_TOKENS_PER_SECOND, tokens_output: 0 }
      end

      input = usage["prompt_tokens"] || usage["input_tokens"] || usage["total_tokens"]
      output = usage["completion_tokens"] || usage["output_tokens"]
      return nil if input.nil? && output.nil?

      { tokens_input: input.to_i, tokens_output: output.to_i }
    end

    # One token per byte: a token is never shorter than a byte of UTF-8. Anything else is measured as
    # JSON written with a space after every colon and comma, as the chat template writes tools and
    # arguments, and one more inside every bracket.
    def text(value) = value.is_a?(String) ? value.bytesize : JSON.generate(value, TEMPLATE_JSON).bytesize

    def message_tokens(message)
      raise Unestimable, "Each message must be an object." unless message.is_a?(Hash)

      Llm::Constants::PER_MESSAGE_TOKENS + text(message.except("content")) + content_tokens(message["content"])
    end

    def content_tokens(content)
      case content
      when nil then 0
      when String then text(content)
      when Array then content.sum { |part| part_tokens(part) }
      else raise Unestimable, "A message content must be text or a list of parts."
      end
    end

    # An image sent inline must say it is an image: a video behind `image_url` has no ceiling.
    def part_tokens(part)
      raise Unestimable, UNKNOWN_PART unless part.is_a?(Hash)

      case part["type"]
      when "text" then text(part["text"])
      when "image_url"
        raise Unestimable, UNKNOWN_PART unless part["image_url"].is_a?(Hash)

        url = part.dig("image_url", "url").to_s
        raise Unestimable, UNKNOWN_PART if url.start_with?("data:") && !url.start_with?("data:image/")

        Llm::Constants.image_tokens
      else raise Unestimable, UNKNOWN_PART
      end
    end

    # RIFF header → `fmt ` chunk → `data` chunk. The bytes after the `data` header are what the model
    # will hear, so they bound the length even when the declared size is wrong. The rate they play at
    # comes from the fields a decoder reads (sample rate, channels, sample size), never from the
    # declared byte rate alone: a header whose byte rate disagrees with them, or a second `fmt `
    # chunk, is refused, so it cannot shrink the reservation while the audio plays at full length.
    def audio_seconds(io)
      raise Unestimable, UNREADABLE_AUDIO unless io.respond_to?(:read) && io.respond_to?(:seek)

      io.rewind
      riff = io.read(12).to_s
      raise Unestimable, UNREADABLE_AUDIO unless riff.bytesize == 12 && riff.start_with?("RIFF") && riff[8, 4] == "WAVE"

      byte_rate = nil
      WAV_MAX_CHUNKS.times do
        head = io.read(8).to_s
        raise Unestimable, UNREADABLE_AUDIO unless head.bytesize == 8

        id, size = head.unpack("a4V")
        case id
        when "fmt "
          raise Unestimable, UNREADABLE_AUDIO if byte_rate

          byte_rate = wav_byte_rate(io.read(size).to_s)
          io.seek(size & 1, IO::SEEK_CUR)
        when "data"
          raise Unestimable, UNREADABLE_AUDIO unless byte_rate

          return (io.size - io.pos).fdiv(byte_rate)
        else
          io.seek(size + (size & 1), IO::SEEK_CUR)
        end
      end
      raise Unestimable, UNREADABLE_AUDIO
    ensure
      io.rewind if io.respond_to?(:rewind)
    end

    # Bytes per second as a decoder plays them: sample rate × channels × bytes per sample. The block
    # align and byte rate the header declares must agree with that, or the header is refused.
    def wav_byte_rate(fmt)
      raise Unestimable, UNREADABLE_AUDIO unless fmt.bytesize >= 16

      format, channels, sample_rate, byte_rate, block_align, bits = fmt.unpack("vvVVvv")
      if format == WAV_EXTENSIBLE
        raise Unestimable, UNREADABLE_AUDIO unless fmt.bytesize >= 40

        format = fmt.unpack1("@24v")
      end
      valid = WAV_FORMATS.include?(format) && channels.between?(1, WAV_MAX_CHANNELS) &&
              WAV_SAMPLE_RATES.cover?(sample_rate) && WAV_BITS.include?(bits) &&
              block_align == channels * bits / 8 && byte_rate == sample_rate * block_align
      raise Unestimable, UNREADABLE_AUDIO unless valid

      byte_rate
    end
  end
end
