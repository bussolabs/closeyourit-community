module Coworkers
  # The visible scope of a run, frozen when it is queued and narrowed to today's access on every
  # tool call: revocations apply, later grants never widen it (CYRA-1009, CYRA-812).
  module Scope
    # Keep the original single project and parent ceiling. New roles require a project and mandate (CYRA-1023, CYRA-1024, CYRA-1481).
    def self.capture(account:, organization:, puck: nil, parent: nil, project_id: nil, mandate: nil)
      if puck&.team_role?
        return Teams::Scope.capture(account:, organization:, puck:, parent:, project_id:, mandate:)
      end
      if parent&.puck&.team_role?
        return { "listed" => true, "project_ids" => [], "group_ids" => [], "full_access" => false }
      end

      snapshot = Authorization::ScopeSnapshot.capture(account: account, organization: organization)
      snapshot = snapshot.only_project(puck.project_id) if puck&.team?
      stored = { "project_ids" => snapshot.project_ids, "group_ids" => snapshot.group_ids,
                 "full_access" => snapshot.full_access, "listed" => true }
      parent ? within(stored, parent.scope) : stored
    end

    def self.within(stored, ceiling)
      stored.merge("project_ids" => stored["project_ids"] & Array(ceiling["project_ids"]),
                   "group_ids" => stored["group_ids"] & Array(ceiling["group_ids"]),
                   "full_access" => stored["full_access"] && ceiling["full_access"].present?)
    end

    def self.snapshot(run)
      return Teams::Scope.snapshot(run) if run.puck.team_role?

      stored = run.scope
      snapshot = Authorization::ScopeSnapshot.frozen(project_ids: stored["project_ids"], group_ids: stored["group_ids"],
                                                     full_access: stored["full_access"], listed: stored["listed"])
                                             .narrow(account: run.requester, organization: run.puck.organization)
      run.puck.team? ? snapshot.only_project(run.puck.project_id) : snapshot
    end

    def self.prepare_knowledge(account:, organization:, run_id: nil, delegation_id: nil)
      reference = { run_id:, delegation_id: }.compact
      return Teams::Access.unavailable unless reference.one?

      Knowledge::Brief.call(account:, organization:, **reference, prepare: true)
    end

    def self.knowledge_for_delegation(account:, organization:, delegation_id:)
      preparation = prepare_knowledge(account:, organization:, delegation_id:)
      return preparation if preparation.err?

      preparation.value.read(account:, organization:)
    end

    def self.context_for(run)
      Assistant::Tools::Context.from_snapshot(snapshot(run), account: run.requester,
                                              organization: run.puck.organization, coworkers_run_id: run.id)
    end
  end
end
