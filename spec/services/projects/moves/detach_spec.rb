# frozen_string_literal: true

require "rails_helper"

RSpec.describe Projects::Moves::Detach do
  let(:source) { create(:organization) }
  let(:project) { create(:project, organization: source) }
  let(:subject_) { Projects::Moves::Subject.new(project) }

  it "has a predicate that runs for every detached and lookup table of the registry" do
    tables = Projects::Moves::Registry::DETACH.keys | Projects::Moves::Registry::LOOKUPS.keys

    tables.each do |table|
      expect(described_class.predicate(table)).to be_present, "no predicate for #{table}"
      expect { described_class.scope(table, subject_).count }.not_to raise_error
    end
  end

  it "deletes the host exclusions of the deleted alerting rules first" do
    rule = create(:alerting_rule, :scoped, organization: source, project:)
    exclusion = Alerting::RuleHostExclusion.create!(rule:, host: create(:server_host, organization: source))
    kept = create(:alerting_rule, :scoped, organization: source)

    described_class.apply!(subject_)

    expect(Alerting::Rule.exists?(rule.id)).to be(false)
    expect(Alerting::RuleHostExclusion.exists?(exclusion.id)).to be(false)
    expect(Alerting::Rule.exists?(kept.id)).to be(true)
  end

  it "prepares overlapping notifications from all moved rules in a single batch" do
    other = create(:project, organization: source)
    account = create(:account)
    notifications = create_list(:alerting_rule, 3, organization: source, project:).map do |rule|
      create(:alerting_notification, organization: source, project: other, account:, rule:, dedup_key: "shared")
    end

    expect(Alerting::Notification).to receive(:prepare_detachment!).once.and_call_original
    described_class.apply!(subject_)

    expect(notifications.map { _1.reload.rule_id }).to all(be_nil)
    expect(notifications.map(&:dedup_key).uniq.size).to eq(3)
  end

  # CYRA-1213 — a general rule already deleted left its notification detached with the same key the project
  # rule wrote. Deleting the rules first made the database detach the project one too, and the two collided.
  it "deletes the moved project's notifications and keeps the other projects' ones" do
    account = create(:account)
    other_project = create(:project, organization: source)
    key = "#{account.id}:in_app:error_new:same-group:5666666"
    notify = ->(**attrs) { create(:alerting_notification, organization: source, account:, dedup_key: key, **attrs) }
    project_rule = create(:alerting_rule, organization: source, project:)
    kept_rule = create(:alerting_rule, organization: source)
    detached = notify.call(project: other_project, rule: nil)
    kept = notify.call(project: other_project, rule: kept_rule)
    crossing = create(:alerting_notification, organization: source, account:, project: other_project,
                                             rule: project_rule, dedup_key: key)
    snapshots = [ detached, kept, crossing ].map { _1.attributes.except("rule_id", "dedup_key") }
    moved = [ create(:alerting_notification, organization: source, project:, rule: project_rule),
              create(:alerting_notification, organization: source, project:) ]

    expect { described_class.apply!(subject_) }.not_to raise_error

    expect(Alerting::Rule.exists?(project_rule.id)).to be(false)
    expect(Alerting::Notification.where(id: moved.map(&:id))).to be_empty
    expect(Alerting::Notification.where(project: other_project)).to contain_exactly(detached, kept, crossing)
    expect([ detached, kept, crossing ].map { _1.reload.attributes.except("rule_id", "dedup_key") }).to eq(snapshots)
  end

  it "sets the nullified links to NULL and leaves other rows alone" do
    host = create(:agent_host, organization: source)
    host.update_columns(heartbeat_project_id: project.id)
    other = create(:agent_host, organization: source)
    other.update_columns(heartbeat_project_id: create(:project, organization: source).id)

    described_class.apply!(subject_)

    expect(host.reload.heartbeat_project_id).to be_nil
    expect(other.reload.heartbeat_project_id).not_to be_nil
  end

  it "counts only rows that still hold a nullified link" do
    create(:knowledge_sample_question, project:, knowledge_page_id: nil)

    expect(described_class.scope("knowledge_sample_questions", subject_).count).to eq(1)
    expect(described_class.affected("knowledge_sample_questions", subject_).count).to eq(0)
  end

  it "deletes a reference from the moved chat to a ticket the source keeps when the project has no tickets" do
    conversation = create(:chat_conversation, organization: source, contextable: project)
    message = create(:chat_message, conversation:)
    kept_ticket = create(:ticket, project: create(:project, organization: source))
    reference = create(:chat_message_reference, message:, referable: kept_ticket)

    described_class.apply!(subject_)

    expect(Chat::MessageReference.exists?(reference.id)).to be(false)
  end
end
