# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261231220000_let_tickets_live_without_the_engine")

# The agents_* tables stay one release longer than their models (CYRA-1512). Rows go in by SQL, so nothing
# here needs an engine class: this file leaves together with the tables.
RSpec.describe LetTicketsLiveWithoutTheEngine do
  let(:connection) { ApplicationRecord.connection }
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:repository) { create(:github_repository, project:) }
  let(:ticket) { create(:ticket, organization:, project:) }

  def insert(table, **values)
    row = { id: SecureRandom.uuid, created_at: Time.current, updated_at: Time.current, **values }
    literals = row.values.map { |value| connection.quote(value) }
    connection.execute("INSERT INTO #{table} (#{row.keys.join(', ')}) VALUES (#{literals.join(', ')})")
    row.fetch(:id)
  end

  def row(table, id) = connection.select_one("SELECT * FROM #{table} WHERE id = #{connection.quote(id)}")

  # PostgreSQL checks again every foreign key of a row written by the current transaction, which never happens
  # to a row of production: these examples commit theirs.
  describe "deleting what the engine's rows point at" do
    self.use_transactional_tests = false

    let(:machine) { create(:account, :service) }
    let(:host) do
      insert("agents_hosts", organization_id: organization.id, service_account_id: machine.id, hostname: "mac-mini",
                             fingerprint: "mac-mini", arch: "arm64", platform: "darwin")
    end
    let(:workflow) { insert("agents_workflows", ticket_id: ticket.id) }
    let(:attempt) do
      insert("agents_attempts", workflow_id: workflow, organization_id: organization.id, host_id: host,
                                service_account_id: machine.id, phase: "autopilot", runtime: "claude",
                                external_run_id: "run-1", idempotency_key: "key-1", started_at: Time.current)
    end
    let(:plan) do
      insert("agents_plans", workflow_id: workflow, attempt_id: attempt, version: 1, technical_analysis: "The plan",
                             ticket_snapshot_digest: "digest")
    end
    let(:candidate) do
      insert("agents_delivery_candidates", workflow_id: workflow, attempt_id: attempt, repository_id: repository.id,
                                           repository_full_name: repository.full_name, number: 1)
    end
    let(:release) do
      insert("agents_release_assignments", workflow_id: workflow, ticket_id: ticket.id, version: "1.0.0",
                                           github_repository_id: repository.id, execution_phase: "closer_staging")
    end

    let(:probe) { insert("agents_workflow_probes", workflow_id: workflow, kind: "production", bound_at: Time.current) }
    let(:pin) do
      skills = insert("agents_skill_releases", version: "1.0.0", url: "https://example.com/skills.tgz",
                                               sha256: "a" * 64, published_at: Time.current)
      insert("agents_skill_release_pins", organization_id: organization.id, skill_release_id: skills)
    end

    before do
      insert("agents_clarifications", workflow_id: workflow, attempt_id: attempt)
      connection.execute(<<~SQL.squish)
        UPDATE agents_workflows SET frozen_plan_id = #{connection.quote(plan)}, review_candidate_id = #{connection.quote(candidate)}
        WHERE id = #{connection.quote(workflow)}
      SQL
      [ probe, release, pin ]
    end

    after { connection.execute("TRUNCATE accounts, organizations, agents_skill_releases CASCADE") }

    it "deletes the ticket with its workflow, and keeps the version number given to it" do
      expect(ticket.reload.destroy).to be_truthy

      expect(row("agents_workflows", workflow)).to be_nil
      expect(row("agents_attempts", attempt)).to be_nil
      expect(row("agents_plans", plan)).to be_nil
      expect(row("agents_delivery_candidates", candidate)).to be_nil
      expect(row("agents_workflow_probes", probe)).to be_nil
      expect(row("agents_release_assignments", release)).to include("version" => "1.0.0", "ticket_id" => nil, "workflow_id" => nil)
    end

    it "deletes the repository when a project leaves GitHub, and keeps the delivered candidate" do
      expect(repository.reload.destroy).to be_truthy

      expect(row("agents_delivery_candidates", candidate)).to include("workflow_id" => workflow, "repository_id" => nil)
      expect(row("agents_release_assignments", release)).to be_nil
    end

    it "deletes the installation when an organization leaves GitHub" do
      expect(organization.reload.github_installation.destroy).to be_truthy

      expect(Github::Repository.exists?(repository.id)).to be(false)
      expect(row("agents_delivery_candidates", candidate)).to include("workflow_id" => workflow)
    end

    it "deletes the project" do
      expect(Projects::Destroy.call(project: project.reload)).to be_ok

      expect(Projects::Project.exists?(project.id)).to be(false)
      expect(row("agents_workflows", workflow)).to be_nil
    end

    it "moves the project to another organization, with the run still open" do
      destination = create(:organization)
      owner = create(:account)
      [ organization, destination ].each { |place| create(:membership, account: owner, organization: place, role: :owner) }
      ticket.update_columns(assignee_id: nil, reviewer_id: owner.id)
      move = create(:project_move, subject: project, destination_organization: destination, requested_by: owner)

      expect(Projects::Moves::Execute.call(move:)).to be_ok

      expect(project.reload.organization).to eq(destination)
      expect(Github::Repository.exists?(repository.id)).to be(false)
      expect(row("agents_attempts", attempt)).to include("organization_id" => destination.id)
      expect(row("agents_delivery_candidates", candidate)).to include("workflow_id" => workflow, "repository_id" => nil)
      expect(row("agents_release_assignments", release)).to be_nil
    end

    it "deletes the organization" do
      expect(organization.reload.destroy).to be_truthy

      expect(Organizations::Organization.exists?(organization.id)).to be(false)
      expect(row("agents_hosts", host)).to be_nil
      expect(row("agents_skill_release_pins", pin)).to be_nil
    end

    it "deletes the machine's service account, and keeps what it did" do
      expect(machine.reload.destroy).to be_truthy

      expect(row("agents_attempts", attempt)).to include("workflow_id" => workflow, "service_account_id" => nil)
    end
  end

  describe "the tables somebody else is using" do
    let(:migration) { described_class.new }

    before { allow(migration).to receive(:sleep) }

    it "never makes a page wait longer than the limit" do
      limit = nil
      migration.send(:stepping_aside) { limit = connection.select_value("SHOW lock_timeout") }

      expect(limit).to eq(described_class::LOCK_TIMEOUT)
    end

    it "steps aside and tries again" do
      tries = 0
      migration.send(:stepping_aside) do
        tries += 1
        raise ActiveRecord::LockWaitTimeout, "busy" if tries == 1
        raise ActiveRecord::Deadlocked, "busy" if tries == 2
      end

      expect(tries).to eq(3)
      expect(migration).to have_received(:sleep).twice
    end

    it "gives up after the last try, and leaves the release to fail" do
      stub_const("#{described_class}::TRIES", 2)

      expect { migration.send(:stepping_aside) { raise ActiveRecord::LockWaitTimeout, "busy" } }
        .to raise_error(ActiveRecord::LockWaitTimeout)
      expect(migration).to have_received(:sleep).once
    end
  end

  describe "the rows that name an engine class" do
    def repoint = ActiveRecord::Migration.suppress_messages { described_class.new.send(:point_subjects_at_records_that_load) }

    def naming(subject_type, subject_id, record = create(:alerting_notification, organization:, subject: ticket))
      record.update_columns(subject_type:, subject_id:)
      record
    end

    it "points a workflow's notification at its ticket" do
      record = naming("Agents::Workflow", insert("agents_workflows", ticket_id: ticket.id))

      repoint

      expect(record.reload.subject).to eq(ticket)
    end

    it "points a machine's notification, and one whose workflow is gone, at the organization" do
      machine = naming("Agents::Host", SecureRandom.uuid)
      orphan = naming("Agents::Workflow", SecureRandom.uuid)

      repoint

      expect([ machine.reload.subject, orphan.reload.subject ]).to all(eq(organization))
    end

    it "does the same for Slack messages and for the activity log" do
      message = naming("Agents::Workflow", insert("agents_workflows", ticket_id: ticket.id),
                       create(:alerting_slack_message, organization:))
      event = naming("Agents::Host", SecureRandom.uuid,
                     Activity::Event.create!(organization:, subject: project, action: "updated"))

      repoint

      expect(message.reload.subject).to eq(ticket)
      expect(event.reload.subject).to eq(organization)
    end

    it "leaves every other subject alone" do
      record = create(:alerting_notification, organization:, subject: ticket)

      expect { repoint }.not_to change { record.reload.attributes }
    end
  end

  # The release proof leaves the settings with the engine, its column one release later: the value of a
  # repository that had one must not refuse the next change of its environments or of its package.
  describe "a repository that had a release proof" do
    let(:production) { create(:environment, organization:) }

    it "can change its production environment" do
      repository.update_columns(production_environment_id: production.id)
      store_old_values(repository, release_probe: 0)

      expect { repository.update_columns(production_environment_id: nil) }.not_to raise_error
    end

    it "can clear its package" do
      store_old_values(repository, registry: 0, package_name: "closeyourit")
      store_old_values(repository, release_probe: 1)

      expect { store_old_values(repository, registry: nil, package_name: nil) }.not_to raise_error
    end
  end

  # An assessment parked while the AI was away is run again every hour, and its job no longer exists.
  describe "the parked assessments" do
    def parked(job_class)
      Ai::WorkItem.create!(identity: job_class, job_id: SecureRandom.uuid, state: "retrying", payload: { "job_class" => job_class })
    end

    it "deletes them and nothing else" do
      assessment = parked("Ticketing::EvaluateAgentEligibilityJob")
      note = parked("Wikitech::GenerateJob")

      ActiveRecord::Migration.suppress_messages { described_class.new.send(:delete_parked_assessments) }

      expect(Ai::WorkItem.where(id: [ assessment.id, note.id ])).to contain_exactly(note)
    end
  end

  describe "the permissions over the machines" do
    it "deletes the rows of agents.view and agents.manage and nothing else" do
      role = create(:role, organization:)
      account = create(:account)
      %w[agents.view agents.manage tickets.edit].each do |permission_key|
        insert("authorization_role_permissions", role_id: role.id, permission_key:)
        insert("authorization_account_permissions", account_id: account.id, organization_id: organization.id,
                                                    permission_key:, effect: 1)
      end

      ActiveRecord::Migration.suppress_messages { described_class.new.send(:delete_engine_permissions) }

      expect(Authorization::RolePermission.where(role:).pluck(:permission_key)).to eq(%w[tickets.edit])
      expect(Authorization::AccountPermission.where(account:).pluck(:permission_key)).to eq(%w[tickets.edit])
    end
  end
end
