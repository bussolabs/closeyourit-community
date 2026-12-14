# frozen_string_literal: true

# Forked children must never inherit a shutdown decision from their parent (CYRA-1410).
module SolidQueueShutdown
  class << self
    # Children set stopped? on TERM, before on_stop runs. Unexpected exits also
    # run on_stop, but leave stopped? false (Solid Queue 1.7).
    def stopping?
      @pid == Process.pid && @process.send(:stopped?)
    end

    def track(process)
      @process = process
      @pid = Process.pid
    end

    def reset! = (@pid = @process = nil)
  end
end

[ SolidQueue::Supervisor, SolidQueue::Worker, SolidQueue::Dispatcher, SolidQueue::Scheduler ].each do |role|
  role.on_start { |process| SolidQueueShutdown.track(process) }
  role.on_stop { |process| SolidQueueShutdown.track(process) }
end
