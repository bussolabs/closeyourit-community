# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Rooms::Uploads do
  let(:png) { "\x89PNG\r\n\x1A\n".b + "\0\0\0\rIHDR".b + ("\0".b * 17) + "\0\0\0\0IEND\xAE\x42\x60\x82".b }

  def upload(name, bytes)
    file = Tempfile.new("upload", binmode: true)
    file.write(bytes)
    file.rewind
    ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: name, type: "image/png")
  end

  def read(*files, count: files.size) = described_class.new(files:, count:).attributes

  def expect_refused(name, bytes)
    expect { read(upload(name, bytes)) }.to raise_error(described_class::Invalid), name
  end

  it "accepts real files and names their type from the content" do
    webp = "RIFF".b + [ 12 ].pack("V") + "WEBPVP8 ".b + "\0\0\0\0".b
    files = { "a.png" => png, "b.jpg" => "\xFF\xD8\xFF\xE0data\xFF\xD9".b, "c.gif" => "GIF89a....;".b, "d.webp" => webp,
              "e.pdf" => "%PDF-1.4\n%%EOF".b, "f.txt" => "Plain text" }
    result = read(*files.map { |name, bytes| upload(name, bytes) })
    expect(result.pluck(:content_type)).to eq(%w[image/png image/jpeg image/gif image/webp application/pdf text/plain])
    expect(result.pluck(:position)).to eq([ 0, 1, 2, 3, 4, 5 ])
    expect(result.first).to include(filename: "a.png", byte_size: png.bytesize, digest: Digest::SHA256.hexdigest(png))
    expect(described_class.new(files: nil, count: nil).attributes).to be_empty
  end

  it "refuses truncated images and content that does not match the name" do
    expect_refused("cut.png", png.byteslice(0, 20))
    expect_refused("cut.jpg", "\xFF\xD8\xFF\xE0data".b)
    expect_refused("cut.gif", "GIF89a....".b)
    expect_refused("cut.webp", "RIFF\xFF\0\0\0WEBPVP8 ".b)
    expect_refused("fake.pdf", png)
    expect_refused("fake.txt", png)
    expect_refused("broken.txt", "text\0text")
    expect_refused("broken.md", "caf\xE9 au lait".b)
  end

  it "refuses active content" do
    expect_refused("page.txt", "<script>alert(1)</script>")
    expect_refused("link.md", "[open](javascript:alert(1))")
    expect_refused("run.pdf", "%PDF-1.4\n/OpenAction 1 0 R\n%%EOF".b)
  end

  it "refuses unsafe names and unknown types" do
    [ "a<b>.txt", ".hidden.txt", " space.txt", "turn\u202Etxt.txt", "#{'a' * 200}.txt", "tool.exe", "none" ].each { |name| expect_refused(name, "text") }
  end

  it "refuses a wrong count, empty files, too many files and values that are not files" do
    expect { read(upload("a.txt", "text"), count: 2) }.to raise_error(described_class::Invalid)
    expect { read(*Array.new(7) { upload("a.txt", "text") }) }.to raise_error(described_class::Invalid)
    expect_refused("empty.txt", "")
    expect { read("text") }.to raise_error(described_class::Invalid)
    stub_const("#{described_class}::TOTAL", 3)
    expect_refused("large.txt", "text")
  end
end
