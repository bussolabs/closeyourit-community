# frozen_string_literal: true

module Ticketing
  module Github
    # CYRA-1136 — the open review threads of the ticket's open pull request, read from GitHub now: the
    # page shows the real state of the discussion, never a copy. No open pull request → an empty list;
    # GitHub not answering → R502-GITHUB-013, which the panel shows without breaking the page.
    class ReviewThreads < ApplicationService
      Reading = Data.define(:pull_request, :threads)

      def initialize(ticket:, client: ::Github::Client.new)
        @ticket = ticket
        @client = client
      end

      def call
        pull_request = open_pull_request
        return Result.ok(Reading.new(pull_request: nil, threads: [])) if pull_request.nil?

        threads = @client.review_threads(pull_request.repository.github_installation_id,
                                         pull_request.repository.full_name, pull_request.number)
        Result.ok(Reading.new(pull_request:, threads: threads.reject { it[:resolved] }))
      rescue ::Github::Client::Error => e
        Rails.logger.warn("Ticketing::Github::ReviewThreads: ticket=#{@ticket.id} #{e.code}")
        Result.err(AppError.new(I18n.t("member.tickets.github.review_threads.unreachable"),
                                code: "R502-GITHUB-013", status: :bad_gateway))
      end

      private

      def open_pull_request
        @ticket.github_pull_requests.state_open.includes(repository: :installation)
               .order(created_at: :desc).first
      end
    end
  end
end
