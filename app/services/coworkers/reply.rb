# frozen_string_literal: true

module Coworkers
  # One answer of a Puck: the model asks for tools, Rails runs them in the run's frozen scope, until the
  # model writes the reply (CYRA-1513). The text streams into the run as it arrives. The corrections below
  # (read first, no repeated call, one more try after a garbled turn) come from live runs that failed without them.
  class Reply
    class Stopped < StandardError; end
    # The message is a code, safe to log: it never quotes the conversation.
    class Failed < StandardError; end

    MAX_OUTPUT = 2048
    TURNS = { "chat" => 8, "watch" => 10 }.freeze
    MAX_CALLS = 20
    MAX_RESAMPLES = 2
    MAX_RESULT = 24_000
    REFRESH = 0.25
    WRITE_TOOL = /\A(propose_|remember\z|computer_)/
    ANNOUNCEMENT = /\b(ora|prima|poi|procedo|controllo|recupero|verifico|now|first|then|let me|i will|i'll)\b/i
    TOOL_PREFIX = "mcp__coworkers__"

    def initialize(run:, context:, client: nil)
      @run = run
      @context = context
      @conversation = Conversation.new(context)
      @client = client || Ai::Llm::Client.new
      @tools = Array(context["railsTools"])
      @limits = context.fetch("limits") { Limits.for_runtime(run.kind).stringify_keys }
      @asked = Set.new
      @calls = @used = @resamples = @drifts = 0
      @nudged = @grounded = @must_read = @without_tools = false
    end

    def call
      @messages = @conversation.messages
      last = TURNS.fetch(@run.kind) - 1
      (0..last).each do |index|
        check!
        turn = ask(final: index == last)
        next if resample?(turn, final: index == last)

        calls = turn.calls.reject(&:broken?)
        @messages << turn_message(turn.text, calls) if turn.text.present? || calls.any?
        if turn.calls.empty?
          next if send_back?(turn.text, final: index == last)
          raise Failed, "empty_answer" if turn.text.blank?

          return turn.text
        end
        calls.any? ? run_tools(calls) : answer_without_calls
      end
      raise Failed, "runtime_turn_limit"
    end

    private

    def ask(final:)
      # Out of calls or on the last turn the model gets no tools, so it answers with what it has. Without tools and
      # with a tool result last it often replies with nothing: asked plainly it answers.
      closing = final || @without_tools || @calls >= MAX_CALLS
      request_answer if closing && @messages.last[:role] == "tool"
      # A forced read offers reads only, so a greeting can never become a proposal or a note.
      @offered = if closing then []
      else @must_read ? @tools.reject { |tool| write?(tool) } : @tools
      end
      choice = "required" if @must_read && @offered.any?
      @must_read = false
      raise Failed, "token_budget_exceeded" if @used + @last_prompt.to_i + MAX_OUTPUT > @limits.fetch("tokenBudget")

      turn = stream(choice)
      raise Failed, "provider_response_incomplete" unless turn.finish_reason.in?(%w[stop tool_calls])

      turn
    end

    def stream(choice)
      @client.stream_turn(messages: @messages, tools: @offered, tool_choice: choice, max_output_tokens: MAX_OUTPUT,
                          deadline_seconds: remaining_seconds) { |text| append(text) }.tap { count_usage }
    rescue Ai::Llm::Client::Error
      count_usage
      raise
    end

    def count_usage
      usage = @client.usage
      @last_prompt = usage.tokens_input
      @used += usage.tokens_input + usage.tokens_output
      @run.update!(tokens_used: [ @used, @run.tokens_reserved * 2 ].min) if @used > @run.tokens_used
    end

    # A garbled call, an empty reply or only made-up tools never enter the conversation: they would poison every
    # later turn. Once data was read, a second such turn leaves the run without tools, or it chains them to the end.
    def resample?(turn, final:)
      return false unless garbled?(turn)

      @drifts += 1 if @calls.positive?
      @without_tools = true if @drifts > 1
      return false if @resamples >= MAX_RESAMPLES || final

      @resamples += 1
      take_back if turn.text.present?
      request_answer if @drifts == 1 && @messages.last[:role] == "tool"
      true
    end

    def garbled?(turn)
      return turn.text.blank? if turn.calls.empty?

      turn.calls.any?(&:broken?) ||
        (@calls.positive? && turn.calls.none? { |call| @tools.any? { |tool| tool["name"] == call.name } })
    end

    def send_back?(text, final:)
      return false if final
      return read_first if !@grounded && @calls.zero? && @tools.any? { |tool| !write?(tool) }
      return false unless (!@nudged || !@without_tools) && @calls.positive? && unfinished?(text)

      @without_tools = true if @nudged
      @nudged = true
      take_back
      request_answer
      true
    end

    # An answer without a single read may be made up, a negative one too. The person already saw it: take it back.
    def read_first
      @grounded = true
      @messages.pop if @messages.last[:role] == "assistant"
      take_back
      remembers = @conversation.remembers?
      @messages << { role: "user", content: remembers ? "If your memory answers this, give that answer again. Otherwise read the data with your tools before answering." : "Before answering, read the data with your tools." }
      # A Puck with memory may answer from it: forcing a read then made the model call any tool and answer something else.
      @must_read = !remembers
      true
    end

    def answer_without_calls
      raise Failed, "invalid_provider_content" if @nudged

      @nudged = true
      request_answer
    end

    # The request rides along as a report: a bare "answer now" left replies empty or asking which project was meant.
    def request_answer
      @messages << { role: "user", content: "The person asked: \"#{@conversation.question.first(2000)}\". Reply now with what the tools returned: " \
                                            "what was done, what is waiting, and what could not be done. Do not announce further steps." }
    end

    def run_tools(calls)
      take_back if @run.output.present?
      calls.each { |call| @messages << { role: "tool", tool_call_id: call.id, name: call.name, content: result_of(call) } }
    end

    def result_of(call)
      check!
      # A made-up name, or a tool this turn did not offer, gets an answer and never runs.
      return "unknown_tool_use_only_the_tools_offered" if @offered.none? { |tool| tool["name"] == call.name }

      # At low temperature the model repeats the same search until the turns run out.
      unless @asked.add?([ call.name, call.args ])
        @without_tools = true
        return "already_returned_above_answer_with_it"
      end
      return "tool_limit_reached_answer_with_what_you_have" if (@calls += 1) > MAX_CALLS

      execute(call)
    end

    def execute(call)
      note_tool(call.id, name: TOOL_PREFIX + call.name)
      result = Tools.call(run: @run, call_id: call.id, name: call.name, args: call.args)
      note_tool(call.id, success: result.is_a?(Hash) && !result.with_indifferent_access.key?(:error))
      result.to_json.first(MAX_RESULT)
    rescue Tools::UnknownCall
      "tool_unavailable_do_not_retry"
    end

    def note_tool(id, name: nil, success: false)
      tools = name ? @run.tools + [ { "id" => id, "name" => name } ] : @run.tools
      @run.update!(tools: tools.map { |tool| tool["id"] == id ? tool.merge("success" => success) : tool })
      @run.publish
    end

    def turn_message(text, calls)
      message = { role: "assistant", content: text.presence }
      return message if calls.empty?

      message.merge(tool_calls: calls.map { |call| { id: call.id, type: "function", function: { name: call.name, arguments: call.args.to_json } } })
    end

    def append(text)
      @run.output += text
      return if @refreshed_at && now - @refreshed_at < REFRESH

      @refreshed_at = now
      @run.save!
      check!
      @run.publish
    end

    def take_back
      @run.update!(output: "")
      @run.publish
    end

    def check!
      status, stop = Run.uncached { Run.where(id: @run.id).pick(:status, :stop_requested) }
      raise Stopped if stop || status != "running" || !Coworkers.may_run?(@run)
      raise Failed, "deadline" unless remaining_seconds.positive?
    end

    def remaining_seconds = @limits.fetch("deadlineSeconds") - (Time.current - @run.started_at)
    def write?(tool) = tool["name"].match?(WRITE_TOOL)
    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # An empty or truncated reply, one that ends on a colon or an ellipsis, or a short one that only announces work.
    def unfinished?(output)
      text = output.strip
      text.length < 12 || echoes?(text) || text.match?(/(:|…|\.\.\.)\z/) || (text.length < 160 && text.match?(ANNOUNCEMENT) && !text.match?(/\d/))
    end

    # A reply that restates the request instead of answering it.
    def echoes?(text)
      asked, said = words(@conversation.question).to_set, words(text)
      return false if asked.empty? || said.empty? || said.size > asked.size * 2
      return false if said.any? { |word| word.match?(/\d/) && asked.exclude?(word) }

      said.count { |word| asked.include?(word) }.fdiv(said.size) >= 0.8
    end

    # Codes such as STR-1 stay one word: an answer that names them is never an echo.
    def words(value) = value.downcase.scan(/[\p{L}\p{N}]+(?:-[\p{L}\p{N}]+)*/).select { |word| word.length >= 3 }
  end
end
