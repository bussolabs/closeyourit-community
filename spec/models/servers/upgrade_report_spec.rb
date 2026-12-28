# frozen_string_literal: true

require "rails_helper"

# Outputs below are shaped like the real apt-get upgrade transcripts the agent sends back. CYRA-1468
RSpec.describe Servers::UpgradeReport do
  let(:kernel_held_back) do
    <<~OUT
      Reading package lists...
      Building dependency tree...
      Reading state information...
      Calculating upgrade...
      The following packages have been kept back:
        linux-generic linux-headers-generic linux-image-generic
      The following packages will be upgraded:
        libssl3 openssl
      2 upgraded, 0 newly installed, 0 to remove and 3 not upgraded.
      Need to get 2,354 kB of archives.
      Preparing to unpack .../libssl3_3.0.2-0ubuntu1.18_amd64.deb ...
      Unpacking libssl3:amd64 (3.0.2-0ubuntu1.18) over (3.0.2-0ubuntu1.17) ...
      Setting up libssl3:amd64 (3.0.2-0ubuntu1.18) ...
      Processing triggers for libc-bin (2.35-0ubuntu3.8) ...
    OUT
  end

  let(:nothing_installed) do
    <<~OUT
      Reading package lists...
      Building dependency tree...
      Reading state information...
      Calculating upgrade...
      The following packages have been kept back:
        linux-generic linux-headers-generic
        linux-image-generic
      0 upgraded, 0 newly installed, 0 to remove and 3 not upgraded.
    OUT
  end

  let(:everything_installed) do
    <<~OUT
      Reading package lists...
      Calculating upgrade...
      The following packages will be upgraded:
        curl libcurl4
      2 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.
      Setting up curl (7.81.0-1ubuntu1.20) ...
    OUT
  end

  let(:truncated) do
    <<~OUT
      Unpacking linux-firmware (20220329.git681281e4-0ubuntu3.36) over (20220329.git681281e4-0ubuntu3.35) ...
      Setting up linux-firmware (20220329.git681281e4-0ubuntu3.36) ...
      Processing triggers for initramfs-tools (0.140ubuntu13.4) ...
    OUT
  end

  let(:apt3_held_back) do
    <<~OUT
      Upgrading:
        libssl3t64  openssl (3.0.13-0ubuntu3.4 => 3.0.13-0ubuntu3.5)

      Not upgrading:
        linux-generic  linux-image-generic

      Summary:
        Upgrading: 2, Installing: 0, Removing: 0, Not Upgrading: 2
        Download size: 2,354 kB
    OUT
  end

  it "finds the kernel packages kept back and the number installed" do
    report = described_class.new(kernel_held_back)

    expect(report).to be_partial
    expect(report).not_to be_nothing_installed
    expect(report.held_back).to eq(%w[linux-generic linux-headers-generic linux-image-generic])
    expect(report.upgraded_count).to eq(2)
    expect(report.held_back_count).to eq(3)
  end

  it "says nothing was installed when the summary counts zero upgrades" do
    report = described_class.new(nothing_installed)

    expect(report).to be_nothing_installed
    expect(report.held_back).to eq(%w[linux-generic linux-headers-generic linux-image-generic])
  end

  it "is not partial when everything was installed" do
    report = described_class.new(everything_installed)

    expect(report).not_to be_partial
    expect(report.held_back).to be_empty
    expect(report.upgraded_count).to eq(2)
  end

  it "claims nothing when the output was cut before the list and the summary" do
    report = described_class.new(truncated)

    expect(report).not_to be_partial
    expect(report.upgraded_count).to be_nil
    expect(report.not_upgraded_count).to be_nil
  end

  it "claims nothing when the list survived but the summary did not" do
    list_only = kernel_held_back.lines.first(6).join

    expect(described_class.new(list_only)).not_to be_partial
  end

  it "reads the apt 3 wording too" do
    report = described_class.new(apt3_held_back)

    expect(report).to be_partial
    expect(report.held_back).to eq(%w[linux-generic linux-image-generic])
    expect(report.upgraded_count).to eq(2)
  end

  it "keeps the summary count when it is larger than the names it could read" do
    phased = nothing_installed.sub("and 3 not upgraded", "and 5 not upgraded")

    report = described_class.new(phased)
    expect(report.held_back_count).to eq(5)
    expect(report.unnamed_held_back_count).to eq(2)
  end

  it "has no unnamed updates when every held-back update is listed" do
    expect(described_class.new(kernel_held_back).unnamed_held_back_count).to eq(0)
  end
end
