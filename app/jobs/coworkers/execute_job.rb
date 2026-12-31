module Coworkers
  # Answers a personal Puck's chat or runs its automatic check, with the same AI connection as every other feature.
  class ExecuteJob < ApplicationJob
    queue_as :coworkers # its own lane: on "ai" a person would wait behind the nightly batches
    self.queue_adapter = :async if Rails.env.development? && Coworkers.enabled?

    def perform(id)
      return unless Coworkers.enabled?
      @run = Run.includes(:puck).find(id)
      return if @run.puck.team_role?

      return unless Run.where(id: id, status: "queued").update_all(status: "running", started_at: Time.current) == 1
      @run.reload
      Current.organization = @run.puck.organization # runs with this organization's AI settings (CYRA-914)
      return close("stopped") if @run.stop_requested? || !Coworkers.may_run?(@run)
      @run.publish
      answer
    rescue StandardError
      close("failed", error: "runtime_unavailable") if @run
      raise
    end

    private

    def answer
      context = Coworkers.remote? ? @run.context : Knowledge::LocalPrompt.read(@run)
      return close("stopped") unless context

      close("completed", output: Reply.new(run: @run, context: context).call)
    rescue Reply::Stopped
      close("stopped")
    rescue Reply::Failed, Ai::Llm::Client::Error, KeyError => error
      Coworkers.log_failure(@run, failure_code(error))
      close("failed", error: "runtime_failed")
    end

    def failure_code(error)
      case error
      when Reply::Failed then error.message
      when Ai::Llm::Client::Error then error.code
      else "ai_not_configured"
      end
    end

    # The last word, under the row lock: a stop or a lost right that came after the last check still wins.
    def close(status, output: nil, error: nil)
      @run.reload
      closed = @run.with_lock { @run.active? && @run.update!(closing(status, output, error).merge(ended_at: Time.current)) }
      @run.publish if closed
    end

    def closing(status, output, error)
      # What was written for someone who may no longer read it is dropped, so no chat channel receives it.
      return { status: "stopped", output: "" } unless Coworkers.may_run?(@run)
      return { status: "stopped" } if @run.stop_requested?

      { status: status, output: output || @run.output, error_code: error }
    end
  end
end
