# frozen_string_literal: true

require "spec_helper"
require_relative "../../lib/public_demo_guard"

RSpec.describe PublicDemoGuard do
  let(:app) { ->(_env) { [ 200, {}, [ "ok" ] ] } }
  let(:guard) { described_class.new(app) }

  around do |example|
    previous = ENV["CLOSEYOURIT_PUBLIC_DEMO"]
    ENV["CLOSEYOURIT_PUBLIC_DEMO"] = "true"
    example.run
  ensure
    previous.nil? ? ENV.delete("CLOSEYOURIT_PUBLIC_DEMO") : ENV.store("CLOSEYOURIT_PUBLIC_DEMO", previous)
  end

  def status(method, path)
    guard.call("REQUEST_METHOD" => method, "PATH_INFO" => path).first
  end

  it "allows browsing, sign-in and sign-out" do
    expect(status("GET", "/member/tickets")).to eq(200)
    expect(status("HEAD", "/version")).to eq(200)
    expect(status("POST", "/login")).to eq(200)
    expect(status("DELETE", "/logout")).to eq(200)
  end

  it "refuses anonymous writes, token APIs, sockets and OAuth callbacks" do
    %w[POST PUT PATCH DELETE].each do |method|
      %w[/api/v1/events /cli/v1/tickets /passwords /rails/active_storage/direct_uploads].each do |path|
        expect(status(method, path)).to eq(403)
      end
    end
    expect(status("GET", "/cable")).to eq(403)
    expect(status("GET", "/github/callback")).to eq(403)
    expect(status("POST", "/login/2fa")).to eq(403)
  end

  it "does not affect normal installations" do
    ENV["CLOSEYOURIT_PUBLIC_DEMO"] = "false"
    expect(status("POST", "/api/v1/events")).to eq(200)
  end

  it "explains browser refusals without trusting a supplied return URL" do
    code, headers, body = guard.call("REQUEST_METHOD" => "PATCH", "PATH_INFO" => "/member/tickets/1",
                                    "HTTP_ACCEPT" => "text/html", "HTTP_REFERER" => "https://untrusted.example")
    expect(code).to eq(403)
    expect(headers["content-type"]).to eq("text/html; charset=utf-8")
    expect(headers["cache-control"]).to eq("no-store")
    expect(body.join).to include("The demo is read-only", 'href="/member"')
    expect(body.join).not_to include("untrusted.example")
  end
end
