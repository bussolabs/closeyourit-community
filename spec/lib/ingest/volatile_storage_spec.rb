# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ingest::VolatileStorage do
  let(:folder) { "/work/tmp" }

  before { allow(File).to receive(:realpath).and_return(folder) }

  def refuse = raise_error(RuntimeError, /verified volatile filesystem/)

  context "when running on Linux" do
    before { stub_const("RUBY_PLATFORM", "x86_64-linux") }

    def mounts(*rows)
      lines = rows.map { |mount, type| "1 2 0:3 / #{mount} rw - #{type} source rw\n" }
      allow(File).to receive(:readlines).with("/proc/self/mountinfo").and_return(lines)
    end

    it "accepts only a folder whose closest mount is in memory" do
      mounts([ "/", "ext4" ], [ "/work/tmp", "tmpfs" ], [ "/work/tmpfiles", "ext4" ])
      expect(described_class.verify!).to be(true)
      mounts([ "/", "tmpfs" ], [ "/work", "ext4" ])
      expect { described_class.verify! }.to refuse
      mounts([ "/other", "tmpfs" ])
      expect { described_class.verify! }.to refuse
    end

    it "reads escaped mount names and refuses when the list is unreadable" do
      allow(File).to receive(:realpath).and_return("/my files/tmp")
      mounts([ '/my\040files', "tmpfs" ])
      expect(described_class.verify!).to be(true)
      allow(File).to receive(:readlines).and_raise(Errno::ENOENT)
      expect { described_class.verify! }.to refuse
    end
  end

  context "when running on a Mac" do
    let(:image) { { "image-path" => "ram://2048", "system-entities" => [ { "dev-entry" => "/dev/disk9", "mount-point" => "/work" } ] } }
    let(:passed) { instance_double(Process::Status, success?: true) }
    let(:failed) { instance_double(Process::Status, success?: false) }

    before { stub_const("RUBY_PLATFORM", "arm64-darwin") }

    def tools(images: [ image ], failing: nil, device: "/dev/disk9")
      answers = { "/usr/bin/hdiutil" => "plist", "/usr/bin/plutil" => { images: }.to_json, "/bin/df" => "Filesystem\n#{device} 1 1\n" }
      allow(Open3).to receive(:capture2) { |tool, *| [ answers.fetch(tool), tool == failing ? failed : passed ] }
    end

    it "accepts only a memory disk that really holds the folder" do
      tools
      expect(described_class.verify!).to be(true)
      tools(device: "/dev/disk1")
      expect { described_class.verify! }.to refuse
      tools(images: [ image.merge("image-path" => "/disk.dmg") ])
      expect { described_class.verify! }.to refuse
      tools(images: [ image.merge("system-entities" => [ { "dev-entry" => "/dev/disk9" } ]) ])
      expect { described_class.verify! }.to refuse
    end

    it "refuses when any system tool fails" do
      %w[/usr/bin/hdiutil /usr/bin/plutil /bin/df].each do |failing|
        tools(failing:)
        expect { described_class.verify! }.to refuse
      end
    end
  end

  it "refuses an unknown system" do
    stub_const("RUBY_PLATFORM", "java")
    expect { described_class.verify! }.to refuse
  end
end
