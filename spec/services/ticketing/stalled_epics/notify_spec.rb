# frozen_string_literal: true

require "rails_helper"

# CYRA-1155 — the stalled-epic notice goes to whoever has to act, once per situation.
RSpec.describe Ticketing::StalledEpics::Notify do
  let(:organization) { create(:organization) }
  let(:cto) { member(role: :owner) }
  let(:project) { create(:project, organization:, key: "EPIC").tap { |record| record.update!(cto:) } }
  let(:epic) { create(:ticket, :epic, organization:, project:) }

  def member(role: :member)
    create(:account, locale: "it").tap { |account| create(:membership, account:, organization:, role:) }
  end

  def child(**attributes) = create(:ticket, organization:, project:, parent: epic, **attributes)

  def notify
    stall = Ticketing::StalledEpics::Detect.call(organization:).value.sole
    described_class.call(stall:)
  end

  def notices(account, via: :in_app)
    Alerting::Notification.where(account:, event_type: :ticket_epic_stalled, via:)
  end

  it "tells the technical lead the epic is stalled and which question unblocks it" do
    ticket = child
    question = create(:ticket_question, :blocking, :from_agent, organization:, ticket:, body: "Quale ambiente?")

    notify

    notice = notices(cto).sole
    expect(notice.subject).to eq(epic)
    expect(notice.url).to eq(Rails.application.routes.url_helpers.member_ticket_path(epic))
    expect(notice.title).to include(epic.code)
    expect(notice.body).to include(ticket.code, question.body, cto.name)
  end

  it "sends nothing new while the situation stays the same" do
    create(:ticket_question, :blocking, :from_agent, organization:, ticket: child)

    notify
    expect { notify }.not_to(change { notices(cto).count })
  end

  it "sends a new notice naming the prerequisite when a wait changes" do
    create(:ticket_question, :blocking, :from_agent, organization:, ticket: child)
    other = child
    create(:ticket_question, :blocking, :from_agent, organization:, ticket: other)
    notify

    blocker = create(:ticket, organization:, project:)
    create(:ticket_dependency, organization:, ticket: other, blocker:)

    expect { notify }.to change { notices(cto).count }.by(1)
    expect(notices(cto).order(:created_at).last.body)
      .to include(I18n.t("ticketing.notifications.content.stalled_epic_waits.dependency", detail: blocker.code, locale: :it))
  end

  it "reaches the assignee of the unfinished prerequisite and the epic's assignee" do
    blocker_assignee = member.tap { |account| create(:project_membership, account:, project:) }
    epic_assignee = member.tap { |account| create(:project_membership, account:, project:) }
    epic.update!(assignee: epic_assignee)
    blocker = create(:ticket, organization:, project:, assignee: blocker_assignee)
    create(:ticket_dependency, organization:, ticket: child, blocker:)

    notify

    expect(notices(blocker_assignee).sole.body).to include(blocker.code)
    expect(notices(epic_assignee).count).to eq(1)
    expect(notices(cto)).to be_empty
  end

  # CYRA-1205 — a member who does not see the epic's project hears nothing about it.
  it "skips an assignee who does not see the epic's project" do
    blocker_assignee = member.tap { |account| create(:project_membership, account:, project:) }
    outsider = member
    epic.update!(assignee: outsider)
    blocker = create(:ticket, organization:, project:, assignee: blocker_assignee)
    create(:ticket_dependency, organization:, ticket: child, blocker:)

    notify

    expect(notices(blocker_assignee).count).to eq(1)
    expect(Alerting::Notification.where(account: outsider)).to be_empty
  end

  it "keeps the notice in the notification center only when ticket notices are switched off" do
    create(:alerting_preference, account: cto, organization:, tickets_enabled: false)
    create(:ticket_question, :blocking, :from_agent, organization:, ticket: child)

    notify

    expect(notices(cto).count).to eq(1)
    expect(notices(cto, via: :email)).to be_empty
  end

  it "emails the notice when ticket notices are on" do
    create(:ticket_question, :blocking, :from_agent, organization:, ticket: child)

    notify

    expect(notices(cto, via: :email).count).to eq(1)
  end

  # CYRA-1512, CYRA-848 — an internal question never reaches a customer, not even in a notice about the epic.
  context "when a customer opened one of the children" do
    let(:customer) { member(role: :customer).tap { |account| create(:project_membership, account:, project:) } }

    def ask(ticket, body, *traits)
      create(:ticket_question, :blocking, *traits, organization:, ticket:, author: cto, body:)
    end

    it "sends an internal question on the customer's ticket to the technical lead only" do
      ask(child(reporter: customer), "Do we tell the customer?")

      notify

      expect(Alerting::Notification.where(account: customer)).to be_empty
      expect(notices(cto).sole.body).to include("Do we tell the customer?", cto.name)
    end

    it "keeps the shared question in the customer's notice and leaves the internal one out" do
      ask(child(reporter: customer), "Which browser?", :shared)
      ask(child(reporter: cto), "Do we tell the customer?")

      notify

      expect(notices(customer).sole.body).to include("Which browser?")
      expect(notices(customer).sole.body).not_to include("Do we tell the customer?")
      expect(notices(cto).sole.body).to include("Which browser?", "Do we tell the customer?")
    end

    it "does not write to the customer again when only the internal question changes" do
      ask(child(reporter: customer), "Which browser?", :shared)
      ours = child(reporter: cto)
      ask(ours, "Do we tell the customer?")
      notify
      ask(ours, "And when?")

      expect { notify }.not_to(change { notices(customer).count })
      expect(notices(cto).count).to eq(2)
    end
  end
end
