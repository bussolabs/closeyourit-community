# frozen_string_literal: true

module Coworkers
  module Knowledge
    # Legacy prompts stay private to a person. Delegated work gets the named request only.
    module LocalPrompt
      def self.prepare(puck:, account:, parent:, scope:, kind:, input:, thread:)
        raise ActiveRecord::RecordNotFound unless puck.team? || puck.account_id == account.id
        raise ActiveRecord::RecordNotFound if parent && puck.team?

        scope["knowledge_member_id"] = Connections::CoworkerMembership.internal(puck.organization).where(account:).pick(:id)
        scope["knowledge_parent_id"] = parent&.id
        isolated = parent || puck.team? || !scope["knowledge_member_id"]
        puck.context_for(kind, input, scope:, thread: parent ? nil : thread, privacy: isolated ? :isolated : :personal)
      end

      def self.read(run)
        ApplicationRecord.uncached do
          current = Run.includes(:account, :puck).find_by(id: run.id, puck_id: run.puck_id, account_id: run.account_id)
          return unless current&.active? && valid?(current, current.requester, current.puck.organization, 0)
          return unless memory_current?(current)

          current.context
        end
      end

      def self.valid?(run, actor, organization, depth)
        return false if depth > Tools::MAX_DEPTH || run.stop_requested? || run.puck.team_role? || run.requester != actor
        return false if run.puck.organization_id != organization.id || run.scope["listed"] != true
        return false if run.parent_run_id != run.scope["knowledge_parent_id"] || !run.scope["knowledge_member_id"]
        return false unless Connections::CoworkerMembership.internal(organization).exists?(id: run.scope["knowledge_member_id"], account: actor)

        return false unless visible_to?(run, actor)
        return true unless run.parent_run_id

        parent = run.parent_run
        parent && Scope.within(run.scope, parent.scope) == run.scope && valid?(parent, actor, organization, depth + 1)
      end

      def self.visible_to?(run, actor)
        snapshot = Scope.snapshot(run)
        return false if snapshot.reduced?

        run.puck.team? ? snapshot.project_ids.include?(run.puck.project_id) : run.puck.account_id == actor.id
      end

      def self.memory_current?(run)
        context = run.context
        return false unless context["mode"] == run.kind && context["memoryRevision"] == run.puck.lock_version
        if run.parent_run_id || run.puck.team?
          return false if run.parent_run_id && (context["thread"] || context["request"] != run.input)

          return context.values_at("approvedMemory", "learnedMemory", "history", "activeTasks").all?(&:blank?)
        end

        return false unless context["approvedMemory"] == run.puck.memory

        current = run.puck.learned_memory(Array(run.scope["project_ids"]), personal_scope: run.scope)
        (Array(context["learnedMemory"]) - current).empty?
      end

      def self.visible?(run, scope)
        source = run.scope
        # A deleted parent nullifies the foreign key but never makes its handoff personal.
        return false if source["knowledge_parent_id"] != run.parent_run_id || !source["knowledge_member_id"]

        source["listed"] == true && (!source["full_access"] || scope["full_access"]) &&
          (Array(source["project_ids"]) - Array(scope["project_ids"])).empty? &&
          (Array(source["group_ids"]) - Array(scope["group_ids"])).empty? &&
          source["knowledge_member_id"] == scope["knowledge_member_id"]
      end

      private_class_method :valid?, :visible_to?, :memory_current?
    end
  end
end
