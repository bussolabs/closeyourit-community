# frozen_string_literal: true

module Cli
  module V1
    class SubmissionsController < BaseController
      UUID_V4 = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i
      ERRORS = {
        403 => "You cannot submit to this project.",
        404 => "The ticket or project is unavailable.",
        409 => "This submission ID has already been used for different content.",
        422 => "Check the submission ID and the required fields."
      }.freeze

      def tickets
        key, title, description = params.values_at(:project_key, :title, :description)
        return reject_submission(422) unless key.is_a?(String) && title.is_a?(String) &&
                                             (description.nil? || description.is_a?(String))

        project = visible_projects.find_by(key: key.upcase)
        return reject_submission(404) unless project

        deliver([ key, title, description ]) do
          Ticketing::CreateTicket.call(
            organization: Current.organization, reporter: Current.account, true_actor: Current.account,
            params: { project_id: project.id, title:, description:,
                      status_id: Ticketing::FormOptions.default_status_id(Current.organization),
                      priority_id: Ticketing::FormOptions.default_priority_id(Current.organization) },
            origin: :cli,
            use_project_owner: Current.account.human?
          )
        end
      end

      def comments
        ref, body = params.values_at(:ticket, :body)
        return reject_submission(422) unless ref.is_a?(String) && body.is_a?(String)

        ticket = find_visible_ticket(ref)
        return reject_submission(404) unless ticket

        deliver([ ref, body ]) do
          Ticketing::AddComment.call(ticket:, author: Current.account, params: { body: })
        end
      end

      private

      def deliver(fields, &)
        return reject_submission(422) unless UUID_V4.match?(params[:uuid])

        fingerprint = Digest::SHA256.hexdigest([ action_name, *fields ].to_json)
        receipt = Ticketing::Submission.deliver(
          account: Current.account, organization: Current.organization,
          request_id: params[:uuid], fingerprint:, &
        )
        unless receipt.is_a?(Ticketing::Submission)
          return reject_submission(receipt.error.code.start_with?("R403") ? 403 : 422)
        end
        return reject_submission(409) unless receipt.fingerprint == fingerprint

        render_created({ id: receipt.resource_id })
      end

      def reject_submission(status)
        render_error("R#{status}-SUBMISSION-001", ERRORS.fetch(status), status:)
      end
    end
  end
end
