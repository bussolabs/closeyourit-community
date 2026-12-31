module Coworkers
  def self.table_name_prefix = "coworkers_"

  def self.enabled?
    return false unless ENV.fetch("COWORKERS_ENABLED", Rails.env.development?.to_s) == "true"
    return true if Rails.env.local?

    remote? && worker_organization_id.present? && worker_account_ids.any?
  end

  # A public site, as opposed to the one on the person's own Mac.
  def self.remote? = ENV.fetch("COWORKERS_RUNTIME", "local") == "remote"

  # Where a Mac can work: always on a development computer, elsewhere only on a site that opened itself to Macs.
  # The older Mac checks and plans stay on development computers.
  def self.macs?
    return !remote? if Rails.env.local?

    enabled? && ENV["COWORKERS_MACS"] == "true"
  end

  # The reason stays in the log: the run stores only the generic code the page translates.
  def self.log_failure(run, reason) = Rails.logger.warn("[coworkers] run #{run.id} failed: #{reason}")
  def self.worker_organization_id = ENV.fetch("COWORKERS_ORGANIZATION_ID", "")
  def self.worker_account_ids = ENV.fetch("COWORKERS_ACCOUNT_IDS", "").split(",").map(&:strip).reject(&:empty?)

  def self.available_to?(account:, organization:)
    return false unless enabled?
    return true unless remote?

    organization&.id == worker_organization_id && worker_account_ids.include?(account&.id)
  end

  # Asked again while an answer is written: the person may leave, or the organization be suspended, meanwhile.
  # Uncached, or a job would keep reading its own first answer.
  def self.may_run?(run)
    return true unless remote?

    ApplicationRecord.uncached do
      Organizations::Organization.active.exists?(id: run.puck.organization_id) && can_act?(run.requester, run.puck)
    end
  end

  # Who unattended work runs as may still act for the Puck: a member on an allowed host and, for a team
  # Puck, still a manager who sees its project (CYRA-1023).
  def self.can_act?(account, puck)
    return false if puck.team_role?

    return false unless account && available_to?(account: account, organization: puck.organization)
    return false unless Connections::Membership.exists?(account_id: account.id, organization_id: puck.organization_id)
    return true unless puck.team?

    puck.managed_by?(account) && Coworkers::Scope.capture(account: account, organization: puck.organization, puck: puck)["project_ids"].include?(puck.project_id)
  end
end
