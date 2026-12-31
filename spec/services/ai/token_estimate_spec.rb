# frozen_string_literal: true

require "rails_helper"

# CYRA-1125: the most a request can cost, measured before it reaches the model. Never below the real
# count for what can be measured; refused, close to the cap or not, for what cannot.
RSpec.describe Ai::TokenEstimate do
  let(:per_message) { Ai::Llm::Constants::PER_MESSAGE_TOKENS }

  # JSON as the estimate measures it: wider than the chat template writes it.
  def json(value) = JSON.generate(value, described_class::TEMPLATE_JSON).bytesize

  describe ".chat" do
    let(:payload) { { "model" => "vlm-fast", "messages" => [ { "role" => "user", "content" => "città" } ] } }
    let(:rest) { json({ "model" => "vlm-fast" }) + Ai::Llm::Constants::PROMPT_TEMPLATE_TOKENS }
    let(:wrapping) { per_message + json({ "role" => "user" }) }

    it "counts each byte of text as a token, plus the wrapping of each message and the default answer" do
      expect(described_class.chat(payload, default_output: 100)).to eq(rest + wrapping + "città".bytesize + 100)
    end

    it "takes the answer limit the request asks for, the larger of the two names, once per answer" do
      asked = payload.merge("max_tokens" => 10, "max_completion_tokens" => 20, "n" => 3)
      rest = json(asked.except("messages")) + Ai::Llm::Constants::PROMPT_TEMPLATE_TOKENS

      expect(described_class.chat(asked, default_output: 100)).to eq(rest + wrapping + "città".bytesize + 60)
    end

    it "counts every image at the model server's pixel ceiling, with symbol keys as the organization's client sends them" do
      content = [ { type: "text", text: "what is this" },
                  { type: "image_url", image_url: { url: "data:image/png;base64,#{"A" * 10_000}" } } ]
      estimate = described_class.chat({ messages: [ { role: "user", content: } ], max_tokens: 5 }, default_output: 0)

      expect(estimate).to be < 10_000 + Ai::Llm::Constants.image_tokens
      expect(estimate).to be >= "what is this".bytesize + Ai::Llm::Constants.image_tokens + 5
    end

    # The ceiling is the model server's own setting, not a number of ours (CYRA-1125).
    describe "image ceiling" do
      around do |example|
        saved = ENV.fetch("AI_IMAGE_MAX_PIXELS", nil)
        example.run
      ensure
        saved ? ENV["AI_IMAGE_MAX_PIXELS"] = saved : ENV.delete("AI_IMAGE_MAX_PIXELS")
      end

      let(:image) { { messages: [ { role: "user", content: [ { type: "image_url", image_url: { url: "https://img.test/a.png" } } ] } ] } }

      it "reads the pixels the model server lets through, in 32×32 pixel tokens plus the two markers" do
        ENV["AI_IMAGE_MAX_PIXELS"] = "1003520"
        small = described_class.chat(image, default_output: 0)
        ENV["AI_IMAGE_MAX_PIXELS"] = "16777216"

        expect(Ai::Llm::Constants.image_tokens).to eq(16_384 + 2)
        expect(described_class.chat(image, default_output: 0) - small).to eq(16_384 - 980)
      end

      it "keeps the model's own ceiling when the setting is missing or not a whole number above zero" do
        ENV.delete("AI_IMAGE_MAX_PIXELS")
        expect(Ai::Llm::Constants.image_tokens).to eq(16_386)

        [ "", "abc", "0", "-5", "1.5" ].each do |value|
          ENV["AI_IMAGE_MAX_PIXELS"] = value
          expect(Ai::Llm::Constants.image_tokens).to eq(16_386)
        end
      end
    end

    # The margin above the cap is what the model counts beyond the reservation. For every shape the
    # gateway and the organization's client send, the reservation is at least the most the Qwen3
    # chat template can make the model count (spec/support/qwen_chat_template.rb): the margin is zero.
    describe "against the most the model can count" do
      let(:tool) do
        { type: "function", function: { name: "search_tickets", description: "Find tickets <by> text & status",
                                         parameters: { type: "object", properties: { query: { type: "string" }, limit: { type: "integer" } },
                                                       required: [ "query" ] } } }
      end
      let(:image) { { type: "image_url", image_url: { url: "data:image/png;base64,AAAA" } } }
      let(:shapes) do
        { "a short question" => { messages: [ { role: "user", content: "hi" } ] },
          "an empty message" => { messages: [ { role: "user", content: "" } ] },
          "accents, ideograms and emoji" => { messages: [ { role: "system", content: "s" }, { role: "user", content: "città 東京 🙂" } ] },
          "an image" => { messages: [ { role: "user", content: [ { type: "text", text: "what" }, image ] } ] },
          "an image in the system message" => { messages: [ { role: "system", content: [ image ] }, { role: "user", content: "x" } ], tools: [ tool ] },
          "two tools" => { messages: [ { role: "user", content: "x" } ], tools: [ tool, tool ] },
          "tools and a system message" => { messages: [ { role: "system", content: "s" }, { role: "user", content: "x" } ], tools: [ tool ] },
          "tool calls and their answers" => {
            messages: [ { role: "user", content: "x" },
                        { role: "assistant", content: nil,
                          tool_calls: [ { function: { name: "a", arguments: { "q" => [ 1, 2, { "k" => "v" } ] } } },
                                        { function: { name: "b", arguments: "{}" } } ] },
                        { role: "tool", content: "{}" }, { role: "tool", content: "" } ],
            tools: [ tool ] },
          "a long conversation of empty turns" => { messages: Array.new(50) { |index| { role: index.even? ? "user" : "assistant", content: "" } } },
          "several answers" => { messages: [ { role: "user", content: "x" } ], n: 3, max_tokens: 7 } }
      end

      it "reserves at least that much for every shape" do
        shapes.each do |name, shape|
          expect(described_class.chat(shape, default_output: 100))
            .to be >= QwenChatTemplate.most_tokens(shape, default_output: 100), "#{name} reserves less than the model can count"
        end
      end

      it "reserves at least that much for what the organization's client sends" do
        contents = [ { role: "user", parts: [ { text: "città" }, { inline_data: { mime_type: "image/png", data: "AAAA" } } ] },
                     { role: "model", parts: [ { functionCall: { id: "c1", name: "search", args: { q: "disk" } } } ] },
                     { role: "user", parts: [ { functionResponse: { id: "c1", response: { found: 2 } } } ] } ]
        body = { model: "vlm-fast", messages: Ai::Llm::Messages.build(system: "s", contents:), max_tokens: 50,
                 tools: [ tool ], tool_choice: "auto" }

        expect(described_class.chat(body, default_output: 0)).to be >= QwenChatTemplate.most_tokens(body, default_output: 0)
      end
    end

    it "refuses an answer limit that is not a whole number above zero: it would shrink the reservation" do
      [ -1_000_000, 0, 1.5, "100", "" ].each do |limit|
        %w[max_tokens max_completion_tokens].each do |name|
          expect { described_class.chat(payload.merge(name => limit), default_output: 100) }
            .to raise_error(described_class::Unestimable, /above zero/)
        end
      end
      expect { described_class.chat(payload.merge("max_tokens" => 10, "max_completion_tokens" => -50), default_output: 1) }
        .to raise_error(described_class::Unestimable, /above zero/)
    end

    it "refuses video, audio and unknown parts, even far from any cap" do
      [ { "type" => "video_url", "video_url" => { "url" => "https://x.test/v.mp4" } },
        { "type" => "image_url", "image_url" => "https://x.test/image.png" },
        { "type" => "input_audio", "input_audio" => { "data" => "AAAA", "format" => "wav" } },
        { "type" => "image_url", "image_url" => { "url" => "data:video/mp4;base64,AAAA" } },
        "loose text" ].each do |part|
        expect { described_class.chat(payload.merge("messages" => [ { "role" => "user", "content" => [ part ] } ]), default_output: 1) }
          .to raise_error(described_class::Unestimable, /cannot be measured/)
      end
    end
  end

  it "refuses requests whose shape cannot be measured" do
    refused = raise_error(described_class::Unestimable)
    [ "text", [ "text" ], [ { "content" => 1 } ], [ { "content" => [ "text" ] } ],
      [ { "content" => [ { "type" => "image_url", "image_url" => "https://img.test/a.png" } ] } ] ].each do |messages|
      expect { described_class.chat({ "messages" => messages }, default_output: 1) }.to refused
    end
    expect { described_class.embeddings({ "input" => [ [ "text" ] ] }) }.to refused
    expect { described_class.embeddings({ "input" => [ 1.5 ] }) }.to refused
    expect { described_class.rerank({ "documents" => "text" }) }.to refused
    expect { described_class.audio(nil) }.to refused
  end

  it "counts embeddings by input, token ids as they are" do
    expect(described_class.embeddings({ "input" => "abc" })).to eq(per_message + 3)
    expect(described_class.embeddings({ "input" => %w[ab cd] })).to eq((per_message + 2) * 2)
    expect(described_class.embeddings({ "input" => [ 1, 2, 3 ] })).to eq(per_message + 3)
    expect { described_class.embeddings({ "input" => [ { "x" => 1 } ] }) }.to raise_error(described_class::Unestimable)
  end

  it "counts rerank as the query beside every document" do
    expect(described_class.rerank({ "query" => "q", "documents" => %w[ab cde] })).to eq((per_message + 1 + 2) + (per_message + 1 + 3))
    expect { described_class.rerank({ "query" => "q" }) }.to raise_error(described_class::Unestimable)
  end

  describe ".audio" do
    let(:rate) { Ai::Llm::Constants::AUDIO_TOKENS_PER_SECOND }

    it "counts the seconds of a WAV, rounded up, and leaves the file rewound" do
      io = StringIO.new(wav_bytes(samples: 16_000 * 2 + 1))

      expect(described_class.audio(io)).to eq(3 * rate)
      expect(io.pos).to eq(0)
    end

    it "counts at least one second" do
      expect(described_class.audio(StringIO.new(wav_bytes(samples: 10)))).to eq(rate)
    end

    it "stays within the longest recording the assistant accepts" do
      seconds = Assistant::Constants::VOICE_MAX_SECONDS
      expect(described_class.audio(StringIO.new(wav_bytes(samples: 16_000 * seconds)))).to eq(seconds * rate)
    end

    it "refuses audio without a readable WAV header" do
      [ "test-audio", "RIFF....WAVEfmt ", wav_bytes.sub("data", "junk") ].each do |bytes|
        expect { described_class.audio(StringIO.new(bytes)) }.to raise_error(described_class::Unestimable, /WAV/)
      end
    end

    # format, channels, sample rate, byte rate, block align, bits per sample
    def wav_with(fields, samples: 16_000 * 10, extra_fmt: "")
      data = "\0".b * (samples * 2)
      fmt = fields.pack("vvVVvv") + extra_fmt
      [ "RIFF", 4 + 8 + fmt.bytesize + 8 + data.bytesize, "WAVE", "fmt ", fmt.bytesize ].pack("A4VA4A4V") + fmt +
        [ "data", data.bytesize ].pack("A4V") + data
    end

    it "measures by sample rate, channels and sample size, as a decoder plays them" do
      stereo = wav_with([ 1, 2, 44_100, 176_400, 4, 16 ], samples: 44_100 * 2 * 3)

      expect(described_class.audio(StringIO.new(stereo))).to eq(3 * rate)
    end

    it "refuses a byte rate that disagrees with the other fields, so a forged one cannot shrink the reservation" do
      forged = wav_with([ 1, 1, 16_000, 32_000 * 1_000, 2, 16 ])

      expect { described_class.audio(StringIO.new(forged)) }.to raise_error(described_class::Unestimable, /WAV/)
    end

    # In order: block align of two channels on a mono file, no channels, a sample size no decoder
    # reads, a sample rate beyond any recorder, ADPCM (compressed: its length is not in the header),
    # an extensible header without its sub-format.
    it "refuses incoherent or unmeasurable headers" do
      [ [ 1, 1, 16_000, 32_000, 4, 16 ],
        [ 1, 0, 16_000, 0, 0, 16 ],
        [ 1, 1, 16_000, 24_000, 2, 12 ],
        [ 1, 1, 10_000_000, 20_000_000, 2, 16 ],
        [ 2, 1, 16_000, 32_000, 2, 16 ],
        [ 0xFFFE, 1, 16_000, 32_000, 2, 16 ] ].each do |fields|
        expect { described_class.audio(StringIO.new(wav_with(fields))) }.to raise_error(described_class::Unestimable, /WAV/)
      end
    end

    it "reads the sub-format of an extensible header" do
      pcm = [ 22, 16, 4, 1 ].pack("vvVv") + ("\0".b * 14)

      expect(described_class.audio(StringIO.new(wav_with([ 0xFFFE, 1, 16_000, 32_000, 2, 16 ], extra_fmt: pcm))))
        .to eq(10 * rate)
    end

    it "refuses a second fmt chunk, which would let two readers disagree on the rate" do
      bytes = wav_bytes
      fmt = bytes.byteslice(12, 24)
      doubled = bytes.byteslice(0, 36) + fmt + bytes.byteslice(36..)

      expect { described_class.audio(StringIO.new(doubled)) }.to raise_error(described_class::Unestimable, /WAV/)
    end
  end

  it "reads the usage the model reported, seconds of audio included" do
    expect(described_class.reported({ "prompt_tokens" => 3, "completion_tokens" => 2 })).to eq(tokens_input: 3, tokens_output: 2)
    expect(described_class.reported({ "type" => "duration", "seconds" => 2.2 }))
      .to eq(tokens_input: 3 * Ai::Llm::Constants::AUDIO_TOKENS_PER_SECOND, tokens_output: 0)
    expect(described_class.reported({})).to be_nil
    expect(described_class.reported(nil)).to be_nil
  end
end
