# frozen_string_literal: true

RSpec.shared_context "local plan operator" do
  let(:organization) { create(:organization) }
  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password:, password_confirmation: password) }
  let!(:membership) { create(:membership, organization:, account:, role: :owner) }
  let(:project) { create(:project, organization:) }
  let!(:ticket) { work }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review") }
  let!(:run) do
    puck.runs.create!(kind: "chat", status: "completed", input: "Private", account:,
                      scope: Coworkers::Scope.capture(account:, organization:, puck:))
  end
  let(:secret) { SecureRandom.hex(32) }
  let!(:device) { Coworkers::MacPairing.new(account:, organization:, token: secret).pair(confirmed: true).value.device }
  let(:attempt) { SecureRandom.uuid }
  let(:documents) { { check: "files_v1", folder: "docs", writes: [ "docs/guide.md", "docs/faq.md" ] } }
  let(:operator) { { organization:, account:, device_id: device.id } }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def work = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

  def prepare(item = ticket, **options)
    Coworkers::Plans::Prepare.call(**operator, run_id: run.id, ticket_id: item.id, check: "bundle_v1", **options)
  end

  def selection(*plans) = plans.map { |plan| plan.slice("id", "version", "digest") }

  def decide(*plans, decision: "approve", source: "web", **options)
    Coworkers::Plans::Decide.call(**operator, decision:, plans: selection(*plans), source:, **options)
  end

  def branch(item = ticket)
    Coworkers::PlanBranch.where(ticket_id: item.id).order(version: :desc).first!
  end

  def assignment(item = ticket) = Coworkers::Assignment.where(ticket_id: item.id).sole

  def dispatch(operation, item = ticket, **extra)
    entry = assignment(item)
    fields = { assignment_id: entry.id, version: entry.version, attempt_id: attempt }
    Coworkers::Device.transaction do
      mac = Coworkers::Device.macs.live.lock.find(device.id)
      Coworkers::Assignments::Dispatch.call(device: mac, operation:, input: fields.merge(extra).stringify_keys)
    end
  end
end
