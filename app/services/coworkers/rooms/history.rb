# frozen_string_literal: true

module Coworkers
  module Rooms
    class History < Operation
      PAGE = 30
      Page = Data.define(:directory, :entry, :messages, :before, :query, :token, :revision, :previews, :expires_at,
                         :recipients, :tickets, :audience, :routing, :events, :delegations, :turns, :changes, :names, :goals, :passed, :lead_goals)

      private

      def writing? = false

      def perform
        return unavailable unless @options.values_at(:query, :before).compact.all? { |part| part.is_a?(String) && part.valid_encoding? && !part.include?("\0") }

        query = @options[:query].to_s.strip.first(100)
        page = load_page(query)
        return unavailable if @options[:receipt] && page.empty?

        messages = page.first(PAGE).reverse
        before = messages.first.id if page.length > PAGE
        revision = Digest::SHA256.hexdigest(@directory.revision + @audience.revision)
        tickets = Authorization::VisibleScope.new(account: @account, organization: @organization).tickets
                    .where(id: messages.filter_map(&:coworker_ticket_id)).preload(:project).index_by(&:id)
        events = events_for(messages)
        Result.ok(Page.new(@directory, @entry, messages, before, query, @audience.token, revision, previews, @audience.expires_at,
                           @audience.people.map(&:name), tickets, revision, @routing, events, Delegations::Visibility.responses(events.values),
                           *answers(messages), lead_goals(query)))
      end

      def load_page(query)
        rows = authorized_messages
        if @options[:receipt]
          raise ActiveRecord::RecordNotFound unless @options[:storage] && @options[:before].nil?

          rows = rows.where(id: @options[:receipt], author_id: @account.id)
        end
        rows = rows.where("body ILIKE ?", "%#{Chat::Message.sanitize_sql_like(query)}%") if query.present?
        if @options[:before].present?
          cursor = rows.find(@options[:before])
          rows = rows.where("(created_at, id) < (?, ?)", cursor.created_at, cursor.id)
        end
        rows.reorder(created_at: :desc, id: :desc).preload(:author, :room_files).limit(PAGE + 1).to_a
      end

      def events_for(messages)
        return {} if @options[:storage]

        RoomEvent.where(message_id: messages.map(&:id), account_id: @account.id, organization_id: @organization.id).index_by(&:message_id)
      end

      # The messages are already authorized for this reader. A team sees the answers of its own people.
      def answers(messages)
        return [ {}, {}, {}, {}, {} ] if @options[:storage] || !(@entry.director? || @entry.team_id)

        ids = { message_id: messages.map(&:id), organization_id: @organization.id }
        passed, first = Turn.where(ids).preload(:puck).partition(&:passed?)
        changes = TeamChange.where(ids).or(TeamChange.where(turn_id: passed.map(&:id))).order(:position).to_a
        [ first.index_by(&:message_id), changes.group_by { |change| change.message_id || change.turn_id }, names(changes), goals(changes),
          passed.index_by(&:message_id) ]
      end

      # A goal belongs to the person who asked for it.
      def goals(changes)
        own_goals.where(id: changes.filter_map(&:goal_id)).index_by(&:id)
      end

      def own_goals
        Goal.where(account_id: @account.id, organization: @organization)
            .preload(tasks: [ :team, :project, :blockers, :ticket, :puck, :parent, { attempts: :puck, events: :puck } ])
      end

      # A lead can propose work while no message is waiting, so it has no place in the conversation.
      def lead_goals(query)
        return [] if @options[:storage] || !@entry.director? || query.present? || @options[:before].present?

        own_goals.where(message_id: nil, status: %w[proposed approved]).order(created_at: :desc, id: :desc).limit(PAGE).reverse
      end

      # Other members read only the names their own directory already shows.
      def names(changes)
        shown = @directory.entries.to_h { |entry| [ entry.puck_id || entry.team_id, entry.title ] }
        own = changes.select { |change| change.account_id == @account.id }.filter_map(&:puck_id)
        Puck.where(id: own, organization: @organization).pluck(:id, :name).to_h.merge(shown)
      end

      # The last line of each room, the latest room first.
      def previews
        return {} unless @options[:previews]

        entries = @directory.entries
        rooms = Room.where(organization: @organization, identity: entries.map(&:identity)).pluck(:id, :identity).to_h
        return {} if rooms.empty?

        conversations = Chat::Conversation.kind_coworker.where(organization: @organization,
          contextable_type: "Coworkers::Room", contextable_id: rooms.keys).pluck(:id, :contextable_id).to_h
        teams = entries.select(&:team?)
        shared = teams.map(&:identity).to_set
        private_ids = conversations.reject { |_id, room| shared.include?(rooms.fetch(room)) }.keys
        receipts = Connections::CoworkerRecipient.where(team_membership_id: teams.map(&:team_membership_id))
        # The directory outlives individual ticket permissions between refreshes.
        messages = Chat::Message.kept.where(organization: @organization, conversation_id: conversations.keys, coworker_ticket_id: nil)
        messages.where(conversation_id: private_ids).or(messages.where(id: receipts.select(:message_id)))
                .order(:conversation_id, created_at: :desc, id: :desc)
                .pluck(Arel.sql("DISTINCT ON (conversation_id) conversation_id"), :body, :created_at)
                .sort_by { |_id, _body, written_at| written_at }.reverse
                .to_h { |id, body, _written_at| [ rooms.fetch(conversations.fetch(id)), body.to_s.truncate(70) ] }
      end
    end
  end
end
