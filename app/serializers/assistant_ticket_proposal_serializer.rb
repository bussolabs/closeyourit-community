# frozen_string_literal: true

class AssistantTicketProposalSerializer < ApplicationSerializer
  attributes :id, :kind, :status, :error_code
  attribute(:title) { |proposal| proposal.payload["title"] }
  attribute(:body) { |proposal| proposal.payload["description"] }
  attribute(:result_code) { |proposal| params[:codes]&.fetch(proposal.result_id, nil) }

  def self.cards(messages)
    replies = messages.select { |message| message.role_assistant? && message.status_complete? }

    records = replies.flat_map(&:proposals).select do |proposal|
      proposal.kind_create_ticket? && proposal.account_id == Current.account.id &&
        proposal.organization_id == Current.organization.id
    end
    return {} if records.empty?

    projects = Authorization::VisibleScope.new(account: Current.account, organization: Current.organization).projects
    ids = projects.where(id: records.map { |record| record.payload["project_id"] }).pluck(:id)
    records = records.select { |record| ids.include?(record.payload["project_id"]) }
    tickets = Ticketing::Ticket.includes(:project).where(id: records.filter_map(&:result_id), project_id: ids)
    codes = tickets.index_by(&:id).transform_values(&:code)
    records.group_by(&:message_id).transform_values do |group|
      new(group, params: { codes: codes }).serializable_hash
    end
  end
end
