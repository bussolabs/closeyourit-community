# frozen_string_literal: true

require "rails_helper"

RSpec.describe Member::ApprovalsBoardHelper, type: :helper do
  describe "#approval_wait" do
    let(:now) { Time.zone.local(2026, 9, 30, 12) }

    it "uses two units at most, the smaller one padded so the hours and the minutes line up" do
      waits = [ 45.seconds, 12.minutes + 7.seconds, 3.hours + 5.minutes, 2.days + 4.hours ]

      I18n.with_locale(:en) do
        expect(waits.map { |wait| helper.approval_wait(now - wait, now:) }).to eq([ "45s", "12m 07s", "3h 05m", "2d 4h" ])
      end
    end

    it "writes the day with the letter of the language" do
      I18n.with_locale(:it) { expect(helper.approval_wait(now - 2.days, now:)).to eq("2g 0h") }
    end

    it "is a dash when the wait is unknown, never zero" do
      expect(helper.approval_wait(nil, now:)).to eq("—")
    end
  end

  # CYRA-899 — the wait reads like a traffic light: grey under 8 hours, amber up to 2 days, red after.
  describe "#approval_wait_tone" do
    let(:now) { Time.zone.local(2026, 9, 30, 12) }

    it "is grey under eight hours" do
      expect(helper.approval_wait_tone(now - 7.hours, now:)).to eq(:fresh)
    end

    it "is amber from eight hours up to two days" do
      expect(helper.approval_wait_tone(now - 8.hours, now:)).to eq(:aging)
      expect(helper.approval_wait_tone(now - 47.hours, now:)).to eq(:aging)
    end

    it "is red from two days on" do
      expect(helper.approval_wait_tone(now - 2.days, now:)).to eq(:stale)
    end

    it "is grey when the wait is unknown" do
      expect(helper.approval_wait_tone(nil, now:)).to eq(:fresh)
    end
  end
end
