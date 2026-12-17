# frozen_string_literal: true

require "rails_helper"

RSpec.describe Valhalla::ProbeServices, type: :service do
  include_context "valhalla service health cache"

  # Clean ENV for every example: the probe reads the same variables as the domain clients, and the real
  # values (vault in CI/dev) must not leak into the snapshot nor pick the expected branch here.
  around do |example|
    keys = %w[AI_API_KEY EMBED_BASE_URL AI_BASE_URL CHAT_BASE_URL
              SLACK_BOT_TOKEN SLACK_SIGNING_SECRET SLACK_USER_TOKEN
              TELEGRAM_BOT_TOKEN GH_APP_ID GH_APP_PRIVATE_KEY
              AWS_SES_ACCESS_KEY_ID AWS_SES_SECRET_ACCESS_KEY]
    original = keys.index_with { |key| ENV[key] }
    keys.each { |key| ENV.delete(key) }
    example.run
    original.each { |key, value| ENV[key] = value }
  end

  def snapshot_for(key)
    Rails.cache.read(Valhalla::ProbeServices::CACHE_KEY).find { |entry| entry[:key] == key }
  end

  describe "servizio non configurato (ENV assenti)" do
    it "segna tutti i servizi come unconfigured senza fare alcuna richiesta HTTP" do
      described_class.call

      expect(WebMock).not_to have_requested(:get, /./)
      expect(WebMock).not_to have_requested(:post, /./)
      expect(%i[embedding telegram slack github email llm].map { |key| snapshot_for(key)[:status] })
        .to all(eq(:unconfigured))
    end
  end

  # CYRA-233: il mittente delle email stava su un dominio senza configurazione di spedizione e la cosa
  # non si vedeva da nessuna parte. Ora si vede qui, accanto agli altri servizi esterni.
  describe "email" do
    let(:ses) { Aws::SESV2::Client.new(stub_responses: true) }

    before do
      ENV["AWS_SES_ACCESS_KEY_ID"] = "AKIATESTKEY"
      ENV["AWS_SES_SECRET_ACCESS_KEY"] = "ses_test_secret"
      allow(Aws::SESV2::Client).to receive(:new).and_return(ses)
    end

    it "is up when the sender's domain is verified, without exposing the credentials in the snapshot" do
      ses.stub_responses(:get_email_identity, { verification_status: "SUCCESS", verified_for_sending_status: true })

      described_class.call

      entry = snapshot_for(:email)
      expect(entry[:status]).to eq(:up)
      expect(entry.values.join).not_to include("AKIATESTKEY", "ses_test_secret")
    end

    it "is down when the sender's domain is not an identity, with the reason spelled out" do
      ses.stub_responses(:get_email_identity, "NotFoundException")

      described_class.call

      entry = snapshot_for(:email)
      expect(entry[:status]).to eq(:down)
      expect(entry[:detail]).to eq("unknown_domain")
    end

    # Still down after CYRA-771: a provider that does not answer also covers revoked credentials, the ones
    # that send. The calm colour is kept for the explicit refusal.
    it "is down when the provider does not answer" do
      ses.stub_responses(:get_email_identity,
                         Seahorse::Client::NetworkingError.new(Timeout::Error.new("execution expired")))

      described_class.call

      expect(snapshot_for(:email)[:status]).to eq(:down)
      expect(snapshot_for(:email)[:detail]).to eq("error")
    end

    # The real failure of the ticket: the credentials send but cannot read the identity, and the health
    # card cried mail down while emails were leaving.
    it "is unverifiable when the credentials may not read identities, with the reason in the snapshot" do
      ses.stub_responses(:get_email_identity, "AccessDeniedException")

      described_class.call

      entry = snapshot_for(:email)
      expect(entry[:status]).to eq(:unverifiable)
      expect(entry[:detail]).to eq("restricted_key")
      expect(entry.values.join).not_to include("AKIATESTKEY", "ses_test_secret")
    end
  end

  describe "embedding" do
    before do
      ENV["AI_API_KEY"] = "test-key"
      ENV["EMBED_BASE_URL"] = "https://embed.test/v1"
    end

    let(:embed_url) { "https://embed.test/v1/embeddings" }
    let(:vector) { Array.new(Ai::Constants::EMBEDDING_DIMENSIONS, 0.1) }

    it "up quando un embedding vero con chiave e alias di produzione torna della dimensione giusta" do
      post = stub_request(:post, embed_url)
             .with(headers: { "Authorization" => "Bearer test-key" },
                   body: hash_including("model" => Ai::Constants::EMBEDDING_MODEL))
             .to_return(status: 200, body: { "data" => [ { "index" => 0, "embedding" => vector } ] }.to_json)

      described_class.call

      entry = snapshot_for(:embedding)
      expect(entry[:status]).to eq(:up)
      expect(entry.values.join).not_to include("test-key")
      expect(post).to have_been_requested
    end

    it "down quando l'upstream risponde errore (chiave revocata, alias rinominato)" do
      stub_request(:post, embed_url).to_return(status: 401, body: "{}")
      described_class.call
      expect(snapshot_for(:embedding)[:status]).to eq(:down)
    end

    it "down quando il vettore non ha la dimensione della colonna: modello sbagliato dietro l'alias" do
      stub_request(:post, embed_url)
        .to_return(status: 200, body: { "data" => [ { "index" => 0, "embedding" => [ 0.1, 0.2 ] } ] }.to_json)
      described_class.call
      expect(snapshot_for(:embedding)[:status]).to eq(:down)
    end

    it "down su timeout, con detail diagnostico (mai un ENV)" do
      stub_request(:post, embed_url).to_timeout
      described_class.call
      entry = snapshot_for(:embedding)
      expect(entry[:status]).to eq(:down)
      expect(entry[:detail]).to be_present
    end
  end

  # CYRA-765 — l'AI generativa la offre il sistema: torna una chiave sola da sondare, e la sonda è
  # una generazione VERA. Un `/models` verde lascerebbe la card «Attivo» con vLLM giù dietro LiteLLM.
  describe "llm" do
    let(:llm_url) { "https://llm.test/v1/chat/completions" }

    before do
      ENV["AI_API_KEY"] = "test-ai-key"
      ENV["AI_BASE_URL"] = "https://llm.test/v1"
    end

    it "up quando il modello risponde con del testo" do
      stub_request(:post, llm_url)
        .to_return(status: 200, body: { "choices" => [ { "message" => { "content" => "pong" } } ] }.to_json)

      described_class.call

      expect(snapshot_for(:llm)[:status]).to eq(:up)
    end

    it "chiede il modello di produzione con un tetto di token minimo, e la chiave non finisce nello snapshot" do
      stub_request(:post, llm_url)
        .to_return(status: 200, body: { "choices" => [ { "message" => { "content" => "pong" } } ] }.to_json)

      described_class.call

      expect(WebMock).to have_requested(:post, llm_url)
        .with(headers: { "Authorization" => "Bearer test-ai-key" },
              body: hash_including("model" => Ai::Llm::Constants::MODEL, "max_tokens" => 8))
      expect(snapshot_for(:llm).values.join).not_to include("test-ai-key")
    end

    it "down quando il server risponde 503" do
      stub_request(:post, llm_url).to_return(status: 503, body: "")

      described_class.call

      expect(snapshot_for(:llm)[:status]).to eq(:down)
    end

    # Il caso vero del passaggio al server di casa: 200 e nessun testo (modello che spende il budget
    # a ragionare, o filtro). Verde qui vorrebbe dire card «Attivo» con l'assistente muto.
    it "down quando risponde 200 ma senza testo" do
      stub_request(:post, llm_url)
        .to_return(status: 200, body: { "choices" => [ { "message" => { "content" => "" } } ] }.to_json)

      described_class.call

      expect(snapshot_for(:llm)[:status]).to eq(:down)
    end

    it "down su timeout, con detail diagnostico (mai un ENV)" do
      stub_request(:post, llm_url).to_timeout

      described_class.call

      entry = snapshot_for(:llm)
      expect(entry[:status]).to eq(:down)
      expect(entry[:detail]).to be_present
      expect(entry[:detail]).not_to include("test-ai-key")
    end

    it "senza chiave non chiama nessuno: non configurato" do
      ENV.delete("AI_API_KEY")

      described_class.call

      expect(WebMock).not_to have_requested(:post, llm_url)
      expect(snapshot_for(:llm)[:status]).to eq(:unconfigured)
    end
  end

  describe "telegram" do
    before { ENV["TELEGRAM_BOT_TOKEN"] = "test-token" }

    it "up quando getMe risponde ok:true" do
      stub_request(:get, "https://api.telegram.org/bottest-token/getMe")
        .to_return(status: 200, body: { ok: true }.to_json)
      described_class.call
      expect(snapshot_for(:telegram)[:status]).to eq(:up)
    end

    it "down quando getMe risponde ok:false" do
      stub_request(:get, "https://api.telegram.org/bottest-token/getMe")
        .to_return(status: 200, body: { ok: false }.to_json)
      described_class.call
      expect(snapshot_for(:telegram)[:status]).to eq(:down)
    end
  end

  describe "github" do
    before do
      ENV["GH_APP_ID"] = "123"
      ENV["GH_APP_PRIVATE_KEY"] = "fake-key"
    end

    it "up quando /meta risponde 200 (nessun JWT/installation coinvolto)" do
      stub_request(:get, "https://api.github.com/meta").to_return(status: 200, body: "{}")
      described_class.call
      expect(snapshot_for(:github)[:status]).to eq(:up)
    end

    it "down quando /meta non risponde 200" do
      stub_request(:get, "https://api.github.com/meta").to_return(status: 500)
      described_class.call
      expect(snapshot_for(:github)[:status]).to eq(:down)
    end
  end


  it "scrive uno snapshot con checked_at per ciascun servizio" do
    described_class.call
    snapshot = Rails.cache.read(Valhalla::ProbeServices::CACHE_KEY)
    expect(snapshot.map { |entry| entry[:checked_at] }).to all(be_a(ActiveSupport::TimeWithZone).or(be_a(Time)))
  end

  # CYRA-764 — la sonda del revisore chiede un token vero al modello, con chiave e alias di
  # produzione: `/models` direbbe solo che l'alias esiste.
  describe "revisore knowledge (chat)" do
    let(:url) { "https://ai.test/v1/chat/completions" }

    before do
      ENV["AI_API_KEY"] = "chat-key"
      ENV["CHAT_BASE_URL"] = "https://ai.test/v1"
    end

    it "up quando il modello risponde con una scelta, senza esporre la chiave nello snapshot" do
      post = stub_request(:post, url)
             .with(headers: { "Authorization" => "Bearer chat-key" }) { |req|
               body = JSON.parse(req.body)
               body["model"] == Ai::Llm::Constants::MODEL && body["stream"] == false && body["max_tokens"] == 1 &&
                 body.dig("chat_template_kwargs", "enable_thinking") == false
             }
             .to_return(status: 200, body: { choices: [ { message: { content: "ok" } } ] }.to_json)

      described_class.call

      expect(snapshot_for(:chat)[:status]).to eq(:up)
      expect(post).to have_been_requested
      expect(snapshot_for(:chat).to_s).not_to include("chat-key")
    end

    it "down quando il proxy rifiuta (chiave revocata, alias rinominato)" do
      stub_request(:post, url).to_return(status: 400, body: { error: { message: "Invalid model name" } }.to_json)
      described_class.call
      expect(snapshot_for(:chat)[:status]).to eq(:down)
    end

    it "down su timeout, con detail diagnostico" do
      stub_request(:post, url).to_timeout
      described_class.call
      expect(snapshot_for(:chat)[:status]).to eq(:down)
      expect(snapshot_for(:chat)[:detail]).to be_present
    end
  end

  # CYRA-914 P10: the country lookup degrades in silence when the file is missing, so its state shows here.
  describe "geo database" do
    let(:dir) { Dir.mktmpdir }
    let(:path) { File.join(dir, "GeoLite2-Country.mmdb") }

    before { stub_const("Analytics::Constants::GEOIP_DB_PATH", path) }
    after { FileUtils.remove_entry(dir) }

    it "is unconfigured without a license key and without a file" do
      described_class.call

      expect(snapshot_for(:geoip)[:status]).to eq(:unconfigured)
    end

    it "is up with a recent file" do
      File.binwrite(path, "mmdb")
      described_class.call

      expect(snapshot_for(:geoip)[:status]).to eq(:up)
    end

    it "is down with a file older than two weeks" do
      File.binwrite(path, "mmdb")
      FileUtils.touch(path, mtime: 15.days.ago.to_time)
      described_class.call

      expect(snapshot_for(:geoip)).to include(status: :down, detail: "stale")
    end
  end

  describe "Slack" do
    let(:endpoint) { "https://slack.com/api/auth.test" }
    let(:bot) { SecureRandom.hex }

    before { Settings::Global.instance.update!(slack_bot_token: bot, slack_signing_secret: SecureRandom.hex) }

    it "checks the bot without posting messages or caching credentials" do
      stub_request(:post, endpoint).with(headers: { "Authorization" => "Bearer #{bot}" })
        .to_return(status: 200, body: { ok: true }.to_json)
      described_class.call
      expect(snapshot_for(:slack)[:status]).to eq(:up)
      expect(snapshot_for(:slack).to_s).not_to include(bot)
    end

    it "recognizes a revoked optional user token even on HTTP 200" do
      user = SecureRandom.hex
      Settings::Global.instance.update!(slack_user_token: user)
      stub_request(:post, endpoint).with(headers: { "Authorization" => "Bearer #{bot}" })
        .to_return(status: 200, body: { ok: true }.to_json)
      stub_request(:post, endpoint).with(headers: { "Authorization" => "Bearer #{user}" })
        .to_return(status: 200, body: { ok: false }.to_json)
      described_class.call
      expect(snapshot_for(:slack)[:status]).to eq(:down)
      expect(snapshot_for(:slack).to_s).not_to include(user)
    end

    it "does not call Slack with an incomplete configuration" do
      Settings::Global.instance.update!(slack_signing_secret: nil)
      described_class.call
      expect(snapshot_for(:slack)[:status]).to eq(:unconfigured)
      expect(WebMock).not_to have_requested(:post, endpoint)
    end
  end
end
