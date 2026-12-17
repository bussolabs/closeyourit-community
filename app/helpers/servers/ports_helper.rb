# frozen_string_literal: true

module Servers
  # CYAG-25 — the listening ports of a machine and the uptime monitor each exposed one can become.
  module PortsHelper
    WILDCARD_ADDRESSES = %w[0.0.0.0 ::].freeze
    WEB_SCHEMES = { 443 => "https", 80 => "http" }.freeze

    # Prefill for the new monitor form: a web check on 80/443, a port check otherwise. A wildcard
    # address says nothing about how the machine is reached, so the machine's network name is used.
    def server_port_monitor_params(host, port)
      address = WILDCARD_ADDRESSES.include?(port["a"]) ? host.hostname.presence || host.name : port["a"]
      scheme = WEB_SCHEMES[port["p"].to_i]
      return { check_type: "http", url: "#{scheme}://#{address}" } if scheme

      { check_type: "tcp", host: address, port: port["p"] }
    end

    def server_port_owner(port) = [ port["n"], port["c"] ].compact_blank.uniq.join(" · ").presence || "—"
  end
end
