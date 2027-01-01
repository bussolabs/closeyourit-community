# frozen_string_literal: true

require "rails_helper"

RSpec.describe HomeHelper, type: :helper do
  # CYRA-324 — «4 days fa» non era né italiano né inglese, e a qualche giorno di distanza la forma
  # relativa costringe comunque a fare il conto.
  describe "#card_time" do
    it "sotto la soglia resta relativo, e in italiano" do
      I18n.with_locale(:it) do
        expect(helper.card_time(3.hours.ago)).to eq("circa 3 ore fa")
        expect(helper.card_time(2.days.ago)).to eq("2 giorni fa")
      end
    end

    it "oltre la soglia passa alla data breve col giorno della settimana" do
      time = Time.zone.local(2026, 8, 6, 9, 30)

      I18n.with_locale(:it) do
        expect(helper.card_time(time, now: Time.zone.local(2026, 8, 11, 9, 30))).to eq("gio 6 ago")
      end
    end

    it "non stampa niente senza una data" do
      expect(helper.card_time(nil)).to be_nil
    end

    it "in inglese resta inglese" do
      I18n.with_locale(:en) do
        expect(helper.card_time(3.hours.ago)).to eq("about 3 hours ago")
        expect(helper.card_time(Time.zone.local(2026, 8, 6), now: Time.zone.local(2026, 8, 11))).to eq("Thu 6 Aug")
      end
    end
  end

  # CYRA-884 — the same labels and the same order as the approvals filter.
  describe "#queue_breakdown" do
    it "splits the queue by state, in the order of the filter" do
      totals = { "waiting" => 2, "secret_change" => 1, "review" => 18 }

      expect(helper.queue_breakdown(totals)).to eq([ [ I18n.t("member.approvals.filters.review"), 18 ],
                                                     [ I18n.t("member.approvals.filters.secret_change"), 1 ],
                                                     [ I18n.t("member.approvals.filters.waiting"), 2 ] ])
    end

    it "skips states with no decisions" do
      expect(helper.queue_breakdown({ "review" => 2 })).to eq([ [ I18n.t("member.approvals.filters.review"), 2 ] ])
    end
  end
end
