# frozen_string_literal: true

require "rails_helper"

RSpec.describe Uptime::CheckJob, type: :job do
  it "monitor attivo: pinga e registra un check" do
    monitor = create(:uptime_monitor, url: "https://up.test/health")
    allow(NetworkGuard).to receive(:resolve).and_return([ "93.184.216.34" ])
    stub_request(:get, "https://up.test/health").to_return(status: 200)
    expect { described_class.perform_now(monitor.id) }.to change(monitor.checks, :count).by(1)
    expect(monitor.reload).to be_status_up
  end

  # CYRA-1239: il ping verso un IPv6 non deve più far fallire il job senza scrivere il check.
  describe "ping verso un indirizzo IPv6" do
    let(:monitor) { create(:uptime_monitor, :ping, host: "ipv6.example.com") }

    before { allow(NetworkGuard).to receive(:resolve).and_return([ "2606:2800:220:1:248:1893:25c8:1946" ]) }

    it "host che risponde → check up registrato" do
      allow_any_instance_of(Uptime::Ping).to receive(:icmp_reachable?).and_return(true)
      expect { described_class.perform_now(monitor.id) }.to change(monitor.checks, :count).by(1)
      expect(monitor.reload).to be_status_up
    end

    it "primo minuto con il solo socket finto: apre ICMPv6 e registra l'esito" do
      socket = instance_double(Socket, connect: 0, send: 1, close: nil)
      expect(Socket).to receive(:new).with(Socket::AF_INET6, Socket::SOCK_DGRAM, Socket::IPPROTO_ICMPV6).and_return(socket)
      allow(socket).to receive(:wait_readable).and_return(socket)
      allow(socket).to receive(:recvfrom).and_return([ [ 129, 0 ].pack("C2"), nil ])
      expect { described_class.perform_now(monitor.id) }.to change(monitor.checks, :count).by(1)
      expect(monitor.reload).to be_status_up
    end

    it "host che non risponde → check down registrato" do
      allow_any_instance_of(Uptime::Ping).to receive(:icmp_reachable?).and_return(false)
      expect { described_class.perform_now(monitor.id) }.to change(monitor.checks, :count).by(1)
      expect(monitor.checks.sole.error).to eq("unreachable")
    end

    it "server senza rete IPv6 → check down con motivo ipv6_unavailable, il job non fallisce" do
      allow(Socket).to receive(:new).and_raise(Errno::EAFNOSUPPORT)
      expect { described_class.perform_now(monitor.id) }.to change(monitor.checks, :count).by(1)
      check = monitor.checks.sole
      expect(check).not_to be_up
      expect(check.error).to eq("ipv6_unavailable")
      expect(monitor.reload.last_checked_at).to be_present
    end

    it "errore di rete qualsiasi → check down registrato" do
      allow_any_instance_of(Uptime::Ping).to receive(:icmp_reachable?).and_raise(Errno::EHOSTUNREACH)
      expect { described_class.perform_now(monitor.id) }.to change(monitor.checks, :count).by(1)
      expect(monitor.checks.sole.error).to eq("ehostunreach")
    end
  end

  it "monitor inesistente → no-op" do
    expect { described_class.perform_now(SecureRandom.uuid) }.not_to raise_error
  end

  it "monitor in pausa → no-op (non attivo)" do
    monitor = create(:uptime_monitor, :paused)
    expect { described_class.perform_now(monitor.id) }.not_to change(Uptime::Check, :count)
  end

  def lock_available_on_another_connection?(monitor_id)
    # Rails pins every ordinary checkout to the test transaction's session.
    handler = ActiveRecord::ConnectionAdapters::ConnectionHandler.new
    pool = handler.establish_connection(ApplicationRecord.connection_db_config)
    pool.with_connection do |connection|
      key = Digest::SHA256.digest("uptime:check:#{monitor_id}").unpack1("q>")
      connection.select_value("SELECT pg_try_advisory_lock(#{key})")
    end
  ensure
    handler.clear_all_connections!
  end

  it "locks the same site across connections while allowing other sites" do
    monitor_id = SecureRandom.uuid
    described_class.with_monitor_lock(monitor_id) do
      expect(lock_available_on_another_connection?(monitor_id)).to be(false)
      expect(lock_available_on_another_connection?(SecureRandom.uuid)).to be(true)
    end
    expect(lock_available_on_another_connection?(monitor_id)).to be(true)
  end

  it "releases the lock when recording fails and permits a retry" do
    monitor = create(:uptime_monitor)
    allow(NetworkGuard).to receive(:resolve).and_return([ "93.184.216.34" ])
    stub_request(:get, monitor.url).to_return(status: 200)
    allow(Uptime::RecordCheck).to receive(:call).and_raise("record failed")
    expect { described_class.perform_now(monitor.id) }.to raise_error("record failed")
    expect(lock_available_on_another_connection?(monitor.id)).to be(true)
    allow(Uptime::RecordCheck).to receive(:call).and_call_original
    expect { described_class.perform_now(monitor.id) }.to change(monitor.checks, :count).by(1)
  end

  it "holds the site lock throughout the request and recording, independently of queue leases" do
    monitor = create(:uptime_monitor)
    allow(NetworkGuard).to receive(:resolve).and_return([ "93.184.216.34" ])
    stub_request(:get, monitor.url).to_return(status: 200)
    [ Uptime::Ping, Uptime::RecordCheck ].each do |service|
      allow(service).to receive(:call).and_wrap_original do |original, **arguments|
        expect(lock_available_on_another_connection?(monitor.id)).to be(false)
        expect(lock_available_on_another_connection?(SecureRandom.uuid)).to be(true)
        original.call(**arguments)
      end
    end

    described_class.perform_now(monitor.id)

    expect(monitor.checks.count).to eq(1)
    expect(lock_available_on_another_connection?(monitor.id)).to be(true)
  end

  [ 1, 15, 60, 300 ].each do |interval|
    it "ignores old duplicates until maturity for interval #{interval}" do
      travel_to(Time.utc(2026, 11, 22, 12)) do
        monitor = create(:uptime_monitor, interval_seconds: interval, failure_threshold: 3)
        allow(NetworkGuard).to receive(:resolve).and_return([ "93.184.216.34" ])
        request = stub_request(:get, monitor.url).to_return(status: 503)
        10.times { described_class.perform_now(monitor.id) }
        expect(request).to have_been_requested.once
        expect(monitor.checks.count).to eq(1)
        expect(monitor.reload.consecutive_failures).to eq(1)
        expect(monitor.incidents.count).to eq(0)

        maturity = [ interval, 60 ].max - 30
        travel maturity - 1
        described_class.perform_now(monitor.id)
        expect(request).to have_been_requested.once
        travel 1.second
        described_class.perform_now(monitor.id)
        expect(monitor.reload.consecutive_failures).to eq(2)
        travel maturity.seconds
        described_class.perform_now(monitor.id)
        expect(monitor.incidents.open.count).to eq(1)
        expect(monitor.reload.consecutive_failures).to eq(3)
      end
    end
  end

  it "keeps threshold one and recovers at the next tick" do
    travel_to(Time.utc(2026, 11, 22, 12)) do
      monitor = create(:uptime_monitor, interval_seconds: 60, failure_threshold: 1)
      allow(NetworkGuard).to receive(:resolve).and_return([ "93.184.216.34" ])
      stub_request(:get, monitor.url).to_return(status: 503).then.to_return(status: 200)
      described_class.perform_now(monitor.id)
      described_class.perform_now(monitor.id)
      expect(monitor.incidents.open.count).to eq(1)
      travel 60.seconds
      described_class.perform_now(monitor.id)
      expect(monitor.reload.consecutive_failures).to eq(0)
      expect(monitor.incidents.open.count).to eq(0)
    end
  end

  it "releases the measurement lock after a request error" do
    monitor = create(:uptime_monitor)
    allow(Uptime::Ping).to receive(:call).and_raise("request failed")
    expect { described_class.perform_now(monitor.id) }.to raise_error("request failed")
    expect(monitor.reload.last_checked_at).to be_nil
    expect(lock_available_on_another_connection?(monitor.id)).to be(true)
    allow(NetworkGuard).to receive(:resolve).and_return([ "93.184.216.34" ])
    allow(Uptime::Ping).to receive(:call).and_call_original
    stub_request(:get, monitor.url).to_return(status: 200)
    expect { described_class.perform_now(monitor.id) }.to change(monitor.checks, :count).by(1)
  end
end
