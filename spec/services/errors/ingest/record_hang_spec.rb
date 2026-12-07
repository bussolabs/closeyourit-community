# frozen_string_literal: true

require "rails_helper"

# CYRA-1143 — un blocco dell'app viaggia come un errore: stesso arrivo, stesso raggruppamento per
# tipo di exception e punto del codice. Cambia solo il tipo del gruppo, deciso dal primo evento.
RSpec.describe Errors::Ingest::Record, type: :service do
  let(:project) { create(:project) }

  def event(event_id:, type: "App Hanging", value: "App hanging for at least 8000 ms.",
            mechanism: { "type" => "AppHang", "handled" => true }, func: "build", occurred: nil)
    {
      "event_id" => event_id,
      "timestamp" => (occurred || Time.current).to_f,
      "exception" => { "values" => [ {
        "type" => type, "value" => value, "mechanism" => mechanism,
        "stacktrace" => { "frames" => [ { "module" => "package:app/home.dart", "function" => func, "in_app" => true } ] }
      } ] }
    }
  end

  def crash(event_id:)
    event(event_id:, type: "StateError", value: "Bad state", mechanism: { "type" => "FlutterError", "handled" => false })
  end

  def record(payload) = described_class.call(project:, payload:)

  it "un evento marcato come blocco fa nascere un gruppo di tipo blocco, con la durata nell'occorrenza" do
    expect(record(event(event_id: "h1"))).to be_ok

    group = project.error_groups.sole
    expect(group).to be_kind_hang
    expect(group.events.sole.hang_duration_ms).to eq(8000)
  end

  it "due blocchi dallo stesso punto e uno da un altro fanno due gruppi" do
    record(event(event_id: "h1"))
    record(event(event_id: "h2", value: "App hanging for at least 6000 ms."))
    record(event(event_id: "h3", func: "checkout"))

    expect(project.error_groups.kind_hang.count).to eq(2)
    expect(project.error_groups.map(&:events_count)).to contain_exactly(2, 1)
  end

  it "lo stesso blocco mandato due volte (recupero al riavvio ripetuto) conta una sola occorrenza" do
    record(event(event_id: "hang-fixed-id"))
    record(event(event_id: "hang-fixed-id"))

    group = project.error_groups.sole
    expect(group.events_count).to eq(1)
    expect(group.events.count).to eq(1)
  end

  it "una durata negativa o sopra l'ora non si scrive sull'occorrenza, ma il blocco resta un blocco" do
    record(event(event_id: "h1", value: "x", mechanism: { "type" => "AppHang", "data" => { "duration_ms" => -500 } }))
    record(event(event_id: "h2", value: "x", mechanism: { "type" => "AppHang", "data" => { "duration_ms" => 7_200_000 } }))

    group = project.error_groups.sole
    expect(group).to be_kind_hang
    expect(group.events.pluck(:hang_duration_ms)).to eq([ nil, nil ])
  end

  it "tre blocchi nello stesso punto del codice, in momenti diversi, finiscono nello stesso gruppo" do
    record(event(event_id: "h1", occurred: 3.hours.ago))
    record(event(event_id: "h2", occurred: 2.hours.ago, value: "App hanging for at least 2000 ms."))
    record(event(event_id: "h3", occurred: 1.hour.ago))

    group = project.error_groups.sole
    expect(group).to be_kind_hang
    expect(group.events_count).to eq(3)
  end

  it "un blocco e un crash nello stesso punto del codice restano due gruppi, e solo il primo è un blocco" do
    record(event(event_id: "h1"))
    record(crash(event_id: "c1"))

    expect(project.error_groups.count).to eq(2)
    expect(project.error_groups.kind_hang.sole.title).to start_with("App Hanging")
    expect(project.error_groups.kind_error.sole.title).to start_with("StateError")
  end

  it "un blocco avvenuto ieri e mandato oggi si registra con l'ora di ieri" do
    travel_to(Time.utc(2026, 6, 2, 9)) do
      record(event(event_id: "h1", occurred: Time.utc(2026, 6, 1, 18)))

      group = project.error_groups.sole
      expect(group).to be_kind_hang
      expect(group.events.sole.occurred_at).to be_within(1).of(Time.utc(2026, 6, 1, 18))
      expect(group.first_seen_at).to be_within(1).of(Time.utc(2026, 6, 1, 18))
    end
  end

  it "un errore senza marchio di blocco resta un errore come oggi" do
    record(crash(event_id: "c1"))
    record(crash(event_id: "c2"))

    group = project.error_groups.sole
    expect(group).to be_kind_error
    expect(group.events_count).to eq(2)
    expect(group.events.pluck(:hang_duration_ms)).to eq([ nil, nil ])
  end
end
