# frozen_string_literal: true

# Installation-wide guard, including mounted engines, token APIs and anonymous requests.
class PublicDemoGuard
  READ_ONLY_PAGE = <<~HTML.freeze
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Read-only demo — CloseYourIt</title></head>
    <body><main><h1>The demo is read-only</h1>
    <p>You can explore the examples, but changes are disabled.</p>
    <p><a href="/member">Continue exploring</a></p></main></body></html>
  HTML

  def initialize(app)
    @app = app
  end

  def call(env)
    return @app.call(env) unless ENV["CLOSEYOURIT_PUBLIC_DEMO"] == "true"

    method = env["REQUEST_METHOD"]
    path = env["PATH_INFO"]
    login = method == "POST" && path == "/login"
    logout = method == "DELETE" && path == "/logout"
    read = %w[GET HEAD].include?(method) && !path.include?("callback") && !%w[/cable /account/2fa/setup].include?(path)
    return @app.call(env) if login || logout || read

    html = env["HTTP_ACCEPT"].to_s.include?("text/html")
    body = html ? READ_ONLY_PAGE : "The demo is read-only"
    type = html ? "text/html" : "text/plain"
    [ 403, { "content-type" => "#{type}; charset=utf-8", "cache-control" => "no-store" }, [ body ] ]
  end
end
