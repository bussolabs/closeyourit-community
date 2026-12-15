# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::Notifications::DispatchComment do
  include ActiveJob::TestHelper

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }
  let(:author) { member }
  let(:watcher) { member }
  let(:mentioned) { member }
  let(:ticket) { create(:ticket, organization: organization, project: project, reporter: author) }
  let(:comment) { create(:ticket_comment, ticket: ticket, author: author, body: "ping @#{mentioned.handle}") }

  # Membro che vede il progetto: gli avvisi arrivano solo a chi lo vede (CYRA-1205).
  def member
    create(:account).tap do |a|
      create(:membership, account: a, organization: organization, role: :member)
      create(:project_membership, account: a, project: project)
    end
  end

  def outsider
    create(:account).tap { |a| create(:membership, account: a, organization: organization, role: :member) }
  end

  before do
    Ticketing::Subscription.ensure_for(ticket: ticket, account: watcher, source: :manual)
    Ticketing::Subscription.ensure_for(ticket: ticket, account: author, source: :commenter)
    Ticketing::Subscription.ensure_for(ticket: ticket, account: mentioned, source: :mentioned)
  end

  it "notifica il menzionato come 'mentioned', gli altri watcher come 'commented', escluso l'autore" do
    described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])
    expect(Alerting::Notification.where(account: mentioned, event_type: :ticket_mentioned, via: :in_app)).to exist
    expect(Alerting::Notification.where(account: watcher, event_type: :ticket_commented, via: :in_app)).to exist
    expect(Alerting::Notification.where(account: author)).not_to exist
  end

  it "un menzionato riceve SOLO la menzione (non anche il commented)" do
    described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])
    expect(Alerting::Notification.where(account: mentioned, via: :in_app).count).to eq(1)
    expect(Alerting::Notification.where(account: mentioned, event_type: :ticket_commented)).not_to exist
  end

  it "cadenza email off per l'evento → nessuna email, ma l'in-app resta" do
    create(:alerting_preference, account: watcher, organization: organization,
                                 email_cadences: { "ticket_commented" => "off" })
    described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])
    expect(Alerting::Notification.where(account: watcher, via: :in_app)).to exist
    expect(Alerting::Notification.where(account: watcher, via: :email)).not_to exist
  end

  it "in-app sempre attiva anche col vecchio flag in_app_enabled = false" do
    create(:alerting_preference, account: watcher, organization: organization, in_app_enabled: false)
    described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])
    expect(Alerting::Notification.where(account: watcher, via: :in_app)).to exist
  end

  it "email_enabled = false → solo in-app per il watcher (nessuna email)" do
    create(:alerting_preference, account: watcher, organization: organization, email_enabled: false)
    described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])
    expect(Alerting::Notification.where(account: watcher, via: :in_app)).to exist
    expect(Alerting::Notification.where(account: watcher, via: :email)).not_to exist
  end

  it "commento senza ticket → no-op (Result.ok 0)" do
    allow(comment).to receive(:ticket).and_return(nil)
    result = described_class.call(comment: comment, mentioned_ids: [])
    expect(result).to be_ok
    expect(result.value).to eq(0)
  end

  it "re-dispatch dello stesso commento → 0 consegne (tutti duplicati, dedup_key)" do
    described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])
    result = described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])
    expect(result.value).to eq(0)
  end

  it "autore rimosso (author nil) → titolo con name nil, i watcher ricevono comunque" do
    allow(comment).to receive(:author).and_return(nil)
    described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])
    expect(Alerting::Notification.where(account: watcher, event_type: :ticket_commented, via: :in_app)).to exist
  end

  # CYRA-1205 — l'avviso arriva solo a chi vede il progetto ADESSO; l'iscrizione resta.
  describe "solo chi vede il progetto riceve l'avviso" do
    let(:follower) { member }

    before { Ticketing::Subscription.ensure_for(ticket: ticket, account: follower, source: :manual) }

    def reached?(account)
      Alerting::Notification.where(account: account).exists?
    end

    it "un follower senza accesso al progetto non riceve nulla (app, email, Telegram), gli altri sì" do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("TELEGRAM_BOT_TOKEN").and_return("999:xyz")
      stub = stub_request(:post, "https://api.telegram.org/bot999:xyz/sendMessage").to_return(status: 200)
      stranger = outsider
      stranger.update!(telegram_chat_id: "801")
      create(:alerting_preference, account: stranger, organization: organization, telegram_enabled: true)
      Ticketing::Subscription.ensure_for(ticket: ticket, account: stranger, source: :manual)

      described_class.call(comment: comment, mentioned_ids: [ mentioned.id, stranger.id ])

      expect(reached?(stranger)).to be(false)
      expect(stub).not_to have_been_requested
      expect(reached?(watcher)).to be(true)
      expect(reached?(mentioned)).to be(true)
    end

    it "nessun destinatario dopo il filtro → nessuna consegna (Result.ok 0)" do
      lonely = create(:ticket, organization: organization, project: project, reporter: author)
      stranger = outsider
      Ticketing::Subscription.ensure_for(ticket: lonely, account: stranger, source: :manual)
      note = create(:ticket_comment, ticket: lonely, author: author, body: "nota")

      result = described_class.call(comment: note, mentioned_ids: [])

      expect(result).to be_ok
      expect(result.value).to eq(0)
      expect(Alerting::Notification.where(subject: lonely)).not_to exist
    end

    it "vede il progetto tramite gruppo, team, gruppo del team o da proprietario → riceve" do
      group = create(:group, organization: organization)
      project.update!(group: group)
      team = create(:team, organization: organization)
      team_group = create(:team, organization: organization)
      create(:team_project_access, team: team, project: project)
      create(:team_group_access, team: team_group, group: group)
      via_group = outsider.tap { |a| create(:group_membership, account: a, group: group) }
      via_team = outsider.tap { |a| create(:team_membership, account: a, team: team) }
      via_team_group = outsider.tap { |a| create(:team_membership, account: a, team: team_group) }
      owner = create(:account).tap { |a| create(:membership, account: a, organization: organization, role: :owner) }
      [ via_group, via_team, via_team_group, owner ].each do |account|
        Ticketing::Subscription.ensure_for(ticket: ticket, account: account, source: :manual)
      end

      described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])

      expect([ via_group, via_team, via_team_group, owner ].map { |a| reached?(a) }).to all(be(true))
    end

    it "accesso tolto in tre modi (link diretto, team, gruppo) → l'avviso smette ogni volta" do
      group = create(:group, organization: organization)
      project.update!(group: group)
      team = create(:team, organization: organization)
      create(:team_project_access, team: team, project: project)
      via_team = outsider.tap { |a| create(:team_membership, account: a, team: team) }
      via_group = outsider.tap { |a| create(:group_membership, account: a, group: group) }
      [ via_team, via_group ].each { |a| Ticketing::Subscription.ensure_for(ticket: ticket, account: a, source: :manual) }

      Connections::ProjectMembership.where(account: follower, project: project).destroy_all
      Connections::TeamMembership.where(account: via_team, team: team).destroy_all
      Connections::GroupMembership.where(account: via_group, group: group).destroy_all
      described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])

      expect([ follower, via_team, via_group ].map { |a| reached?(a) }).to all(be(false))
      expect(reached?(watcher)).to be(true)
      expect(ticket.subscriptions.where(account: [ follower, via_team, via_group ]).count).to eq(3)
    end

    it "accesso tolto e poi restituito → l'avviso torna senza reiscriversi" do
      Connections::ProjectMembership.where(account: follower, project: project).destroy_all
      described_class.call(comment: comment, mentioned_ids: [])
      expect(reached?(follower)).to be(false)

      create(:project_membership, account: follower, project: project)
      later = create(:ticket_comment, ticket: ticket, author: author, body: "di nuovo")
      described_class.call(comment: later, mentioned_ids: [])

      expect(reached?(follower)).to be(true)
    end
  end

  describe "comments written by a machine (CYRA-1350)" do
    let(:author) do
      create(:account, :service).tap { |a| create(:membership, account: a, organization: organization, role: :member) }
    end

    it "a progress comment reaches watchers in the app only, with no email" do
      described_class.call(comment: comment, mentioned_ids: [])

      expect(Alerting::Notification.where(account: watcher, event_type: :ticket_commented, via: :in_app)).to exist
      expect(Alerting::Notification.where(account: watcher).where.not(via: :in_app)).not_to exist
    end

    it "honors question preferences and deduplicates clarification retries" do
      note = create(:ticket_comment, ticket:, author:, kind: :service, body: "Please answer the questions.")
      create(:alerting_preference, account: watcher, organization:,
                                   email_cadences: { "ticket_question_asked" => "off" })

      2.times { described_class.call(comment: note, clarification: true) }

      notices = Alerting::Notification.where(event_type: :ticket_question_asked)
      expect(notices.where(account: watcher).pluck(:via)).to eq([ "in_app" ])
      expect(notices.where(account: mentioned).pluck(:via)).to contain_exactly("in_app", "email")
    end

    it "a machine that mentions a person still emails that person" do
      described_class.call(comment: comment, mentioned_ids: [ mentioned.id ])

      expect(Alerting::Notification.where(account: mentioned, event_type: :ticket_mentioned, via: :email)).to exist
    end

    it "a comment written by a person still emails the watchers" do
      human_comment = create(:ticket_comment, ticket: ticket, author: watcher, body: "Va bene così")
      other = member
      Ticketing::Subscription.ensure_for(ticket: ticket, account: other, source: :manual)

      described_class.call(comment: human_comment, mentioned_ids: [])

      expect(Alerting::Notification.where(account: other, event_type: :ticket_commented, via: :email)).to exist
    end
  end
end
