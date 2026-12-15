# frozen_string_literal: true

require "rails_helper"

# Token counting for the monthly cap (CYRA-914): a counting fault must never cost an answer the
# provider already gave, and a reused client must not count one answer twice.
RSpec.describe Ai::Llm::Client, "token usage" do
  subject(:client) { described_class.new(api_key: "test-key", base_url: "https://llm.test/v1", model: "test-model") }

  let(:organization) { create(:organization) }
  let(:url) { "https://llm.test/v1/chat/completions" }

  def sse(*events) = events.map { |event| "data: #{event.to_json}\n\n" }.join + "data: [DONE]\n\n"

  def chunk(text, usage: nil)
    payload = { "id" => "c1", "choices" => [ { "delta" => { "content" => text }, "finish_reason" => "stop" } ] }
    usage ? payload.merge("usage" => usage) : payload
  end

  def ask = client.generate_content(system: "s", contents: [ { role: "user", parts: [ { text: "hi" } ] } ])

  before { Current.organization = organization }
  after { Current.organization = nil }

  # The second answer brings no usage: it counts its own estimate (CYRA-1125), never the first one's usage again.
  it "counts an answer once, even when the next answer on the same client brings no usage" do
    stub_request(:post, url).to_return(
      { status: 200, body: sse(chunk("a", usage: { "prompt_tokens" => 10, "completion_tokens" => 5 })) },
      { status: 200, body: sse(chunk("b")) }
    )
    estimates = []
    allow(Ai::TokenBudget).to receive(:reserve!).and_wrap_original do |original, organization_id, tokens|
      estimates << tokens
      original.call(organization_id, tokens)
    end

    2.times { ask }

    expect(Ai::TokenBudget.spent(organization.id)).to eq(15 + estimates.last)
  end

  it "keeps the answer when the count cannot be saved" do
    stub_request(:post, url).to_return(status: 200,
                                       body: sse(chunk("kept", usage: { "prompt_tokens" => 1, "completion_tokens" => 1 })))
    allow(Ai::UsageMonth).to receive(:upsert).and_raise(ActiveRecord::ConnectionNotEstablished)

    expect(ask).to eq("kept")
  end

  # CYRA-1125: with a cap, the most a call can cost is reserved before it leaves, then swapped for
  # the real usage or freed; voice counts like text.
  describe "reservations under the monthly cap" do
    let(:transcriptions) { "https://llm.test/v1/audio/transcriptions" }
    let(:second) { Ai::Llm::Constants::AUDIO_TOKENS_PER_SECOND }
    let(:answer) { { status: 200, body: sse(chunk("ok", usage: { "prompt_tokens" => 7, "completion_tokens" => 5 })) } }

    def cap!(tokens)
      Settings::Global.instance.update!(ai_org_monthly_token_cap: tokens)
      Ai::Configuration.reset!
    end

    def listen(seconds: 1) = client.transcribe(audio: StringIO.new(wav_bytes(samples: 16_000 * seconds)), filename: "voice.wav")

    # Every call either reaches the model server or is refused before the first one is answered, so
    # the burst really runs together; each thread brings its own client, as each job does.
    def burst(count, stub_url, response)
      arrived = Concurrent::CountDownLatch.new(count)
      go = Concurrent::Event.new
      stub_request(:post, stub_url).to_return do |_request|
        arrived.count_down
        go.wait(10)
        response
      end
      threads = Array.new(count) do
        Thread.new do
          Current.organization = organization
          yield described_class.new(api_key: "test-key", base_url: "https://llm.test/v1", model: "test-model")
          :passed
        rescue Ai::Llm::Client::Error => e
          arrived.count_down
          e.code
        end
      end
      arrived.wait(10)
      go.set
      threads.map(&:value)
    end

    after { Ai::Configuration.reset! }

    it "holds the estimate while the model writes, then keeps only the real usage" do
      cap!(1_000_000)
      reserved_meanwhile = nil
      stub_request(:post, url).to_return do |_request|
        reserved_meanwhile = Ai::TokenBudget.reserved(organization.id)
        answer
      end

      ask

      expect(reserved_meanwhile).to be >= Ai::Llm::Constants::STRUCTURED_MAX_OUTPUT_TOKENS
      expect([ Ai::TokenBudget.spent(organization.id), Ai::TokenBudget.reserved(organization.id) ]).to eq([ 12, 0 ])
    end

    it "counts an image at the model server's pixel ceiling before it leaves" do
      cap!(Ai::Llm::Constants.image_tokens)
      request = stub_request(:post, url)
      image = { inline_data: { mime_type: "image/png", data: "AAAA" } }

      expect { client.generate_content(system: "s", contents: [ { role: "user", parts: [ { text: "hi" }, image ] } ]) }
        .to raise_error(described_class::Error) { |error| expect(error.code).to eq(Ai::TokenBudget::EXHAUSTED_CODE) }
      expect(request).not_to have_been_requested
    end

    # A stream may outlive the six minutes after which a silent reservation counts as a dead call's.
    it "beats its reservation while the pieces of a stream arrive" do
      cap!(1_000_000)
      stub_request(:post, url).to_return(status: 200, body: sse(chunk("a"), chunk("b"), chunk("c", usage: { "prompt_tokens" => 7, "completion_tokens" => 5 })))
      beats = 0
      allow_any_instance_of(Ai::TokenBudget::Reservation).to receive(:beat).and_wrap_original do |original, *args|
        beats += 1
        original.call(*args)
      end

      client.stream_chat(system: "s", contents: []) { |_delta| nil }

      expect(beats).to be_positive
      expect([ Ai::TokenBudget.spent(organization.id), Ai::TokenReservation.count ]).to eq([ 12, 0 ])
    end

    it "frees the reservation at once when the model server does not answer" do
      cap!(1_000_000)
      stub_request(:post, url).to_raise(Errno::ECONNREFUSED)

      expect { ask }.to raise_error(described_class::Error)
      expect([ Ai::TokenBudget.spent(organization.id), Ai::TokenBudget.reserved(organization.id) ]).to eq([ 0, 0 ])
    end

    it "counts the whole reservation when a stream is cut after the model started answering" do
      cap!(1_000_000)
      reserved_meanwhile = nil
      stub_request(:post, url).to_return do |_request|
        reserved_meanwhile = Ai::TokenBudget.reserved(organization.id)
        { status: 200, body: sse(chunk("first words")) }
      end

      expect { client.stream_chat(system: "s", contents: []) { |_delta| raise Net::ReadTimeout } }
        .to raise_error(described_class::Error)
      expect([ Ai::TokenBudget.spent(organization.id), Ai::TokenBudget.reserved(organization.id) ])
        .to eq([ reserved_meanwhile, 0 ])
    end

    it "counts the whole reservation for a complete answer that reports no usage" do
      cap!(1_000_000)
      reserved_meanwhile = nil
      stub_request(:post, url).to_return do |_request|
        reserved_meanwhile = Ai::TokenBudget.reserved(organization.id)
        { status: 200, body: { choices: [ { message: { content: "ok" }, finish_reason: "stop" } ] }.to_json }
      end

      client.generate_with_tools(system: "s", contents: [], tools: [])

      expect(reserved_meanwhile).to be_positive
      expect([ Ai::TokenBudget.spent(organization.id), Ai::TokenBudget.reserved(organization.id) ])
        .to eq([ reserved_meanwhile, 0 ])
    end

    it "counts the estimate of an interrupted answer also without a cap" do
      estimates = []
      allow(Ai::TokenBudget).to receive(:reserve!).and_wrap_original do |original, organization_id, tokens|
        estimates << tokens
        original.call(organization_id, tokens)
      end
      stub_request(:post, url).to_return(status: 200, body: sse(chunk("first words")))

      expect { client.stream_chat(system: "s", contents: []) { |_delta| raise Net::ReadTimeout } }
        .to raise_error(described_class::Error)
      expect(Ai::TokenBudget.spent(organization.id)).to eq(estimates.sole)
    end

    it "frees the reservation of a call with tools that the model server refuses" do
      cap!(1_000_000)
      stub_request(:post, url).to_return(status: 503, body: "{}")

      expect { client.generate_with_tools(system: "s", contents: [], tools: []) }.to raise_error(described_class::Error)
      expect(Ai::TokenBudget.reserved(organization.id)).to eq(0)
    end

    it "lets only the calls that fit through 60 at once, and the month stays within the cap" do
      cap!(1_000_000)
      estimate = nil
      stub_request(:post, url).to_return do |_request|
        estimate = Ai::TokenBudget.reserved(organization.id)
        answer
      end
      ask
      cap!(12 + (10 * estimate) + (estimate / 2))

      outcomes = burst(60, url, answer) { |each_client| each_client.generate_content(system: "s", contents: [ { role: "user", parts: [ { text: "hi" } ] } ]) }

      expect(outcomes.count(:passed)).to eq(10)
      expect(outcomes.count(Ai::TokenBudget::EXHAUSTED_CODE)).to eq(50)
      expect(Ai::TokenBudget.spent(organization.id)).to eq(12 * 11)
      expect(Ai::TokenBudget.reserved(organization.id)).to eq(0)
    end

    it "lets only the dictations that fit through 10 at once, refused with the cap code" do
      cap!((4 * second) + (second / 2))
      reply = { status: 200, body: { text: "ciao" }.to_json }

      outcomes = burst(10, transcriptions, reply) { |each_client| each_client.transcribe(audio: StringIO.new(wav_bytes(samples: 16_000)), filename: "voice.wav") }

      expect(outcomes.count(:passed)).to eq(4)
      expect(outcomes.count(Ai::TokenBudget::EXHAUSTED_CODE)).to eq(6)
      expect(Ai::TokenBudget.spent(organization.id)).to eq(4 * second)
    end

    it "does not send a recording longer than what is left this month" do
      cap!(2 * second)
      request = stub_request(:post, transcriptions)

      expect { listen(seconds: 3) }
        .to raise_error(described_class::Error) { |error| expect(error.code).to eq(Ai::TokenBudget::EXHAUSTED_CODE) }
      expect(request).not_to have_been_requested
    end

    it "counts the seconds Whisper reports, and frees the reservation when it fails" do
      cap!(1_000_000)
      stub_request(:post, transcriptions).to_return(
        { status: 200, body: { text: "ciao", usage: { type: "duration", seconds: 1.4 } }.to_json },
        { status: 500, body: "{}" }
      )

      listen(seconds: 3)
      expect { listen(seconds: 3) }.to raise_error(described_class::Error)

      expect([ Ai::TokenBudget.spent(organization.id), Ai::TokenBudget.reserved(organization.id) ]).to eq([ 2 * second, 0 ])
    end

    it "refuses audio without a readable header before it leaves" do
      request = stub_request(:post, transcriptions)

      expect { client.transcribe(audio: StringIO.new("not a wav"), filename: "voice.wav") }
        .to raise_error(described_class::Error) { |error| expect(error.code).to eq(described_class::UNESTIMABLE_CODE) }
      expect(request).not_to have_been_requested
    end

    it "counts voice in the month of an organization without a cap, and refuses nothing" do
      stub_request(:post, transcriptions).to_return(status: 200, body: { text: "ciao" }.to_json)

      listen(seconds: 2)

      expect([ Ai::TokenBudget.spent(organization.id), Ai::TokenBudget.reserved(organization.id) ]).to eq([ 2 * second, 0 ])
    end
  end
end
