# frozen_string_literal: true

module Coworkers
  module Plans
    module Terms
      FILES = Assignments::Preview::FILES
      BUNDLE = Assignments::Preview::BUNDLE
      STOPS = %w[revocation deadline access_loss].freeze
      COMPONENT = /\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z/
      LIMITS = %w[token_limit runtime_seconds claim_seconds check_seconds expires_at content_version].freeze

      def self.scope(check:, folder: nil, writes: [])
        return unless writes.is_a?(Array)

        if check == BUNDLE && folder.nil? && writes.empty?
          { "check" => BUNDLE, "folders" => [ "Contents" ], "operations" => [ "read" ], "writes" => [],
            "proofs" => [ BUNDLE ], "stop_conditions" => STOPS }
        elsif check == FILES && valid_paths?(folder, writes)
          { "check" => FILES, "folders" => [ folder ], "operations" => %w[read write], "writes" => writes.sort,
            "proofs" => %w[file_diff tests], "stop_conditions" => STOPS + [ "scope_change" ] }
        end
      end

      def self.valid_paths?(folder, writes)
        return false unless writes.size.between?(1, 10)
        return false unless [ folder, *writes ].all? do |path|
          path.is_a?(String) && path.ascii_only? && path.bytesize.between?(1, 240) &&
            path.split("/", -1).all? { |part| COMPONENT.match?(part) && !part.end_with?(".") }
        end

        names = writes.map(&:downcase)
        writes.all? { |name| name.start_with?("#{folder}/") } && names.uniq.size == names.size &&
          names.none? { |first| names.any? { |other| other.start_with?("#{first}/") } }
      end

      def self.build(ticket:, run:, payload:, scope:)
        labels = { "objective" => ticket.title, "ticket_code" => ticket.code, "project" => ticket.project.name, "role" => run.puck.name }
        return unless labels.values.all? { |s| s.is_a?(String) && s.present? && s.length <= 1024 && !s.match?(/[\p{Cc}\p{Cf}]/) }

        labels.merge(payload.slice(*LIMITS)).merge(scope)
      end

      # Name the decision, version, actor, device, ceiling and all presented fields, independently of JSONB key order.
      def self.fingerprint(branch, base)
        Digest::SHA256.hexdigest(JSON.generate([ branch.id, branch.version, branch.proposal_id, base.sort, branch.terms.sort ]))
      end

      def self.current?(proposal, base, ticket)
        payload = proposal.payload
        branch = PlanBranch.find_by(proposal_id: proposal.id)
        return false unless branch && branch.status == "approved" && base && same_context?(branch, base, ticket)

        expected = base.merge("plan_id" => branch.id, "plan_digest" => branch.fingerprint)
        return false unless payload == expected && fingerprint(branch, base) == branch.fingerprint

        terms = branch.terms
        return false unless terms["check"] == base["check"] && terms["folders"].is_a?(Array) && terms["folders"].length == 1

        folder = terms["folders"].first if terms["check"] == FILES
        limits = scope(check: terms["check"], folder:, writes: terms["writes"])
        return false unless limits

        if terms.key?("mandate")
          path = Delegations::Mandate.fields_for(proposal, ticket, terms["mandate"])
          return false unless path

          limits.merge!(path)
        end
        terms.except("changes") == build(ticket:, run: proposal.coworkers_run, payload:, scope: limits)
      end

      def self.same_context?(branch, base, ticket)
        branch.device_id == base["check_device_id"] && branch.run_id == base["run_id"] &&
          branch.account_id == base["account_id"] && branch.organization_id == base["organization_id"] &&
          branch.project_id == ticket.project_id && branch.ticket_id == ticket.id &&
          branch.expires_at.utc.iso8601(6) == base["expires_at"]
      end
      private_class_method :same_context?
    end
  end
end
