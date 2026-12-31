# frozen_string_literal: true

# Personal tasks no longer start (CYRA-1510), but the past ones are still read, and what runs them is still
# tested: this builds one as it was saved when it started.
module CoworkersTaskHelpers
  def personal_task(puck, input: "Go", account: puck.account, status: "queued", **attributes)
    scope = Coworkers::Scope.capture(account:, organization: puck.organization, puck:)
    puck.runs.create!(kind: "task", input:, account:, scope:, status:, tokens_reserved: Coworkers::Limits.tokens("task"),
                      context: puck.context_for("task", input, scope:).merge(person: { name: account.name }), **attributes)
  end
end

RSpec.configure { |config| config.include CoworkersTaskHelpers }
