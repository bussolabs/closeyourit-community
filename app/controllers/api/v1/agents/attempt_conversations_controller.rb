# frozen_string_literal: true

module Api
  module V1
    module Agents
      class AttemptConversationsController < Api::BaseController
        include AutomatorAuthentication

        before_action :authenticate_automator_host!

        def create
          limit = ::Agents::AttemptConversation::MAX_BYTES
          if request.content_length.to_i > limit || request.raw_post.bytesize > limit
            return render_error("R413-CONV-001", "Conversation too large", status: :content_too_large)
          end

          attempt = ::Agents::Attempt.where(organization: Current.organization).find(params[:agent_attempt_id])
          result = ::Agents::Conversations::Record.call(host: Current.agent_host, attempt:, payload: request.request_parameters)
          return render_error(result.error.code, result.error.message, status: result.error.status) if result.err?

          render_ok(result.value)
        rescue ActiveRecord::RecordNotFound
          render_error("R404-ATTEMPT-001", "Attempt not found", status: :not_found)
        end
      end
    end
  end
end
