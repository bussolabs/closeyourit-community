# frozen_string_literal: true

require "rails_helper"

# CYRA-1512 — no machine works for the server from outside any more. One switched on again, or a CLI installed
# before that day, finds nothing at these addresses, whatever token it shows.
RSpec.describe "The closed addresses of the machines", type: :routing do
  it "has no address where a machine registers, asks for work or delivers it" do
    aggregate_failures do
      [
        { post: "/api/v1/hosts" }, { get: "/api/v1/limits" },
        { get: "/api/v1/ticket_queue" }, { post: "/api/v1/ticket_queue/claims" },
        { post: "/api/v1/ticket_queue/next_claim" }, { post: "/api/v1/ticket_queue/deferrals" },
        { post: "/api/v1/leases" }, { post: "/api/v1/leases/CYRA-1/renew" }, { post: "/api/v1/leases/CYRA-1/release" },
        { put: "/api/v1/agent_attempts/1/result" }, { post: "/api/v1/agent_attempts/1/failure" },
        { post: "/api/v1/agent_attempts/1/conversation" },
        { get: "/api/v1/agent_host/workspace_manifest" }, { get: "/api/v1/agent_host/skill_manifest" },
        { get: "/api/v1/agent_host/skill_release" }, { post: "/api/v1/agent_host/github_token" },
        { get: "/api/v1/agent_host/supporter_round" }, { post: "/api/v1/agent_host/supporter_rounds/1/answer" },
        { get: "/api/v1/agent_host/supporter_plan" }, { post: "/api/v1/agent_host/supporter_plans/1/verdict" },
        { get: "/api/v1/agent_host/supporter_consult" }, { post: "/api/v1/agent_host/supporter_consults/1/verdict" },
        { get: "/api/v1/agent_host/council_slice" }, { post: "/api/v1/agent_host/council_slices/1/result" }
      ].each { |address| expect(address).not_to be_routable }
    end
  end

  it "has no command left to manage them" do
    aggregate_failures do
      [
        { get: "/cli/v1/agents/tokens" }, { post: "/cli/v1/agents/tokens" }, { delete: "/cli/v1/agents/tokens/1" },
        { get: "/cli/v1/agents/skill_bundle" }, { put: "/cli/v1/agents/skill_bundle" },
        { get: "/cli/v1/agents/skill_releases" }, { get: "/cli/v1/agents/skill_release" },
        { put: "/cli/v1/agents/skill_release_pin" }, { delete: "/cli/v1/agents/skill_release_pin" },
        { get: "/cli/v1/agents/conversations" }, { get: "/cli/v1/agents/conversations/1" },
        { get: "/cli/v1/projects/1/tickets/1/clarifications" }, { get: "/cli/v1/projects/1/tickets/1/work_context" }
      ].each { |address| expect(address).not_to be_routable }
    end
  end

  # They look alike, and they belong to the monitoring of servers, clusters and scheduled jobs.
  it "keeps the addresses of the probes and of the scheduled jobs" do
    aggregate_failures do
      [
        { post: "/api/v1/servers/samples" }, { post: "/api/v1/servers/action_claims" }, { patch: "/api/v1/servers/actions/1" },
        { post: "/api/v1/clusters/snapshots" }, { post: "/api/v1/projects/1/crons/nightly/check_in" }
      ].each { |address| expect(address).to be_routable }
    end
  end
end
