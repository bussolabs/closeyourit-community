module Coworkers
  # What of a Slack conversation goes into a ticket (CYRA-1157). Other people's messages from a public channel
  # of the company, and from a private channel of the company when nobody but the creator reads the project.
  # Anywhere else, or when Slack does not say which conversation it is, only the creator's own.
  # At most MAX messages: the first, the chosen one and the most recent. Apps' messages stay out.
  module SlackConversation
    MAX = 20
    # Room left in the ticket description for the lines saying what is missing and where the conversation is.
    BUDGET = Ticketing::Constants::DESCRIPTION_MAX_CHARS - 600
    # Messages people write: a plain message, one also sent to the channel, a file with its comment, /me.
    PEOPLE = [ nil, "thread_broadcast", "file_share", "me_message" ].freeze

    # texts: what is copied, oldest first. missing: how many were left out and why. unread: the thread was not
    # read to its end. error: what Slack refused when not even the thread could be read. unverified: what Slack
    # refused when asked which conversation it is, so the strict rule applied without knowing it was needed.
    Excerpt = Data.define(:texts, :missing, :unread, :error, :unverified) do
      def empty? = texts.empty?

      def note(locale)
        reasons = missing.filter_map { |reason, count| t("missing_#{reason}", locale, count: count) if count.positive? }
        reasons << t("missing_unread", locale) if unread
        t("missing", locale, reasons: reasons.join("; ")) if reasons.any?
      end

      def t(key, locale, **args) = I18n.t("member.coworkers.slack.ticket.#{key}", locale: locale, **args)
    end

    # The conversation as read once from Slack: the project, known later, decides what of it is copied.
    Thread = Data.define(:messages, :chosen_ts, :user, :kind, :unread, :error) do
      # A private channel of the company, as Slack described it: the only place where `solo` widens the copy.
      def private? = kind["private"] == true

      # solo: nobody but the creator reads the project the ticket goes to.
      def excerpt(solo: false)
        SlackConversation.excerpt(messages: messages, chosen_ts: chosen_ts, user: user, public: public?(solo),
                                  unread: unread, error: error, unverified: kind["error"], private_channel: private?)
      end

      # Every message the same rule lets into the ticket, whole and before the cut to MAX: where the project is looked for.
      def clues(solo: false)
        SlackConversation.allowed(messages: messages, user: user, public: public?(solo)).map { |message| SlackConversation.plain(message["text"]) }
      end

      def public?(solo) = kind["public"] == true || (private? && solo)
    end

    # The thread as Slack gives it now; the chosen message alone (`fallback`) when the app cannot read the thread.
    def self.read(channel:, thread_ts:, message_ts:, user:, fallback: nil)
      kind = Slack.conversation(channel: channel)
      history = Slack.thread_history(channel: channel, thread_ts: thread_ts, member: kind["member"] == true)
      messages = history["error"] ? [ fallback ].compact : history["messages"]
      Thread.new(messages: messages, chosen_ts: message_ts, user: user, kind: kind, unread: !history["complete"], error: history["error"])
    end

    # public: other people's messages may be copied. private_channel: when they may not, it is because others read the project.
    def self.excerpt(messages:, chosen_ts:, user:, public:, unread: false, error: nil, unverified: nil, private_channel: false)
      unverified = nil if public
      people = people(messages)
      allowed = allowed(messages: messages, user: user, public: public)
      hidden = if unverified then "unverified" elsif private_channel then "readers" else "others" end
      pinned = [ allowed.first, allowed.find { |message| message["ts"] == chosen_ts } ].compact.uniq
      recent = (allowed - pinned).last(MAX - pinned.size)
      kept = allowed.select { |message| pinned.include?(message) || recent.include?(message) }
      shortened = shorten(kept, pinned)
      whole = shortened.map { |message| plain(message["text"]) }
      texts = fit(whole)

      Excerpt.new(texts: texts,
                  missing: { "limit" => allowed.size - kept.size, hidden => people.size - allowed.size,
                             "length" => kept.size - shortened.size, "cut" => texts.zip(whole).count { |text, full| text != full } },
                  unread: unread, error: error, unverified: unverified)
    end

    def self.people(messages) = messages.select { |message| person?(message) }.uniq { |message| message["ts"] }

    # public: everyone's messages; otherwise only the creator's.
    def self.allowed(messages:, user:, public:)
      people = people(messages)
      public ? people : people.select { |message| message["user"] == user }
    end

    # Over the description ceiling the oldest replies go first; the first and the chosen message stay. A pinned
    # message counts here for at most a quarter of the room: a very long one is cut by `fit`, it does not push replies out.
    def self.shorten(kept, pinned)
      kept = kept.dup
      while kept.sum { |message| size(message, pinned) + 2 } > BUDGET
        oldest = kept.find { |message| !pinned.include?(message) }
        break if oldest.nil?

        kept.delete(oldest)
      end
      kept
    end

    def self.size(message, pinned)
      length = plain(message["text"]).length
      pinned.include?(message) ? [ length, BUDGET / 4 ].min : length
    end

    # The messages left share the room: the shortest are copied whole, the longest are cut to an equal share,
    # so a long first message can never push the chosen one out of the ticket.
    def self.fit(texts)
      left = BUDGET - texts.size * 2
      caps = {}
      texts.each_index.sort_by { |index| texts[index].length }.each_with_index do |index, done|
        caps[index] = [ texts[index].length, left / (texts.size - done) ].min
        left -= caps[index]
      end
      texts.each_with_index.map { |text, index| text.truncate(caps[index]) }
    end

    def self.person?(message)
      message.is_a?(Hash) && message["user"].present? && message["bot_id"].blank? &&
        PEOPLE.include?(message["subtype"]) && plain(message["text"]).present?
    end

    # Slack writes mentions as <@U1>, links as <url|label> and escapes & < >.
    def self.plain(text)
      text = text.to_s.gsub(/<@[A-Z0-9]+>/, "")
      text = text.gsub(/<(https?:[^|>]+)\|([^>]+)>/) { "#{Regexp.last_match(2)} (#{Regexp.last_match(1)})" }
      text = text.gsub(/<(https?:[^>]+)>/) { Regexp.last_match(1) }
      text.gsub("&lt;", "<").gsub("&gt;", ">").gsub("&amp;", "&").strip
    end
  end
end
