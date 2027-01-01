require "rails_helper"

RSpec.describe Ticketing::AddComment do
  describe "tetto di 240 caratteri" do
    let(:organization) { create(:organization) }
    let(:ticket) { create(:ticket, organization: organization) }
    let(:author) do
      create(:account).tap { |a| create(:membership, account: a, organization: organization, role: :member) }
    end

    it "rifiuta con un codice DEDICATO che indirizza al resoconto" do
      body = "x" * (Ticketing::Constants::COMMENT_MAX_CHARS + 1)

      result = nil
      # Locale esplicito: la suite gira in inglese, ma il messaggio deve nominare il tetto E indicare
      # dove va il testo lungo in entrambe le lingue.
      I18n.with_locale(:it) do
        expect { result = described_class.call(ticket: ticket, author: author, params: { body: body }) }
          .not_to change(Ticketing::Comment, :count)
      end

      expect(result).to be_err
      expect(result.error.code).to eq("R422-COMMENT-002")
      expect(result.error.message).to include("240").and include("resoconto")
      expect(result.error.details[:body]).to be_present
    end

    it "lascia il codice generico agli altri errori" do
      result = described_class.call(ticket: ticket, author: author, params: { body: "   " })

      expect(result.error.code).to eq("R422-COMMENT-001")
    end
  end

  let(:org) { create(:organization) }
  let(:ticket) { create(:ticket, organization: org) }
  let(:author) do
    create(:account).tap { |account| create(:membership, account: account, organization: org, role: :member) }
  end

  it "crea un commento con autore l'account fornito e ritorna ok" do
    result = nil
    expect do
      result = described_class.call(ticket: ticket, author: author, params: { body: "Looks broken" })
    end.to change(Ticketing::Comment, :count).by(1)

    expect(result).to be_ok
    expect(result.value).to be_a(Ticketing::Comment)
    expect(result.value.author).to eq(author)
    expect(result.value.ticket).to eq(ticket)
    expect(result.value.body).to eq("Looks broken")
  end

  it "allega i file forniti" do
    result = described_class.call(
      ticket: ticket, author: author,
      params: { body: "with file", files: [ { io: StringIO.new("x"), filename: "a.png", content_type: "image/png" } ] }
    )

    expect(result).to be_ok
    expect(result.value.files).to be_attached
  end

  it "ritorna un errore con codice R422-COMMENT-001 su body vuoto" do
    result = nil
    expect do
      result = described_class.call(ticket: ticket, author: author, params: { body: "   " })
    end.not_to change(Ticketing::Comment, :count)

    expect(result).to be_err
    expect(result.error.code).to eq("R422-COMMENT-001")
    expect(result.error.details).to be_present
  end

  it "espone un messaggio i18n pulito (niente 'translation missing') su un allegato non ammesso" do
    result = described_class.call(
      ticket: ticket, author: author,
      params: { body: "bad file", files: [ { io: File.open(Rails.root.join("spec/fixtures/files/diagram.svg")), filename: "spoof.png", content_type: "image/png" } ] }
    )

    expect(result).to be_err
    expect(result.error.message).not_to match(/translation missing/i)
    expect(result.error.message).to eq(I18n.t("member.tickets.comments.errors.invalid"))
  end

  it "non registra alcun Ticketing::Event (il commento È già la riga della timeline)" do
    expect do
      described_class.call(ticket: ticket, author: author, params: { body: "ciao" })
    end.not_to change(Ticketing::Event, :count)
  end

  # CYRA-1512 — a question is answered by name, in its own place: a comment is only a comment. An old run may have
  # left its questions open on the ticket.
  it "answers no question, not even with a numbered comment" do
    run = leave_old_run(ticket, triage_started_at: 1.hour.ago)
    [ "First?", "Second?" ].each { |body| create(:ticket_question, :from_agent, :blocking, ticket:, organization: org, body:) }

    expect do
      expect(described_class.call(ticket:, author:, params: { body: "1. The left one\n2. The right one" })).to be_ok
    end.not_to change { old_run(run) }

    expect(ticket.questions.open.pluck(:body)).to contain_exactly("First?", "Second?")
    expect(Ticketing::Answer.where(question: ticket.questions)).to be_empty
  end

  describe "loop di collaborazione (watcher + menzioni)" do
    include ActiveJob::TestHelper

    it "auto-iscrive l'autore come watcher (commenter)" do
      described_class.call(ticket: ticket, author: author, params: { body: "ci penso io" })
      expect(ticket.subscriptions.find_by(account: author)&.source_commenter?).to be(true)
    end

    it "auto-iscrive i menzionati membri e accoda il job di notifica" do
      mate = create(:account, handle: "mate").tap { |a| create(:membership, account: a, organization: org, role: :member) }
      create(:project_membership, account: mate, project: ticket.project)
      expect do
        described_class.call(ticket: ticket, author: author, params: { body: "ping @mate" })
      end.to have_enqueued_job(Ticketing::CommentNotifyJob)
      expect(ticket.subscriptions.find_by(account: mate)&.source_mentioned?).to be(true)
    end

    # CYRA-1205 — la menzione riconosce solo chi vede il progetto del ticket.
    it "menzionare chi non vede il progetto salva il commento, ma non lo iscrive né lo avvisa" do
      luca = create(:account, handle: "luca").tap { |a| create(:membership, account: a, organization: org, role: :member) }

      result = nil
      perform_enqueued_jobs(only: Ticketing::CommentNotifyJob) do
        result = described_class.call(ticket: ticket, author: author, params: { body: "ping @luca" })
      end

      expect(result).to be_ok
      expect(ticket.comments.where(body: "ping @luca")).to exist
      expect(ticket.subscriptions.where(account: luca)).not_to exist
      expect(Alerting::Notification.where(account: luca)).not_to exist
    end

    it "chi vede il progetto solo tramite il team collegato viene iscritto e avvisato della menzione" do
      marco = create(:account, handle: "marco").tap { |a| create(:membership, account: a, organization: org, role: :member) }
      team = create(:team, organization: org)
      create(:team_project_access, team: team, project: ticket.project)
      create(:team_membership, account: marco, team: team)

      perform_enqueued_jobs(only: Ticketing::CommentNotifyJob) do
        described_class.call(ticket: ticket, author: author, params: { body: "ping @marco" })
      end

      expect(ticket.subscriptions.find_by(account: marco)&.source_mentioned?).to be(true)
      expect(Alerting::Notification.where(account: marco, event_type: :ticket_mentioned)).to exist
    end

    it "non considera l'autore tra i menzionati (self-mention sottratta)" do
      author.update!(handle: "boss")
      described_class.call(ticket: ticket, author: author, params: { body: "io @boss confermo" })
      expect(ticket.subscriptions.find_by(account: author)&.source_commenter?).to be(true)
    end
  end

  # Discussione live: il commento è già committato (l'action non apre transazioni esterne) → broadcast
  # diretto. Append della bolla + replace dei contatori commenti/watcher, tutti sullo stream del ticket.
  describe "broadcast realtime nella discussione" do
    it "appende il commento e fa il replace dei contatori (commenti + watcher) sullo stream del ticket" do
      stream = Realtime::Streams.ticket(ticket)
      expect(Turbo::StreamsChannel).to receive(:broadcast_append_to).with(
        stream, target: "ticket_timeline_#{ticket.id}", partial: "member/tickets/comment", locals: anything
      )
      expect(Turbo::StreamsChannel).to receive(:broadcast_replace_to).with(
        stream, target: "ticket_comments_count_#{ticket.id}", partial: "member/tickets/comments_count", locals: anything
      )
      expect(Turbo::StreamsChannel).to receive(:broadcast_replace_to).with(
        stream, target: "#{ActionView::RecordIdentifier.dom_id(ticket)}_watchers",
        partial: "member/tickets/watchers_count", locals: anything
      )
      described_class.call(ticket: ticket, author: author, params: { body: "live!" })
    end

    it "non broadcasta nulla quando il commento è invalido (body vuoto)" do
      expect(Turbo::StreamsChannel).not_to receive(:broadcast_append_to)
      expect(Turbo::StreamsChannel).not_to receive(:broadcast_replace_to)
      described_class.call(ticket: ticket, author: author, params: { body: "   " })
    end

    it "consegna realtime sullo stream del ticket (wiring ActionCable + render end-to-end)" do
      expect do
        described_class.call(ticket: ticket, author: author, params: { body: "ping" })
      end.to have_broadcasted_to(Realtime::Streams.ticket(ticket)).at_least(:once)
    end
  end
end
