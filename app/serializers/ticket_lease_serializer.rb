# frozen_string_literal: true

# Who took charge of a ticket, for the CLI. The keys of the machines stay, with the value they always had on a
# person's lease: scripts already read this answer.
class TicketLeaseSerializer < ApplicationSerializer
  attributes :run_id
  %i[agent execution_phase profile_digest].each { |key| attribute(key) { nil } }
  attributes :expires_at
  %i[review_depth release].each { |key| attribute(key) { nil } }
  attribute(:command) { "continue" }
  attribute(:ticket) { |lease| lease.ticket.code }
  attribute(:host_id) { nil }
  attributes :account_id
  attribute(:held_by) { |lease| { kind: :account, id: lease.account_id, name: lease.account.name } }
end
