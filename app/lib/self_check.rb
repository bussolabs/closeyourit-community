# frozen_string_literal: true

require "ipaddr"

# The site's own names reach the proxy through the internal IP from config, never the public one the
# server cannot call back (CYRA-1280). Uptime only, like DevelopmentLab: https on 443, a host in the
# exact list, an IP literal as target. Every other URL goes through NetworkGuard unchanged.
module SelfCheck
  def self.address(uri, hosts: Rails.configuration.x.self_check_hosts,
                   target: Rails.configuration.x.self_check_address)
    return unless target.is_a?(String) && ip_literal?(target)
    return unless uri.scheme == "https" && uri.port == 443 && uri.userinfo.nil?
    return unless Array(hosts).include?(uri.host)

    target
  end

  def self.ip_literal?(value)
    IPAddr.new(value)
    true
  rescue IPAddr::Error
    false
  end
end
