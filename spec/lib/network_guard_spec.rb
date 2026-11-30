# frozen_string_literal: true

require "rails_helper"

RSpec.describe NetworkGuard do
  describe ".safe_url?" do
    it "vera per https pubblica" do
      allow(described_class).to receive(:resolve).and_return([ "93.184.216.34" ])
      expect(described_class.safe_url?("https://example.test/hook")).to be(true)
    end

    it "falsa per schema non http(s)" do
      expect(described_class.safe_url?("ftp://example.test/x")).to be(false)
    end

    it "falsa per host interno" do
      allow(described_class).to receive(:resolve).and_return([ "10.0.0.5" ])
      expect(described_class.safe_url?("https://interno.test/x")).to be(false)
    end

    it "falsa per URL malformata" do
      expect(described_class.safe_url?("http://[bad")).to be(false)
    end
  end

  describe ".resolved_public_address" do
    it "ritorna il primo IP per un host pubblico" do
      allow(described_class).to receive(:resolve).and_return([ "93.184.216.34" ])
      expect(described_class.resolved_public_address("example.test")).to eq("93.184.216.34")
    end

    it "nil se l'host risolve a un indirizzo interno" do
      allow(described_class).to receive(:resolve).and_return([ "10.0.0.10" ])
      expect(described_class.resolved_public_address("interno.test")).to be_nil
    end

    it "nil se UNO degli indirizzi è interno (record misti pubblico+interno → sospetto)" do
      allow(described_class).to receive(:resolve).and_return([ "93.184.216.34", "127.0.0.1" ])
      expect(described_class.resolved_public_address("misto.test")).to be_nil
    end

    it "nil per il metadata cloud 169.254.169.254" do
      expect(described_class.resolved_public_address("169.254.169.254")).to be_nil
    end

    it "nil per host blank (nil e stringa vuota)" do
      expect(described_class.resolved_public_address(nil)).to be_nil
      expect(described_class.resolved_public_address("")).to be_nil
    end

    it "nil se il DNS non risolve (lista vuota)" do
      allow(described_class).to receive(:resolve).and_return([])
      expect(described_class.resolved_public_address("nope.invalid")).to be_nil
    end

    it "nil se un indirizzo risolto non è un IP valido" do
      allow(described_class).to receive(:resolve).and_return([ "not-an-ip" ])
      expect(described_class.resolved_public_address("weird.test")).to be_nil
    end

    it "IP letterale pubblico → ritornato senza interrogare il DNS" do
      expect(described_class).not_to receive(:resolve)
      expect(described_class.resolved_public_address("93.184.216.34")).to eq("93.184.216.34")
    end

    it "IP letterale interno → nil senza interrogare il DNS" do
      expect(described_class).not_to receive(:resolve)
      expect(described_class.resolved_public_address("192.168.1.1")).to be_nil
    end

    it "blocca IPv6 loopback ::1" do
      expect(described_class.resolved_public_address("::1")).to be_nil
    end

    # CYRA-1240 — famiglie ponte IPv6→IPv4: bloccate per intero, qualunque IPv4 incapsulino.
    it "blocca NAT64 64:ff9b::/96 con IPv4 interno incorporato (127.0.0.1)" do
      expect(described_class.resolved_public_address("64:ff9b::7f00:1")).to be_nil
    end

    it "blocca NAT64 64:ff9b::/96 anche con IPv4 pubblico incorporato" do
      expect(described_class.resolved_public_address("64:ff9b::101:101")).to be_nil
    end

    it "blocca 6to4 2002::/16 (qui con 10.0.0.1 incorporato)" do
      expect(described_class.resolved_public_address("2002:a00:1::1")).to be_nil
    end

    it "blocca un host il cui DNS risolve a un indirizzo NAT64" do
      allow(described_class).to receive(:resolve).and_return([ "64:ff9b::a9fe:a9fe" ])
      expect(described_class.safe_url?("https://ponte.test/x")).to be(false)
    end

    it "IPv6 pubblico normale resta accettato" do
      expect(described_class.resolved_public_address("2606:4700:4700::1111")).to eq("2606:4700:4700::1111")
    end
  end

  describe ".resolve — timeout DNS (CYRA-273)" do
    it "risolve con un tempo limite esplicito invece del resolver di sistema senza timeout" do
      resolver = instance_double(Resolv::DNS)
      expect(Resolv::DNS).to receive(:new).and_return(resolver)
      expect(resolver).to receive(:timeouts=).with(NetworkGuard::DNS_TIMEOUTS)
      allow(resolver).to receive(:getaddresses).and_return([ Resolv::IPv4.create("93.184.216.34") ])
      allow(resolver).to receive(:close)

      expect(described_class.resolve("example.test")).to eq([ "93.184.216.34" ])
    end

    it "ritorna [] (host irrisolvibile) se il resolver solleva per timeout scaduto" do
      resolver = instance_double(Resolv::DNS)
      allow(Resolv::DNS).to receive(:new).and_return(resolver)
      allow(resolver).to receive(:timeouts=)
      allow(resolver).to receive(:getaddresses).and_raise(Resolv::ResolvError)
      allow(resolver).to receive(:close)

      expect(described_class.resolve("dead-ns.test")).to eq([])
    end
  end

  # CYRA-1122 — chi ha una scadenza (Seo::Fetch) passa il tempo che gli resta: ogni tentativo si
  # accorcia a quel residuo. Chi non la passa (uptime, avvisi) resta esattamente com'era.
  describe "tempo massimo facoltativo (CYRA-1122)" do
    let(:resolver) { instance_double(Resolv::DNS) }

    before do
      allow(Resolv::DNS).to receive(:new).and_return(resolver)
      allow(resolver).to receive(:getaddresses).and_return([ Resolv::IPv4.create("93.184.216.34") ])
      allow(resolver).to receive(:close)
    end

    it "accorcia ogni tentativo al residuo" do
      expect(resolver).to receive(:timeouts=).with([ 1, 1 ])

      expect(described_class.resolve("example.test", timeout: 1)).to eq([ "93.184.216.34" ])
    end

    it "non allunga mai i tentativi oltre le attese fisse" do
      expect(resolver).to receive(:timeouts=).with([ 2, 2.5 ])

      described_class.resolve("example.test", timeout: 2.5)
    end

    it "resolved_public_address lo inoltra alla risoluzione" do
      expect(resolver).to receive(:timeouts=).with([ 0.5, 0.5 ])

      expect(described_class.resolved_public_address("example.test", timeout: 0.5)).to eq("93.184.216.34")
    end

    it "senza tempo massimo la risoluzione è quella di sempre" do
      expect(resolver).to receive(:timeouts=).with(NetworkGuard::DNS_TIMEOUTS)

      expect(described_class.resolved_public_address("example.test")).to eq("93.184.216.34")
    end
  end
end
