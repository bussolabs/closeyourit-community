# frozen_string_literal: true

require "rails_helper"

# CYRA-1201: il nome del programma arriva da una richiesta anonima, si mostra a chi approva e diventa
# il nome del token. Ha un tetto, e un nome oltre il tetto è un rifiuto chiaro, non un 500.
RSpec.describe "Cli::Device — nome del programma", type: :request do
  let(:max) { Accounts::Constants::DEVICE_CLIENT_NAME_MAX_LENGTH }

  it "un nome di 101 caratteri → 422 con il tetto, e nessuna concessione salvata" do
    expect do
      post "/cli/device/authorize", params: { client_name: "a" * (max + 1) }
    end.not_to change(Accounts::DeviceGrant, :count)

    expect(response).to have_http_status(:unprocessable_content)
    error = response.parsed_body["error"]
    expect(error["code"]).to eq("R422-CLIAUTH-003")
    expect(error["message"]).to include("al massimo #{max} caratteri")
    expect(error["details"]).to eq("field" => "client_name", "max_length" => max)
  end

  it "un nome di esattamente 100 caratteri è accettato" do
    post "/cli/device/authorize", params: { client_name: "a" * max }

    expect(response).to have_http_status(:created)
    expect(Accounts::DeviceGrant.last.client_name.length).to eq(max)
  end

  it "gli spazi ai bordi non contano nel nome" do
    post "/cli/device/authorize", params: { client_name: "  closeyourit-cli/1.0  " }

    expect(response).to have_http_status(:created)
    expect(Accounts::DeviceGrant.last.client_name).to eq("closeyourit-cli/1.0")
  end

  it "un nome che non è una stringa vale «nessun nome»" do
    post "/cli/device/authorize", params: { client_name: [ "a" * (max + 1) ] }

    expect(response).to have_http_status(:created)
    expect(Accounts::DeviceGrant.last.client_name).to be_nil
  end
end
