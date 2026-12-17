# frozen_string_literal: true

require "openssl"
require "base64"
require "json"

module PushNotifications
  # Signed tokens for Apple (ES256) and Google (RS256), CYRA-1137. Same shape as Github::AppJwt; the
  # keys come from Settings::Integrations, never from the database of a tenant.
  module Jwt
    module_function

    def sign(header:, claims:, private_key:)
      key = OpenSSL::PKey.read(pem(private_key))
      input = "#{encode(JSON.generate(header))}.#{encode(JSON.generate(claims))}"
      signature = key.sign(OpenSSL::Digest.new("SHA256"), input)
      signature = raw_ecdsa(signature) if key.is_a?(OpenSSL::PKey::EC)
      "#{input}.#{encode(signature)}"
    end

    # JWT wants the two ECDSA numbers side by side, OpenSSL gives them wrapped in DER.
    def raw_ecdsa(der)
      OpenSSL::ASN1.decode(der).value.map { |number| number.value.to_s(2).rjust(32, "\x00".b) }.join
    end

    # A key pasted in a one-line field loses its line breaks, and one from the environment may carry
    # them escaped (like GH_APP_PRIVATE_KEY): both are put back in PEM shape.
    def pem(text)
      text = text.to_s.gsub('\n', "\n").strip
      return text if text.include?("\n")

      label = text[/-----BEGIN ([A-Z ]+)-----/, 1] || "PRIVATE KEY"
      body = text.gsub(/-----(BEGIN|END) [A-Z ]+-----/, "").delete(" ")
      "-----BEGIN #{label}-----\n#{body.scan(/.{1,64}/).join("\n")}\n-----END #{label}-----\n"
    end

    def encode(bytes) = Base64.urlsafe_encode64(bytes, padding: false)
  end
end
