# frozen_string_literal: true

require "digest"

module Coworkers
  module Assignments
    # This preview is the whole decision. Recompute it from the locked records before accepting it.
    module Preview
      DEVICE = "local_mac"
      BUNDLE = "bundle_v1"
      FILES = "files_v1"
      CHECKS = [ BUNDLE, FILES ].freeze
      CHECK_LIMIT = 5.minutes

      def self.local?(proposal)
        proposal.kind_start_agent_work? && proposal.payload.key?("device")
      end

      def self.payload(run:, ticket:, version:, expires_at:, check: nil)
        attributes = {
          "device" => DEVICE, "destination" => "puckies", "execution_version" => version,
          "organization_id" => run.puck.organization_id, "account_id" => run.account_id,
          "run_id" => run.id, "puck_id" => run.puck_id, "project_id" => ticket.project_id,
          "ticket_code" => ticket.code, "ticket_id" => ticket.id, "ticket_title" => ticket.title,
          "status_id" => ticket.status_id, "expires_at" => expires_at, "content_version" => content_version(ticket),
          "token_limit" => Limits.tokens("task"), "runtime_seconds" => Limits.deadline("task").to_i,
          "claim_seconds" => Claim::TTL.to_i
        }
        return attributes if check.nil?
        return unless check == BUNDLE

        id = Device.macs.live.where(organization_id: run.puck.organization_id, account_id: run.account_id).pick(:id)
        return unless id

        attributes.merge("check" => BUNDLE, "check_device_id" => id, "check_seconds" => CHECK_LIMIT.to_i)
      end

      def self.receipt(proposal)
        proposal.payload.merge("proposal_id" => proposal.id)
      end

      def self.accepted?(proposal, submitted)
        Rails.env.local? && local?(proposal) && proposal.payload["destination"] == "puckies" &&
          proposal.payload["device"] == DEVICE && receipt(proposal).eql?(submitted)
      end

      def self.current?(proposal, ticket, version)
        run = proposal.coworkers_run
        return false unless Rails.env.local? && run && run.account_id == proposal.account_id && eligible?(run)

        if proposal.payload.key?("plan_id")
          return false if Coworkers.remote? || !Coworkers.available_to?(account: proposal.account, organization: proposal.organization)

          base = payload(run:, ticket:, version:, expires_at: proposal.payload["expires_at"], check: BUNDLE)
          return Plans::Terms.current?(proposal, base&.merge("check" => proposal.payload["check"]), ticket)
        end

        payload(run:, ticket:, version:, expires_at: proposal.payload["expires_at"], check: proposal.payload["check"]).eql?(proposal.payload)
      end

      def self.eligible?(run)
        run.kind == "chat" && run.puck.visibility == "personal" && run.puck.account_id == run.account_id &&
          run.parent_run_id.nil? && %w[web app].include?(run.channel)
      end

      # Use operational fields rather than updated_at, which also changes when routing or reserving.
      # The ticket is already locked. Only the digest leaves this process, never descriptions or comments.
      def self.content_version(ticket)
        fields = ticket.slice(:title, :description, :technical_analysis, :kind, :priority_id, :parent_id,
                              :milestone_id, :assignee_id, :reviewer_id, :weight, :due_at)
        platforms = ticket.ticket_platforms.reorder(:id).lock.pluck(:platform_id)
        criteria = ticket.acceptance_items.reorder(:id).lock.map { |item| [ item.position, item.to_payload ] }
        comments = ticket.comments.reorder(:id).lock.pluck(:id, :author_id, :body)
        Digest::SHA256.hexdigest(JSON.generate([ fields.as_json, platforms, criteria, comments, files(ticket) ]))
      end
      private_class_method :content_version

      # What the files are, without reading them. The mark on a PDF means nothing any more, but it is part of
      # the version stored in every proposal still waiting for an answer.
      def self.files(ticket)
        ticket.files_attachments.includes(:blob).sort_by { |file| [ file.created_at, file.id ] }.map do |file|
          blob = file.blob
          mark = "pdf-text-v1" if blob.content_type == "application/pdf"
          [ blob.filename.to_s, blob.content_type.to_s, blob.byte_size, blob.checksum.to_s, mark ].compact.join("\0")
        end.join("\n")
      end
      private_class_method :files
    end
  end
end
