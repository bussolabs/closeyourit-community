# frozen_string_literal: true

module Assistant
  module Proposals
    # A committed reservation fences every result; no remote error proves absence of side effects.
    # The caller holds the proposal lock only during reserve (CYRA-1263).
    class ExternalConfirmation
      def initialize(proposal)
        @proposal = proposal
      end

      def reserve
        run = @proposal.coworkers_run
        @connection = run&.puck&.connections&.find_by(id: @proposal.payload["connection_id"])
        allowed = @connection && (@connection.write? || @connection.tools.any? { |tool| tool["name"] == @proposal.payload["tool"] && tool["read_only"] })
        unless allowed && run.requester.id == @proposal.account_id && Coworkers::Apps.reachable?(run)
          @proposal.update!(status: :failed, error_code: "R404-PROPOSAL-001")
          return error("R404-PROPOSAL-001", :not_visible)
        end

        @token = SecureRandom.uuid
        @proposal.update!(status: :running, execution_started_at: Time.current, execution_token: @token, error_code: nil)
        Result.ok(@proposal)
      end

      def execute
        payload = @proposal.payload
        outcome = Coworkers::Mcp.call_tool(@connection, payload["tool"], payload["arguments"] || {})
        return settle(:uncertain, "R502-PROPOSAL-001", outcome[:text]) if outcome[:error]

        settle(:confirmed, nil, outcome[:text])
      rescue Coworkers::Mcp::Error
        settle(:uncertain, "R504-PROPOSAL-001")
      rescue StandardError
        settle(:uncertain, "R504-PROPOSAL-001")
        raise
      end

      private

      def settle(status, code, text = nil)
        @proposal.with_lock do
          return error("R409-PROPOSAL-001", :not_confirmable) unless @proposal.status_running? && @proposal.execution_token == @token

          @proposal.update!(status: status, error_code: code,
                            payload: @proposal.payload.merge("result" => text.to_s.first(2000)),
                            confirmed_at: status == :confirmed ? Time.current : nil)
        end
        code ? error(code, :failed_external) : Result.ok(@proposal)
      end

      def error(code, key)
        Result.err(AppError.new(I18n.t("member.assistant.proposals.errors.#{key}"), code: code,
                                status: code.start_with?("R409") ? :conflict : :unprocessable_content))
      end
    end
  end
end
