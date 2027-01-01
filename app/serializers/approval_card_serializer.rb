# frozen_string_literal: true

# One approvals card for the CLI (`cyi approvals show`, CYRA-1184): what the web decision panel shows,
# as text. A Home::Approvals::Detail::Card; never carries a secret value (only name and intent).
class ApprovalCardSerializer < ApplicationSerializer
  attributes :key, :kind

  attribute(:decisions) { |card| card.decisions.map(&:to_s) }
  attribute(:path) { |card| Rails.application.routes.url_helpers.member_home_approvals_item_path(kind: card.kind, id: card.id) }
  attribute(:project) { |card| card.project && { key: card.project.key, name: card.project.name } }

  attribute(:ticket) do |card|
    ticket = card.ticket
    ticket && { id: ticket.id, code: ticket.code, title: ticket.title, description: ticket.description,
                technical_analysis: ticket.technical_analysis, status: ticket.status&.label }
  end

  attribute(:report) do |card|
    report = card.report
    report && { version: report.version, author: report.author_name, body: report.body, created_at: report.created_at }
  end

  attribute(:secret_change) do |card|
    next nil unless card.kind == "secret_change"

    change = card.record
    { action: change.action, name: change.name, environment: change.environment&.label,
      project: change.project&.name, requested_by: change.requested_by&.name, reason: change.reason }
  end
end
