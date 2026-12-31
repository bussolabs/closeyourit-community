# frozen_string_literal: true

module Intake
  class Reader
    include Ingest::PiiScrubbing
    Connection = Data.define(:url, :token)
    GMAIL = "https://gmail.googleapis.com/gmail/v1/users/me/threads"
    CALENDAR = "https://www.googleapis.com/calendar/v3/calendars/primary/events"
    ACTION = /\A\s*(?:[-*] )?(?:\[ \] |(?:TODO|ACTION ITEM|DA FARE|AZIONE):\s*|(?:please|ricordati di|puoi)\s+)(.+)\z/i

    def initialize(source)
      @provider = source.provider
      @access = Oauth.new(@provider).access(source)
    end

    def call
      records = case @provider
      when "gmail" then gmail
      when "calendar" then calendar
      when "plaud" then plaud
      end
      records.each_with_object({}) do |(id, text), items|
        self.class.titles(text).each do |title|
          clean = scrub_message(title)
          items[Digest::SHA256.hexdigest([ @provider, id, clean.downcase ].to_json)] = clean
        end
      end
    end

    def self.titles(text)
      text.to_s.lines.filter_map do |line|
        title = ACTION.match(line.chomp)&.[](1)&.squish
        next if title.blank? || title.length > 180 || title.match?(/@|https?:|[<>\p{Cf}]|password|secret|token|api[_ -]?key|\d{7}/i)

        title
      end.uniq.first(10)
    end

    def self.plain(part)
      return "" if part["filename"].present?
      if part["mimeType"] == "text/plain"
        return Base64.urlsafe_decode64(part.dig("body", "data").to_s).force_encoding("UTF-8").scrub
      end

      Array(part["parts"]).map { |child| plain(child) }.join("\n")
    end

    private

    def gmail
      data = Transport.request(GMAIL, bearer: @access, query: { q: "in:inbox newer_than:7d", maxResults: 10, fields: "threads(id)" })
      data.fetch("threads", []).map do |thread|
        id = thread.fetch("id")
        raise Transport::Error unless id.match?(/\A\w+\z/)

        detail = Transport.request("#{GMAIL}/#{id}", bearer: @access, query: { format: "full", fields: "messages(payload)" })
        payload = detail.fetch("messages").last&.fetch("payload")
        raise Transport::Error unless payload.is_a?(Hash)

        text = self.class.plain(payload)
        [ id, text.split(/^On .* wrote:$|^Il .* ha scritto:$/).first ]
      end
    end

    def calendar
      query = { timeMin: 1.day.ago.iso8601, timeMax: 7.days.from_now.iso8601, singleEvents: true, orderBy: "startTime",
                maxResults: 50, fields: "items(id,status,description)" }
      Transport.request(CALENDAR, bearer: @access, query:).fetch("items").filter_map do |event|
        [ event.fetch("id"), event["description"] ] unless event["status"] == "cancelled"
      end
    end

    def plaud
      data = tool("list_files", { page: 1, page_size: 10, date_from: 7.days.ago.to_date.iso8601 })
      files = data.is_a?(Array) ? data : data["files"] || data["file_list"] || data.fetch("data")
      files = files["files"] || files["file_list"] || files["items"] if files.is_a?(Hash)
      raise Transport::Error unless files.is_a?(Array)

      files.first(10).map do |file|
        raise Transport::Error unless file.is_a?(Hash)

        id = file["file_id"] || file.fetch("id")
        notes = tool("get_note", { file_id: id })
        [ id, note_text(notes) ]
      end
    end

    def note_text(value)
      case value
      when String then value
      when Array then value.map { |note| note_text(note) }.join("\n")
      when Hash then note_text(value.values_at("note_list", "content", "text", "summary", "markdown", "note_content", "action_items", "data").compact)
      end
    end

    def tool(name, arguments)
      connection = Connection.new("#{Oauth::PLAUD}/mcp", @access)
      result = Coworkers::Mcp.call_tool(connection, name, arguments, Coworkers::Mcp::MAX_BYTES)
      raise Transport::Error if result[:error]

      JSON.parse(result.fetch(:text))
    rescue JSON::ParserError
      raise Transport::Error if name == "list_files"

      result.fetch(:text)
    end
  end
end
