# frozen_string_literal: true

require "rails_helper"

# CYRA-914 phase 2 — monthly token caps: platform cap from Valhalla (empty = none, as today), a
# variation may only lower it, an own provider pays for itself and answers to its own cap only.
RSpec.describe Ai::TokenBudget do
  let(:organization) { create(:organization) }

  after do
    Ai::Configuration.reset!
    Current.organization = nil
  end

  def cap_for(org)
    Ai::Configuration.reset!
    Ai::Configuration.for(org).monthly_token_cap
  end

  it "has no cap when nobody set one, so closeyour.it keeps working as today" do
    described_class.record(organization.id, 10_000_000)

    expect(cap_for(organization)).to be_nil
    expect(described_class.reserve!(organization.id, 50_000_000).tokens).to eq(0)
    expect(described_class.reserved(organization.id)).to eq(0)
  end

  it "stops the organization once the platform cap is spent" do
    Settings::Global.instance.update!(ai_org_monthly_token_cap: 100)
    described_class.record(organization.id, 100)

    expect { described_class.reserve!(organization.id, 1) }
      .to raise_error(Ai::Llm::Client::Error) { |error| expect(error.code).to eq(Ai::TokenBudget::EXHAUSTED_CODE) }
  end

  # CYRA-1125: the most a call can cost is reserved in one statement against the cap.
  describe "reservations" do
    before { Settings::Global.instance.update!(ai_org_monthly_token_cap: 10_000) }

    it "lets only the calls that fit through a burst of 60 near the cap" do
      described_class.record(organization.id, 9_000)

      outcomes = Array.new(60) do
        Thread.new do
          described_class.reserve!(organization.id, 100)
        rescue Ai::Llm::Client::Error => e
          e.code
        end
      end.map(&:value)

      expect(outcomes.count { |outcome| outcome.is_a?(described_class::Reservation) }).to eq(10)
      expect(outcomes.count(described_class::EXHAUSTED_CODE)).to eq(50)
      expect(described_class.spent(organization.id) + described_class.reserved(organization.id)).to eq(10_000)
    end

    def burst(tokens)
      Array.new(60) do
        Thread.new do
          described_class.reserve!(organization.id, tokens)
        rescue Ai::Llm::Client::Error => error
          raise unless error.code == described_class::EXHAUSTED_CODE
        end
      end.map(&:value).compact
    end

    # The margin is what the model counts beyond the reservations in flight: for what the client
    # sends it is zero, because the reservation covers the most the chat template can make it count.
    it "keeps a burst within the cap when every call is charged the most the model can count for it" do
      body = { model: "vlm-fast", messages: Ai::Llm::Messages.build(system: "s", contents: [ { role: "user", parts: [ { text: "città 東京" } ] } ]),
               max_tokens: 40 }
      reserve = Ai::TokenEstimate.chat(body, default_output: 0)
      described_class.record(organization.id, 10_000 - (10 * reserve) - (reserve / 2))

      reservations = burst(reserve)
      expect(reservations.size).to eq(10)
      reservations.each { |reservation| reservation.settle(QwenChatTemplate.most_tokens(body, default_output: 0)) }

      expect(described_class.spent(organization.id)).to be <= cap_for(organization)
      expect(described_class.reserved(organization.id)).to eq(0)
    end

    it "passes the cap only by what the model counted beyond the reservations in flight" do
      described_class.record(organization.id, 9_000)
      beyond = [ 0, 3, 0, 12, 0, 0, 1, 0, 0, 7 ]

      burst(100).zip(beyond).each { |reservation, extra| reservation.settle(100 + extra) }

      expect(described_class.spent(organization.id) - cap_for(organization)).to eq(beyond.sum)
      expect { described_class.reserve!(organization.id, 1) }.to raise_error(Ai::Llm::Client::Error)
    end

    it "refuses a negative reservation, so a burst cannot borrow room it creates" do
      described_class.record(organization.id, 9_000)

      outcomes = Array.new(60) do |index|
        Thread.new do
          described_class.reserve!(organization.id, index.even? ? -1_000_000 : 100)
        rescue ArgumentError
          :refused
        rescue Ai::Llm::Client::Error => e
          e.code
        end
      end.map(&:value)

      expect(outcomes.count(:refused)).to eq(30)
      expect(outcomes.count { |outcome| outcome.is_a?(described_class::Reservation) }).to eq(10)
      expect(described_class.reserved(organization.id)).to eq(1_000)
      expect(described_class.spent(organization.id) + described_class.reserved(organization.id)).to eq(10_000)
    end

    it "keeps the real usage apart, and swaps the reservation for it" do
      reservation = described_class.reserve!(organization.id, 500)
      expect([ described_class.spent(organization.id), described_class.reserved(organization.id) ]).to eq([ 0, 500 ])

      reservation.settle(120)

      expect([ described_class.spent(organization.id), described_class.reserved(organization.id) ]).to eq([ 120, 0 ])
    end

    it "frees the reservation of a failed call, and closes only once" do
      reservation = described_class.reserve!(organization.id, 500)

      reservation.release
      reservation.settle(80)

      expect([ described_class.spent(organization.id), described_class.reserved(organization.id) ]).to eq([ 0, 0 ])
    end

    it "closes on the month the call started in" do
      started = Time.zone.local(2026, 1, 31, 23, 59)
      reservation = travel_to(started) { described_class.reserve!(organization.id, 500) }

      travel_to(started + 2.minutes) do
        reservation.settle(70)
        expect(described_class.spent(organization.id)).to eq(0)
      end
      expect(Ai::UsageMonth.find_by(organization:, month: Date.new(2026, 1, 1))).to have_attributes(tokens: 70, tokens_reserved: 0)
    end

    it "leaves a trace without any text when the real usage passes the reservation" do
      allow(Rails.logger).to receive(:warn)

      described_class.reserve!(organization.id, 10).settle(25)

      expect(Rails.logger).to have_received(:warn)
        .with("[Ai::TokenBudget] usage above reservation organization=#{organization.id} reserved=10 used=25")
    end
  end

  it "counts each organization and each month apart" do
    Settings::Global.instance.update!(ai_org_monthly_token_cap: 100)
    other = create(:organization)
    travel_to(1.month.ago) { described_class.record(organization.id, 100) }
    described_class.record(other.id, 100)

    expect { described_class.reserve!(organization.id, 100) }.not_to raise_error
    expect(described_class.spent(organization.id)).to eq(0)
  end

  it "lets a variation lower the platform cap, never raise it" do
    Settings::Global.instance.update!(ai_org_monthly_token_cap: 1_000)
    organization.create_ai_setting!(mode: "variation", monthly_token_cap: 50)
    expect(cap_for(organization)).to eq(50)

    organization.ai_setting.update!(monthly_token_cap: 5_000)
    expect(cap_for(organization)).to eq(1_000)
  end

  it "applies only the organization's own cap to an own provider" do
    Settings::Global.instance.update!(ai_org_monthly_token_cap: 10)
    organization.create_ai_setting!(mode: "own", base_url: "https://llm.acme.test/v1", api_key: "sk", chat_model: "m")

    expect(cap_for(organization)).to be_nil
  end

  it "ignores work done outside an organization" do
    expect { described_class.record(nil, 100) }.not_to change(Ai::UsageMonth, :count)
    expect { described_class.reserve!(nil, 100).settle(100) }.not_to change(Ai::UsageMonth, :count)
  end

  describe "in the chat client" do
    let(:url) { "https://llm.test/v1/chat/completions" }
    let(:body) do
      payload = { "id" => "c1", "choices" => [ { "delta" => { "content" => "ok" }, "finish_reason" => "stop" } ],
                  "usage" => { "prompt_tokens" => 7, "completion_tokens" => 5 } }
      "data: #{payload.to_json}\n\ndata: [DONE]\n\n"
    end

    before { Current.organization = organization }

    it "adds the tokens of each answer to the organization's month" do
      stub_request(:post, url).to_return(status: 200, body:)

      Ai::Llm::Client.new.generate_content(system: "s", contents: [])

      expect(described_class.spent(organization.id)).to eq(12)
    end

    it "does not call the provider once the cap is spent" do
      Settings::Global.instance.update!(ai_org_monthly_token_cap: 10)
      described_class.record(organization.id, 10)
      request = stub_request(:post, url)

      expect { Ai::Llm::Client.new.generate_content(system: "s", contents: []) }
        .to raise_error(Ai::Llm::Client::Error)
      expect(request).not_to have_been_requested
    end
  end
end
