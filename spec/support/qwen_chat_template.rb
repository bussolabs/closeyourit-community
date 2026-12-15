# frozen_string_literal: true

# CYRA-1125 — the most tokens the model server can count for a chat request, written apart from
# Ai::TokenEstimate so the two can be compared. The prompt is what the Qwen3 chat template that vLLM
# renders writes (ChatML, thinking off): each `<|im_start|>` and `<|im_end|>` is one token, and any
# other text at most one token per UTF-8 byte, since a byte-level BPE token is never shorter than a
# byte. Tag-like markers (`<tool_call>`, `<think>`) are counted as their bytes, which is more than
# the one token they are. JSON is written as the template's `tojson`: ", " and ": " separators.
# Consecutive tool answers are wrapped one by one, which is more than the one turn Qwen3 writes.
# An image is the pixel tokens the server lets through; the answer is the limit the request names.
module QwenChatTemplate
  TOOLS_HEAD = "# Tools\n\nYou may call one or more functions to assist with the user query.\n\n" \
               "You are provided with function signatures within <tools></tools> XML tags:\n<tools>"
  TOOLS_TAIL = "\n</tools>\n\nFor each function call, return a json object with function name and arguments within " \
               "<tool_call></tool_call> XML tags:\n<tool_call>\n{\"name\": <function-name>, \"arguments\": <args-json-object>}\n</tool_call>"
  ANSWER_PROMPT = "assistant\n<think>\n\n</think>\n\n"

  module_function

  def most_tokens(payload, default_output:)
    payload = payload.deep_stringify_keys
    output = payload.values_at("max_tokens", "max_completion_tokens").compact.max || default_output
    prompt_tokens(payload) + (output * [ payload["n"].to_i, 1 ].max)
  end

  def prompt_tokens(payload)
    messages = payload["messages"]
    system = messages.first["role"] == "system" ? messages.first : nil
    tokens = 0
    if payload["tools"].present?
      head = system ? "#{text_of(system["content"])}\n\n" : ""
      tokens += turn("system\n#{head}#{TOOLS_HEAD}#{payload["tools"].map { |tool| "\n#{tojson(tool)}" }.join}#{TOOLS_TAIL}")
      tokens += images(system["content"]) if system
    elsif system
      tokens += turn("system\n#{text_of(system["content"])}") + images(system["content"])
    end
    messages.drop(system ? 1 : 0).sum { |message| message_tokens(message) } + tokens + 1 + ANSWER_PROMPT.bytesize
  end

  def message_tokens(message)
    content = text_of(message["content"])
    body = case message["role"]
    when "assistant" then "assistant\n#{content}#{tool_calls(message, content)}"
    when "tool" then "user\n<tool_response>\n#{content}\n</tool_response>"
    else "#{message["role"]}\n#{content}"
    end
    turn(body) + images(message["content"])
  end

  def tool_calls(message, content)
    Array(message["tool_calls"]).each_with_index.map do |call, index|
      function = call["function"]
      arguments = function["arguments"].is_a?(String) ? function["arguments"] : tojson(function["arguments"])
      separator = index.zero? && content.empty? ? "" : "\n"
      "#{separator}<tool_call>\n{\"name\": \"#{function["name"]}\", \"arguments\": #{arguments}}\n</tool_call>"
    end.join
  end

  # `<|im_start|>` + body + `<|im_end|>` + "\n".
  def turn(body) = 1 + body.bytesize + 1 + 1

  def text_of(content)
    case content
    when String then content
    when Array then content.filter_map { |part| part["text"] if part["type"] == "text" }.join
    else ""
    end
  end

  def images(content)
    return 0 unless content.is_a?(Array)

    content.count { |part| part["type"] == "image_url" } * Ai::Llm::Constants.image_tokens
  end

  # Python's json.dumps with its default separators, as the template's `tojson` writes it.
  def tojson(value)
    case value
    when Hash then "{#{value.map { |key, item| "#{JSON.generate(key.to_s)}: #{tojson(item)}" }.join(", ")}}"
    when Array then "[#{value.map { |item| tojson(item) }.join(", ")}]"
    else JSON.generate(value)
    end
  end
end
