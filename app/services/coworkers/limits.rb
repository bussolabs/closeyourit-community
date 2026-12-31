module Coworkers
  # How much a Puck may do at once and for how long (CYRA-1027). Per organization, so one busy team
  # never blocks another; the worker host keeps its own slot count.
  module Limits
    ORGANIZATION_ACTIVE = 4
    # The worker host has two slots and one always stays free for chats and checks (CYRA-1290).
    ORGANIZATION_TASKS = 1
    # The only queue timeout: admission and the reaper close a waiting run at the same moment.
    QUEUE_TTL = 10.minutes
    # Still "interrupted" in the data, so existing counts hold; the page says the queue was full.
    QUEUE_EXPIRED = "queue_expired"
    GRACE = 30.seconds
    DEADLINES = { "chat" => 2.minutes, "watch" => 5.minutes, "task" => 30.minutes }.freeze
    # Each turn resends the whole conversation and the tool declarations (about 6,000 tokens), so a budget
    # counts every turn: a chat of six turns needs about 100,000.
    TOKENS = { "chat" => 120_000, "watch" => 160_000, "task" => 400_000 }.freeze

    def self.lock_admission
      Run.connection.execute("SELECT pg_advisory_xact_lock(438219)")
    end

    # An unconfirmed stop still occupies a slot, even after the right to execute has expired.
    def self.reservations(organization)
      claims = Ticketing::Ticket.where(project_id: organization.projects.select(:id)).where.not(execution_claim_id: nil).count
      return claims unless Rails.env.local? && !Coworkers.remote?

      claims + Delegation.coordinating(organization).count
    end

    def self.available?(organization, kind)
      runs = Run.active.joins(:puck).where(coworkers_puckies: { organization_id: organization.id })
      reserved = reservations(organization)
      return false if runs.count + reserved >= ORGANIZATION_ACTIVE

      kind != "task" || runs.where(kind: "task").count + reserved < ORGANIZATION_TASKS
    end

    def self.deadline(kind) = DEADLINES.fetch(kind)
    def self.tokens(kind) = TOKENS.fetch(kind)

    # Sent to the runtime inside the frozen context; it enforces both.
    def self.for_runtime(kind) = { deadlineSeconds: deadline(kind).to_i, tokenBudget: tokens(kind) }

    def self.queue_expired?(run) = run.status == "queued" && run.created_at < QUEUE_TTL.ago

    # Recheck under the row lock shared with assignment, reports and stop. Only the winning closure
    # saves and notifies; admission calls this before its transaction so Busy cannot undo it (CYRA-1290).
    def self.reap(scope, leases: false)
      scope.active.includes(:puck).find_each do |run|
        # A healthy task can be writing a report. A chat must not wait on its row lock.
        next unless run.stop_requested? || queue_expired?(run) || runtime_expired?(run, leases: leases)

        run.with_lock do
          next unless run.active?
          queued = queue_expired?(run)
          next unless run.stop_requested? || queued || runtime_expired?(run, leases: leases)

          code = queued ? QUEUE_EXPIRED : "runtime_interrupted"
          run.update!(status: run.stop_requested? ? "stopped" : "interrupted", ended_at: Time.current,
            error_code: run.stop_requested? ? nil : code)
          ActiveRecord.after_all_transactions_commit { run.publish }
        end
      end
    end

    def self.runtime_expired?(run, leases:)
      return false unless run.status == "running"

      deadline_at = run.runtime_deadline_at || (run.started_at && run.started_at + deadline(run.kind) + GRACE)
      (deadline_at && deadline_at <= Time.current) || (leases && run.lease_expires_at && run.lease_expires_at <= Time.current)
    end
  end
end
