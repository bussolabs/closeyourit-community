# frozen_string_literal: true

module Intake
  class Oauth
    PLAUD = "https://mcp.plaud.ai"
    SCOPES = { "gmail" => "gmail.readonly", "calendar" => "calendar.events.readonly" }.freeze

    def initialize(provider)
      raise ArgumentError unless PersonalActionSource::PROVIDERS.include?(provider)

      @provider = provider
    end

    def start(callback, membership)
      verifier = SecureRandom.urlsafe_base64(48)
      flow = { "state" => SecureRandom.urlsafe_base64(32), "verifier" => verifier,
               "membership" => membership.id, "provider" => @provider, "callback" => callback,
               "client" => client_id(callback), "expires" => 10.minutes.from_now.to_i }
      query = { client_id: flow.fetch("client"), redirect_uri: callback, response_type: "code",
                state: flow.fetch("state"), code_challenge_method: "S256",
                code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false) }
      if plaud?
        endpoint = "#{PLAUD}/authorize"
        query[:resource] = "#{PLAUD}/mcp"
      else
        endpoint = "https://accounts.google.com/o/oauth2/v2/auth"
        query.merge!(scope: "https://www.googleapis.com/auth/#{SCOPES.fetch(@provider)}", access_type: "offline", prompt: "consent")
      end
      [ flow, "#{endpoint}?#{URI.encode_www_form(query)}" ]
    end

    def finish(flow, code)
      exchange(flow.fetch("client"), grant_type: "authorization_code", code:, code_verifier: flow.fetch("verifier"),
                                     redirect_uri: flow.fetch("callback"))
    end

    def access(source)
      data = source.credentials
      if data.fetch("expires") <= 1.minute.from_now.to_i
        data.merge!(exchange(data.fetch("client"), grant_type: "refresh_token", refresh_token: data.fetch("refresh_token")))
        original = source.authorization
        source.with_lock do
          raise Transport::Error unless source.authorization == original

          source.update!(authorization: data.to_json)
        end
      end
      data.fetch("access_token")
    end

    private

    def plaud? = @provider == "plaud"

    def client_id(callback)
      if plaud?
        return Transport.request("#{PLAUD}/register", json: { client_name: "CloseYourIt", redirect_uris: [ callback ],
          token_endpoint_auth_method: "none", grant_types: %w[authorization_code refresh_token], response_types: %w[code] }).fetch("client_id")
      end

      id = Settings::Integrations.value(:google_intake_client_id)
      raise Transport::Error if id.blank? || Settings::Integrations.value(:google_intake_client_secret).blank?

      id
    end

    def exchange(client, form)
      form[:client_id] = client
      if plaud?
        form[:resource] = "#{PLAUD}/mcp"
      else
        form[:client_secret] = Settings::Integrations.value(:google_intake_client_secret)
      end
      data = Transport.request(plaud? ? "#{PLAUD}/token" : "https://oauth2.googleapis.com/token", form:)
      { "client" => client, "access_token" => data.fetch("access_token"), "refresh_token" => data["refresh_token"],
        "expires" => Time.current.to_i + data.fetch("expires_in", 3600).to_i }.compact
    end
  end
end
